using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace KoK.Windows.Core;

public sealed record TencentHyASRConfiguration(string AppId, string SecretId, string SecretKey)
{
    public bool IsComplete =>
        !string.IsNullOrWhiteSpace(AppId)
        && !string.IsNullOrWhiteSpace(SecretId)
        && !string.IsNullOrWhiteSpace(SecretKey);
}

/// <summary>腾讯云实时语音识别的签名与结果合并规则，和 macOS 客户端保持一致。</summary>
public static class TencentHyASRProtocol
{
    public const string Host = "asr.cloud.tencent.com";
    public const string EngineModel = "Hy-ASR";
    public const int UrlLifetimeSeconds = 3600;

    public static string? MakeSignedUrl(
        TencentHyASRConfiguration configuration,
        Guid voiceId,
        long timestamp,
        long nonce,
        string? hotwordList = null)
    {
        var appId = configuration.AppId.Trim();
        var secretId = configuration.SecretId.Trim();
        var secretKey = configuration.SecretKey.Trim();
        if (appId.Length == 0 || secretId.Length == 0 || secretKey.Length == 0)
        {
            return null;
        }

        var parameters = new List<KeyValuePair<string, string>>
        {
            new("engine_model_type", EngineModel),
            new("expired", (timestamp + UrlLifetimeSeconds).ToString()),
            new("needvad", "1"),
            new("nonce", nonce.ToString()),
            new("secretid", secretId),
            new("timestamp", timestamp.ToString()),
            new("voice_format", "1"),
            new("voice_id", voiceId.ToString()),
        };
        if (!string.IsNullOrEmpty(hotwordList))
        {
            parameters.Add(new("hotword_list", hotwordList));
        }
        parameters.Sort((left, right) => string.CompareOrdinal(left.Key, right.Key));

        var canonicalQuery = string.Join("&",
            parameters.Select(pair => $"{pair.Key}={pair.Value}"));
        var signingText = $"{Host}/asr/v2/{appId}?{canonicalQuery}";
        using var hmac = new HMACSHA1(Encoding.UTF8.GetBytes(secretKey));
        var signature = Convert.ToBase64String(hmac.ComputeHash(Encoding.UTF8.GetBytes(signingText)));
        var query = string.Join("&",
            parameters.Select(pair =>
                $"{Uri.EscapeDataString(pair.Key)}={Uri.EscapeDataString(pair.Value)}"));
        return $"wss://{Host}/asr/v2/{appId}?{query}&signature={Uri.EscapeDataString(signature)}";
    }

    public static string HandshakeMessage(int code, string message) => code switch
    {
        4001 => $"腾讯云语音识别参数不合法：{message}",
        4002 => "腾讯云语音识别未授权：请主账号给当前子账号授予 QcloudASRFullAccess",
        4003 => "腾讯云语音识别服务未开通，请先在控制台开通",
        4004 => "腾讯云语音识别资源包或后付费未开通，请到控制台开通后付费或购买资源包",
        4005 => "腾讯云账号已欠费，语音识别已停服",
        4006 => "腾讯云语音识别并发超限，请稍后重试",
        4007 => "腾讯云语音识别无法解码上传的音频",
        4008 => "腾讯云语音识别等待音频超时，请重试",
        4009 => "腾讯云语音识别连接已断开，请重试",
        5000 or 5001 or 5002 => "腾讯云语音识别服务暂时不可用，请重试",
        _ => $"腾讯云语音识别失败（{code}）：{message}",
    };
}

public static class TencentHyASRHotwords
{
    public const int MaximumCount = 128;

    public static string[] PersonalTerms(string? text) => (text ?? "")
        .Split(['\r', '\n'], StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)
        .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();

    public static bool ValidTerm(string term) => term.Length is > 0 and <= 30 &&
        !term.Any(c => char.IsWhiteSpace(c) || char.IsControl(c) || c is '|' or ',');

    // User-provided terms take priority over the built-in technical terms.
    public static readonly IReadOnlyList<string> BuiltInTerms =
    [
        "API", "API Key", "JSON", "HTTP", "HTTPS", "URL", "SDK", "CLI",
        "bug", "error", "log", "stack trace", "commit", "branch", "merge",
        "pull request", "PR", "issue", "token", "prompt", "model", "agent",
        "Swift", "SwiftUI", "Xcode", "macOS", "iOS", "Python", "JavaScript",
        "TypeScript", "Rust", "Go", "Java", "SQL", "Docker", "Git", "GitHub",
        "DeepSeek", "OpenAI", "ChatGPT", "Gemini", "Claude", "Qwen", "通义千问",
        "混元", "豆包", "智谱", "月之暗面", "Moonshot",
    ];

    public static string Make(
        IEnumerable<string> contextual,
        IEnumerable<string> builtIn)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var entries = new List<string>();

        void Add(string? rawTerm, int weight)
        {
            var term = (rawTerm ?? "").Trim();
            if (!ValidTerm(term)) return;
            if (!seen.Add(term)) return;
            entries.Add($"{term}|{weight}");
        }

        foreach (var term in contextual) Add(term, 8);
        foreach (var term in builtIn) Add(term, 3);
        return string.Join(",", entries.Take(MaximumCount));
    }
}

/// <summary>
/// 腾讯云返回的是「一段话」的当前文本，不是累计全文。index 逐句递增；
/// slice_type=1 时同 index 的文字会变，slice_type=2 时定稿。
/// </summary>
public sealed class TencentHyASRTranscriptAccumulator
{
    private readonly SortedDictionary<int, string> _segments = new();

    public string Text => string.Concat(_segments.Values);

    public void Reset() => _segments.Clear();

    public string Accept(int index, string text, int? sliceType)
    {
        if (index < 0) return Text;
        if (sliceType == 0 && text.Length == 0) return Text;
        if (text.Length > 0 || sliceType == 2)
        {
            _segments[index] = text;
        }
        return Text;
    }
}

public sealed class TencentHyASRSignResponse
{
    public string Url { get; set; } = "";
    public string VoiceId { get; set; } = "";
    public long ExpiresAt { get; set; }
    public string EngineModelType { get; set; } = "";
}

public static class TencentHyASRBuiltinSigner
{
    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromSeconds(12) };

    private sealed class ErrorEnvelope
    {
        public ErrorDetail? Error { get; set; }
    }

    private sealed class ErrorDetail
    {
        public string Message { get; set; } = "";
    }

    public static async Task<Uri> RequestSignedUrlAsync(
        string installId,
        Guid voiceId,
        string? hotwordList,
        CancellationToken cancellationToken = default)
    {
        var payload = new Dictionary<string, string>
        {
            ["voice_id"] = voiceId.ToString(),
        };
        if (!string.IsNullOrEmpty(hotwordList))
        {
            payload["hotword_list"] = hotwordList;
        }

        using var request = new HttpRequestMessage(HttpMethod.Post, KoKBuiltinService.AsrSignEndpoint);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", installId);
        request.Content = new StringContent(
            JsonSerializer.Serialize(payload, KoKJson.Options),
            Encoding.UTF8,
            "application/json");

        try
        {
            using var response = await Http
                .SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken)
                .ConfigureAwait(false);
            var body = await response.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);
            if (!response.IsSuccessStatusCode)
            {
                string? detail = null;
                try
                {
                    detail = JsonSerializer.Deserialize<ErrorEnvelope>(body, KoKJson.Options)?.Error?.Message;
                }
                catch
                {
                    // fall through to the status-based message
                }
                throw new InvalidOperationException(
                    string.IsNullOrWhiteSpace(detail)
                        ? $"KoK 内置混元 ASR 暂时不可用（{(int)response.StatusCode}）"
                        : detail);
            }

            var parsed = JsonSerializer.Deserialize<TencentHyASRSignResponse>(body, KoKJson.Options);
            if (parsed is not null
                && Uri.TryCreate(parsed.Url, UriKind.Absolute, out var url)
                && url.Scheme == "wss"
                && string.Equals(url.Host, TencentHyASRProtocol.Host, StringComparison.OrdinalIgnoreCase))
            {
                return url;
            }
            throw new InvalidOperationException("KoK 内置混元 ASR 返回的签名地址无效");
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception error)
        {
            if (error is InvalidOperationException) throw;
            throw new InvalidOperationException($"KoK 内置混元 ASR 连不上：{error.Message}", error);
        }
    }
}
