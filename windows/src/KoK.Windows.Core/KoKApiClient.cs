using System.Net.Http.Headers;
using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;

namespace KoK.Windows.Core;

public sealed class KoKApiClient : IDisposable
{
    public static readonly TimeSpan DefaultRequestTimeout = TimeSpan.FromSeconds(45);

    private readonly HttpClient _httpClient;
    private readonly bool _ownsClient;

    public KoKApiClient(HttpClient? httpClient = null)
    {
        if (httpClient is null)
        {
            var handler = new SocketsHttpHandler
            {
                PooledConnectionLifetime = TimeSpan.FromMinutes(5),
                ConnectTimeout = TimeSpan.FromSeconds(15)
            };
            _httpClient = new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan };
            _ownsClient = true;
        }
        else
        {
            _httpClient = httpClient;
            _ownsClient = false;
        }
    }

    public void Dispose()
    {
        if (_ownsClient)
        {
            _httpClient.Dispose();
        }
    }

    /// <summary>
    /// Streams a chat completion. If streaming fails before any text arrives due to a
    /// transport/path problem, one non-streaming request is attempted as a fallback.
    /// </summary>
    public async IAsyncEnumerable<string> StreamAsync(
        IReadOnlyList<ChatMessage> messages,
        EngineConfig config,
        [EnumeratorCancellation] CancellationToken cancellationToken = default,
        bool requireCompletion = false)
    {
        if (config.Type == EngineType.DeepL)
        {
            throw KoKServiceException.UnsupportedEngine(config.Name);
        }
        if (string.IsNullOrWhiteSpace(config.ApiKey))
        {
            throw KoKServiceException.MissingApiKey(config.Name);
        }

        var yielded = false;
        Exception? error = null;

        await using (var enumerator = StreamRawAsync(messages, config, cancellationToken, requireCompletion).GetAsyncEnumerator(cancellationToken))
        {
            while (true)
            {
                bool hasNext;
                try
                {
                    hasNext = await enumerator.MoveNextAsync().ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
                {
                    error = KoKServiceException.Timeout();
                    break;
                }
                catch (Exception exception)
                {
                    error = exception;
                    break;
                }

                if (!hasNext)
                {
                    break;
                }
                yielded = true;
                yield return enumerator.Current;
            }
        }

        if (error is null)
        {
            yield break;
        }
        if (cancellationToken.IsCancellationRequested)
        {
            throw new OperationCanceledException(cancellationToken);
        }
        if (yielded || requireCompletion)
        {
            throw error;
        }

        if (error is KoKServiceException serviceError)
        {
            var streamingUnsupported = serviceError.StatusCode is 400 or 405 or 501;
            if (!streamingUnsupported && serviceError.NeedsSettings)
            {
                throw serviceError;
            }
            // Timeout already waited a full request; other HTTP status errors
            // would just fail again.
            if (!streamingUnsupported
                && (serviceError.StatusCode is not null || serviceError.Kind == ServiceErrorKind.Timeout))
            {
                throw serviceError;
            }
        }

        string? fullText;
        try
        {
            fullText = await CompleteAsync(messages, config, cancellationToken).ConfigureAwait(false);
        }
        catch (KoKServiceException)
        {
            throw error;
        }

        if (!string.IsNullOrEmpty(fullText))
        {
            yield return fullText;
        }
    }

    private async IAsyncEnumerable<string> StreamRawAsync(
        IReadOnlyList<ChatMessage> messages,
        EngineConfig config,
        [EnumeratorCancellation] CancellationToken cancellationToken, bool requireCompletion)
    {
        using var request = BuildRequest(messages, config, stream: true);
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutCts.CancelAfter(DefaultRequestTimeout);

        HttpResponseMessage response;
        try
        {
            response = await _httpClient
                .SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeoutCts.Token)
                .ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw KoKServiceException.Timeout();
        }
        catch (HttpRequestException error)
        {
            throw KoKServiceException.Network(error);
        }

        using (response)
        {
            if (!response.IsSuccessStatusCode)
            {
                var body = await ReadErrorBodyAsync(response, timeoutCts, cancellationToken).ConfigureAwait(false);
                throw KoKServiceException.ApiError(config.Name, (int)response.StatusCode, body);
            }

            await using var stream = await response.Content.ReadAsStreamAsync(timeoutCts.Token).ConfigureAwait(false);
            using var reader = new StreamReader(stream, Encoding.UTF8);
            var finished = false;

            while (true)
            {
                timeoutCts.CancelAfter(DefaultRequestTimeout);
                string? line;
                try
                {
                    line = await reader.ReadLineAsync(timeoutCts.Token).ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
                {
                    throw KoKServiceException.Timeout();
                }
                catch (HttpRequestException error)
                {
                    throw KoKServiceException.Network(error);
                }
                catch (IOException error)
                {
                    throw KoKServiceException.Network(error);
                }

                if (line is null)
                {
                    if (requireCompletion && !finished) throw new InvalidDataException("连接提前结束，结果不完整。请重试。");
                    break;
                }
                if (!line.StartsWith("data:", StringComparison.Ordinal))
                {
                    continue;
                }

                var payload = line[5..].Trim();
                if (payload.Length == 0)
                {
                    continue;
                }
                if (payload == "[DONE]")
                {
                    break;
                }
                var frame = KoKStreamParser.ReadFrame(payload, config.Type);
                if (frame.Error is not null)
                {
                    // HTTP 200 + in-band top-level error, e.g. the relay failing after it
                    // already forwarded part of the answer. Keep the real status so callers
                    // surface the error and never replay it as a non-streaming fallback.
                    // The description was extracted from the error object, so known relay
                    // codes show a stable Chinese hint instead of the provider's raw JSON.
                    throw KoKServiceException.ApiError(
                        config.Name,
                        (int)response.StatusCode,
                        frame.Error,
                        includeRawDetail: false);
                }
                if (requireCompletion && !string.IsNullOrEmpty(frame.Finish))
                {
                    if (!string.Equals(frame.Finish, "stop", StringComparison.OrdinalIgnoreCase))
                        throw new InvalidDataException("服务未正常完成，结果可能被截断。请缩短原文后重试。");
                    finished = true;
                }
                if (!string.IsNullOrEmpty(frame.Text))
                {
                    yield return frame.Text;
                }
            }
        }
    }

    /// <summary>Non-streaming completion, also used as the fallback for servers without SSE.</summary>
    public Task<string> CompleteAsync(
        IReadOnlyList<ChatMessage> messages,
        EngineConfig config,
        CancellationToken cancellationToken = default) =>
        CompleteCoreAsync(messages, config, cancellationToken, dictation: false);

    internal Task<string> CompleteDictationAsync(
        IReadOnlyList<ChatMessage> messages,
        EngineConfig config,
        CancellationToken cancellationToken) =>
        CompleteCoreAsync(messages, config, cancellationToken, dictation: true);

    private async Task<string> CompleteCoreAsync(
        IReadOnlyList<ChatMessage> messages, EngineConfig config,
        CancellationToken cancellationToken, bool dictation)
    {
        if (config.Type == EngineType.DeepL)
        {
            throw KoKServiceException.UnsupportedEngine(config.Name);
        }
        if (string.IsNullOrWhiteSpace(config.ApiKey))
        {
            throw KoKServiceException.MissingApiKey(config.Name);
        }

        using var request = BuildRequest(messages, config, stream: false, dictation: dictation);
        var body = await SendAndReadAsync(request, config.Name, cancellationToken).ConfigureAwait(false);
        var text = KoKStreamParser.ExtractCompleteText(body, config.Type, rejectTruncation: dictation);
        if (string.IsNullOrEmpty(text))
        {
            throw KoKServiceException.EmptyResponse(config.Name);
        }
        return text;
    }

    /// <summary>DeepL has a synchronous JSON API; wrap its text as a one-item stream.</summary>
    public async IAsyncEnumerable<string> StreamDeepLAsync(
        string text,
        TranslationTarget target,
        EngineConfig config,
        [EnumeratorCancellation] CancellationToken cancellationToken = default)
    {
        var result = await TranslateWithDeepLAsync(text, target, config, cancellationToken).ConfigureAwait(false);
        if (!string.IsNullOrEmpty(result))
        {
            yield return result;
        }
    }

    public async Task<string> TranslateWithDeepLAsync(
        string text,
        TranslationTarget target,
        EngineConfig config,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(config.ApiKey))
        {
            throw KoKServiceException.MissingApiKey(config.Name);
        }
        if (!Uri.TryCreate(config.ApiUrl, UriKind.Absolute, out var uri))
        {
            throw InvalidConfig(config.Name, "DeepL 接口地址无效");
        }

        using var request = new HttpRequestMessage(HttpMethod.Post, uri);
        request.Headers.Authorization = new AuthenticationHeaderValue("DeepL-Auth-Key", config.ApiKey);
        var payload = new Dictionary<string, object?>
        {
            ["text"] = new[] { text },
            ["target_lang"] = target.Code
        };
        request.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");

        var body = await SendAndReadAsync(request, config.Name, cancellationToken).ConfigureAwait(false);
        try
        {
            using var document = JsonDocument.Parse(body);
            if (document.RootElement.TryGetProperty("translations", out var translations)
                && translations.ValueKind == JsonValueKind.Array
                && translations.GetArrayLength() > 0
                && translations[0].TryGetProperty("text", out var translated)
                && translated.ValueKind == JsonValueKind.String)
            {
                return translated.GetString() ?? "";
            }
        }
        catch (JsonException)
        {
            // fall through to empty response
        }
        throw KoKServiceException.EmptyResponse(config.Name);
    }

    public async Task<BuiltinServiceUsage?> GetBuiltinUsageAsync(
        string installId,
        CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(installId))
        {
            return null;
        }
        using var request = new HttpRequestMessage(HttpMethod.Get, KoKBuiltinService.UsageEndpoint);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", installId);
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        var body = await SendAndReadAsync(request, "KoK 内置", cancellationToken).ConfigureAwait(false);
        try
        {
            return KoKJson.Deserialize<BuiltinServiceUsage>(body);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public async Task<BuiltinServiceUsage> RedeemAsync(string installId, string code, CancellationToken token = default)
    {
        if (!Guid.TryParse(installId, out _) || string.IsNullOrWhiteSpace(code) || code.Trim().Length is < 8 or > 128)
            throw new ArgumentException("请检查兑换码是否完整");
        using var request = new HttpRequestMessage(HttpMethod.Post, KoKBuiltinService.RedeemEndpoint);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", installId);
        request.Content = new StringContent(JsonSerializer.Serialize(new { code = code.Trim() }), Encoding.UTF8, "application/json");
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
        deadline.CancelAfter(TimeSpan.FromSeconds(15));
        using var response = await _httpClient.SendAsync(request, deadline.Token).ConfigureAwait(false);
        if (!response.IsSuccessStatusCode)
            throw new InvalidOperationException((int)response.StatusCode switch
            {
                404 or 400 => "兑换码无效，请检查是否完整",
                409 => "这枚兑换码已使用，请刷新额度",
                _ => "兑换未确认，请先刷新额度"
            });
        var body = await response.Content.ReadAsStringAsync(deadline.Token).ConfigureAwait(false);
        return KoKJson.Deserialize<BuiltinServiceUsage>(body) is { IsPro: true } usage
            ? usage : throw new InvalidOperationException("未收到 Pro 权益，请刷新额度");
    }

    private HttpRequestMessage BuildRequest(
        IReadOnlyList<ChatMessage> messages,
        EngineConfig config,
        bool stream, bool dictation = false)
    {
        return config.Type switch
        {
            EngineType.OpenAICompatible => BuildOpenAIRequest(messages, config, stream, dictation),
            EngineType.Gemini => BuildGeminiRequest(messages, config, stream, dictation),
            _ => throw KoKServiceException.UnsupportedEngine(config.Name)
        };
    }

    private static HttpRequestMessage BuildOpenAIRequest(
        IReadOnlyList<ChatMessage> messages,
        EngineConfig config,
        bool stream, bool dictation)
    {
        if (!Uri.TryCreate(config.ApiUrl, UriKind.Absolute, out var uri))
        {
            throw InvalidConfig(config.Name, "接口地址无效");
        }

        var payload = new Dictionary<string, object?>
        {
            ["model"] = config.ModelName,
            ["messages"] = messages.Select(message => new Dictionary<string, object?>
            {
                ["role"] = message.RoleName,
                ["content"] = message.ImageJpeg is { Length: > 0 } photo && message.Role == ChatRole.User
                    ? new object[] { new { type = "image_url", image_url = new { url = "data:image/jpeg;base64," + photo } },
                                     new { type = "text", text = message.Content } }
                    : message.Content
            }).ToArray()
        };
        if (dictation && (uri.Host.Equals("api.deepseek.com", StringComparison.OrdinalIgnoreCase) ||
            (config.Id == KoKBuiltinService.ModelId && config.ApiUrl == KoKBuiltinService.Endpoint)))
        {
            // Understands the same options as macOS. Do not send provider-specific
            // fields to arbitrary OpenAI-compatible gateways or reasoning models.
            payload["thinking"] = new { type = "disabled" };
            payload["temperature"] = 0.2;
            payload["top_p"] = 0.9;
        }
        if (stream)
        {
            payload["stream"] = true;
        }

        var request = new HttpRequestMessage(HttpMethod.Post, uri);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", config.ApiKey);
        if (stream)
        {
            request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("text/event-stream"));
        }
        request.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");
        return request;
    }

    private static HttpRequestMessage BuildGeminiRequest(
        IReadOnlyList<ChatMessage> messages,
        EngineConfig config,
        bool stream, bool dictation)
    {
        var url = config.ApiUrl.Replace("{{MODEL}}", config.ModelName, StringComparison.Ordinal);
        url = stream
            ? url.Replace(":generateContent", ":streamGenerateContent", StringComparison.Ordinal)
            : url.Replace(":streamGenerateContent", ":generateContent", StringComparison.Ordinal);
        url += (url.Contains('?') ? "&" : "?") + "key=" + Uri.EscapeDataString(config.ApiKey);
        if (stream)
        {
            url += "&alt=sse";
        }
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri))
        {
            throw InvalidConfig(config.Name, "Gemini 接口地址无效");
        }

        string? systemText = null;
        var contents = new List<object>();
        foreach (var message in messages)
        {
            if (message.Role == ChatRole.System)
            {
                systemText = systemText is null ? message.Content : systemText + "\n" + message.Content;
            }
            else if (message.Role == ChatRole.User)
            {
                var parts = new List<object>();
                if (!dictation && !string.IsNullOrEmpty(systemText))
                {
                    parts.Add(new Dictionary<string, object?> { ["text"] = systemText });
                    systemText = null;
                }
                if (message.ImageJpeg is { Length: > 0 } photo)
                    parts.Add(new { inline_data = new { mime_type = "image/jpeg", data = photo } });
                parts.Add(new Dictionary<string, object?> { ["text"] = message.Content });
                contents.Add(new Dictionary<string, object?> { ["role"] = "user", ["parts"] = parts });
            }
            else
            {
                contents.Add(new Dictionary<string, object?>
                {
                    ["role"] = "model",
                    ["parts"] = new List<object>
                    {
                        new Dictionary<string, object?> { ["text"] = message.Content }
                    }
                });
            }
        }

        var payload = new Dictionary<string, object?> { ["contents"] = contents };
        if (dictation && !string.IsNullOrEmpty(systemText))
        {
            payload["systemInstruction"] = new { parts = new[] { new { text = systemText } } };
            payload["generationConfig"] = new { temperature = 0.2, topP = 0.9 };
        }
        var request = new HttpRequestMessage(HttpMethod.Post, uri)
        {
            Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json")
        };
        if (stream)
        {
            request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("text/event-stream"));
        }
        return request;
    }

    private async Task<string> SendAndReadAsync(
        HttpRequestMessage request,
        string engineName,
        CancellationToken cancellationToken)
    {
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutCts.CancelAfter(DefaultRequestTimeout);

        HttpResponseMessage response;
        try
        {
            response = await _httpClient.SendAsync(request, timeoutCts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw KoKServiceException.Timeout();
        }
        catch (HttpRequestException error)
        {
            throw KoKServiceException.Network(error);
        }

        using (response)
        {
            if (!response.IsSuccessStatusCode)
            {
                var errorBody = await ReadErrorBodyAsync(response, timeoutCts, cancellationToken).ConfigureAwait(false);
                throw KoKServiceException.ApiError(engineName, (int)response.StatusCode, errorBody);
            }

            try
            {
                return await response.Content.ReadAsStringAsync(timeoutCts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
            {
                throw KoKServiceException.Timeout();
            }
            catch (HttpRequestException error)
            {
                throw KoKServiceException.Network(error);
            }
            catch (IOException error)
            {
                throw KoKServiceException.Network(error);
            }
        }
    }

    private static async Task<string> ReadErrorBodyAsync(
        HttpResponseMessage response,
        CancellationTokenSource timeoutCts,
        CancellationToken cancellationToken)
    {
        try
        {
            return await response.Content.ReadAsStringAsync(timeoutCts.Token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            return "";
        }
        catch (Exception)
        {
            return "";
        }
    }

    private static KoKServiceException InvalidConfig(string engineName, string reason) =>
        new($"{engineName} 配置有误：{reason}", ServiceErrorKind.InvalidConfig, needsSettings: true);

    // Keep this helper local so parsing tests can call it without constructing an HTTP client.
    public static string? ExtractTextForTests(string json, EngineType type) =>
        KoKStreamParser.ExtractText(json, type);
}
