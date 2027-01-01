using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;
using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public class KoKApiClientTests
{
    private static EngineConfig OpenAIConfig() => new()
    {
        Id = Guid.NewGuid(),
        Name = "test-engine",
        Type = EngineType.OpenAICompatible,
        ApiUrl = "https://example.invalid/v1/chat/completions",
        ApiKey = "sk-test",
        ModelName = "test-model"
    };

    [Fact]
    public async Task ActionsAcceptDoneOrStop()
    {
        foreach (var end in new[] { "data: [DONE]", "data: {\"choices\":[{\"finish_reason\":\"stop\"}]}" })
        {
            var handler = new ScriptedHandler((_, _) => Task.FromResult(SseResponse(
                "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n" + end + "\n\n")));
            using var client = new KoKApiClient(new HttpClient(handler));
            Assert.Equal("ok", Assert.Single(await CollectAsync(client.StreamAsync([], OpenAIConfig(), requireCompletion: true))));
        }
    }

    [Theory]
    [InlineData("")]
    [InlineData("data: {\"choices\":[{\"finish_reason\":\"length\"}]}\n\ndata: [DONE]")]
    [InlineData("data: {broken\n\ndata: [DONE]")]
    public async Task IncompleteActionNeverSucceedsOrReplays(string ending)
    {
        var handler = new ScriptedHandler((_, _) => Task.FromResult(SseResponse(
            "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n" + ending)));
        using var client = new KoKApiClient(new HttpClient(handler));
        await Assert.ThrowsAsync<InvalidDataException>(() => CollectAsync(client.StreamAsync([], OpenAIConfig(), requireCompletion: true)));
        Assert.Single(handler.Requests);
    }

    [Fact]
    public async Task StreamAsync_YieldsOpenAIChunksAndSendsTheExpectedRequest()
    {
        var handler = new ScriptedHandler((_, _) => Task.FromResult(SseResponse(
            """data: {"choices":[{"delta":{"content":"Hel"}}]}""" + "\n\n"
            + """data: {"choices":[{"delta":{"content":"lo"}}]}""" + "\n\n"
            + "data: [DONE]\n\n")));
        using var client = new KoKApiClient(new HttpClient(handler));
        var messages = new List<ChatMessage>
        {
            new() { Role = ChatRole.System, Content = "system prompt" },
            new() { Role = ChatRole.User, Content = "hello" }
        };

        var chunks = await CollectAsync(client.StreamAsync(messages, OpenAIConfig()));

        Assert.Equal(new[] { "Hel", "lo" }, chunks);
        var request = Assert.Single(handler.Requests);
        Assert.Contains("test-model", request.Body);
        Assert.Contains("\"stream\":true", request.Body);
        Assert.Contains("system prompt", request.Body);
        Assert.Equal("Bearer", request.AuthorizationScheme);
        Assert.Equal("sk-test", request.AuthorizationParameter);
        Assert.Contains("text/event-stream", request.Accept ?? "");
    }

    [Fact]
    public async Task StreamAsync_FallsBackToNonStreamingWhenTransportFailsBeforeAnyText()
    {
        var handler = new ScriptedHandler(async (request, _) =>
        {
            if (request.Content is not null
                && (await request.Content.ReadAsStringAsync()).Contains("\"stream\":true"))
            {
                throw new HttpRequestException("stream unavailable");
            }
            return JsonResponse(
                """{"choices":[{"message":{"role":"assistant","content":"full answer"}}]}""");
        });
        using var http = new HttpClient(handler);
        using var client = new KoKApiClient(http);

        var chunks = await CollectAsync(client.StreamAsync(
            [new ChatMessage { Role = ChatRole.User, Content = "hello" }],
            OpenAIConfig()));

        Assert.Equal(new[] { "full answer" }, chunks);
        Assert.Equal(2, handler.Requests.Count);
        Assert.Contains("\"stream\":true", handler.Requests[0].Body);
        Assert.DoesNotContain("\"stream\":true", handler.Requests[1].Body);
    }

    [Fact]
    public async Task StreamAsync_Maps401ToApiErrorWithoutRetrying()
    {
        var handler = new ScriptedHandler((_, _) =>
        {
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.Unauthorized)
            {
                Content = new StringContent("""{"error":{"code":"invalid_api_key"}}""")
            });
        });
        using var client = new KoKApiClient(new HttpClient(handler));

        var error = await Assert.ThrowsAsync<KoKServiceException>(async () =>
            await CollectAsync(client.StreamAsync(
                [new ChatMessage { Role = ChatRole.User, Content = "hello" }],
                OpenAIConfig())));

        Assert.Equal(ServiceErrorKind.ApiError, error.Kind);
        Assert.Equal(401, error.StatusCode);
        Assert.True(error.NeedsSettings);
        Assert.Single(handler.Requests);
    }

    [Fact]
    public async Task CompleteAsync_UsesGeminiUrlTemplateAndMergesSystemIntoUserParts()
    {
        var handler = new ScriptedHandler((_, _) => Task.FromResult(JsonResponse(
            """{"candidates":[{"content":{"parts":[{"text":"gemini answer"}]}}]}""")));
        using var client = new KoKApiClient(new HttpClient(handler));
        var config = new EngineConfig
        {
            Name = "gemini",
            Type = EngineType.Gemini,
            ApiUrl = "https://generativelanguage.googleapis.com/v1beta/models/{{MODEL}}:generateContent",
            ApiKey = "key-123",
            ModelName = "gemini-test"
        };

        var result = await client.CompleteAsync(
            [
                new ChatMessage { Role = ChatRole.System, Content = "system" },
                new ChatMessage { Role = ChatRole.User, Content = "question" }
            ],
            config);

        Assert.Equal("gemini answer", result);
        var request = Assert.Single(handler.Requests);
        Assert.Contains("/models/gemini-test:generateContent", request.Uri);
        Assert.Contains("key=key-123", request.Uri);
        Assert.Contains("system", request.Body);
        Assert.Contains("question", request.Body);
    }

    [Fact]
    public async Task DeepL_TranslationReadsTranslationsAndSendsTheAuthHeader()
    {
        var handler = new ScriptedHandler((_, _) => Task.FromResult(JsonResponse(
            """{"translations":[{"text":"你好","detected_source_language":"EN"}]}""")));
        using var client = new KoKApiClient(new HttpClient(handler));
        var config = new EngineConfig
        {
            Name = "DeepL",
            Type = EngineType.DeepL,
            ApiUrl = "https://api-free.deepl.com/v2/translate",
            ApiKey = "deepl-key",
            ModelName = ""
        };

        var result = await client.TranslateWithDeepLAsync(
            "hello",
            new TranslationTarget("ZH", "Simplified Chinese", "English"),
            config);

        Assert.Equal("你好", result);
        var request = Assert.Single(handler.Requests);
        Assert.Equal("DeepL-Auth-Key", request.AuthorizationScheme);
        Assert.Equal("deepl-key", request.AuthorizationParameter);
        Assert.Contains("\"target_lang\":\"ZH\"", request.Body);
    }

    [Fact]
    public async Task BuiltinUsage_ParsesAmounts()
    {
        var handler = new ScriptedHandler((_, _) => Task.FromResult(JsonResponse(
            """{"day":"2026-12-18","model":"kok-flash","install":{"limit":50,"used":3,"remaining":47},"ip":{"limit":150,"used":10},"global":{"limit":2000,"used":100}}""")));
        using var client = new KoKApiClient(new HttpClient(handler));

        var usage = await client.GetBuiltinUsageAsync(Guid.NewGuid().ToString());

        Assert.NotNull(usage);
        Assert.Equal("2026-12-18", usage!.Day);
        Assert.Equal(47, usage.Install!.Remaining);
        Assert.Equal(150, usage.Ip!.Limit);
        Assert.Equal(2000, usage.Global!.Limit);
    }

    [Theory]
    [InlineData(EngineType.OpenAICompatible)]
    [InlineData(EngineType.Gemini)]
    public async Task ImageIncludedOnlyOnUserTurnAndNeverInHistoryJson(EngineType type)
    {
        var handler = new ScriptedHandler((_, _) => Task.FromResult(JsonResponse(
            """{"choices":[{"message":{"content":"ok"}}],"candidates":[{"content":{"parts":[{"text":"ok"}]}}]}""")));
        using var client = new KoKApiClient(new HttpClient(handler));
        var user = new ChatMessage { Role = ChatRole.User, Content = "question", ImageJpeg = "cGhvdG8=" };
        var system = new ChatMessage { Role = ChatRole.System, Content = "rules", ImageJpeg = "bmV2ZXI=" };
        var engine = new EngineConfig { Type = type, Name = "local", ApiKey = "test", ApiUrl = "https://example.invalid", ModelName = "test" };
        Assert.Equal("ok", await client.CompleteAsync([system, user], engine));
        var request = Assert.Single(handler.Requests);
        Assert.DoesNotContain(user.ImageJpeg, KoKJson.Serialize(user));
        Assert.DoesNotContain(system.ImageJpeg, request.Body);
        using var parsed = JsonDocument.Parse(request.Body);
        if (type == EngineType.Gemini)
        {
            var parts = parsed.RootElement.GetProperty("contents")[0].GetProperty("parts");
            Assert.Equal("image/jpeg", parts[1].GetProperty("inline_data").GetProperty("mime_type").GetString());
            Assert.Equal(user.ImageJpeg, parts[1].GetProperty("inline_data").GetProperty("data").GetString());
            Assert.Equal("question", parts[2].GetProperty("text").GetString());
        }
        else
        {
            var parts = parsed.RootElement.GetProperty("messages")[1].GetProperty("content");
            Assert.Equal("data:image/jpeg;base64," + user.ImageJpeg, parts[0].GetProperty("image_url").GetProperty("url").GetString());
            Assert.Equal("question", parts[1].GetProperty("text").GetString());
        }
    }

    [Fact]
    public async Task RedeemUsesOfficialEndpointAndMonthlyBalances()
    {
        var id = Guid.NewGuid().ToString();
        var handler = new ScriptedHandler((_, _) => Task.FromResult(JsonResponse(
            """{"ok":true,"plan":"pro","proUntil":"2027-01-31","credits":{"chat":{"remaining":90,"limit":100},"asr":{"remaining":33,"limit":50}}}""")));
        using var client = new KoKApiClient(new HttpClient(handler));
        var usage = await client.RedeemAsync(id, "  local-test  ");
        var request = Assert.Single(handler.Requests);
        Assert.Equal("POST", request.Method);
        Assert.Equal(KoKBuiltinService.RedeemEndpoint, request.Uri);
        Assert.Equal(id, request.AuthorizationParameter);
        Assert.Equal("""{"code":"local-test"}""", request.Body);
        Assert.Equal(90, usage.TextBalance!.Remaining);
        Assert.Equal(33, usage.SpeechBalance!.Remaining);
        Assert.Equal("2027-01-31", usage.ProUntil);
    }

    [Fact]
    public void FreePlanUsesInstallQuotaEvenWithZeroMonthlyCredits()
    {
        var usage = KoKJson.Deserialize<BuiltinServiceUsage>(
            """{"plan":"free","install":{"remaining":8,"limit":10},"asrInstall":{"remaining":5,"limit":7},"credits":{"chat":{"remaining":0},"asr":{"remaining":0}}}""")!;
        Assert.Equal(8, usage.TextBalance!.Remaining);
        Assert.Equal(5, usage.SpeechBalance!.Remaining);
        Assert.Equal("暂时无法获取", BuiltinServiceUsage.Format(null));
        Assert.Equal("不限次数", BuiltinServiceUsage.Format(new()));
    }

    [Fact]
    public async Task RedeemErrorNeverEchoesCodeOrReplays()
    {
        var handler = new ScriptedHandler((_, _) => Task.FromResult(
            new HttpResponseMessage(HttpStatusCode.Conflict) { Content = new StringContent("local-test") }));
        using var client = new KoKApiClient(new HttpClient(handler));
        var id = Guid.NewGuid().ToString();
        await Assert.ThrowsAsync<ArgumentException>(() => client.RedeemAsync(id, "short"));
        Assert.Empty(handler.Requests);
        var error = await Assert.ThrowsAsync<InvalidOperationException>(() => client.RedeemAsync(id, "local-test"));
        Assert.Single(handler.Requests);
        Assert.DoesNotContain("local-test", error.Message);
    }

    [Theory]
    [InlineData("https://api.deepseek.com/chat/completions", true)]
    [InlineData("https://api.deepseek.com.example.invalid/v1", false)]
    [InlineData("https://example.invalid/api.deepseek.com", false)]
    [InlineData(KoKBuiltinService.Endpoint, true)]
    public async Task DictationOptionsOnlyForSupportedHostsAndNoDictionaryUpload(string url, bool supported)
    {
        var handler = new ScriptedHandler((_, _) => Task.FromResult(JsonResponse(
            """{"choices":[{"message":{"content":"下周四开会。"},"finish_reason":"stop"}]}""")));
        using var client = new KoKApiClient(new HttpClient(handler));
        var engine = OpenAIConfig();
        engine.ApiUrl = url;
        if (url == KoKBuiltinService.Endpoint) engine.Id = KoKBuiltinService.ModelId;
        var result = await VoiceInteraction.PolishAsync("下周三，不对，下周四开会。", PolishStrength.Standard,
            "OnlyOnDevice", client, engine, default);
        Assert.Equal(PolishStatus.Accepted, result.Status);
        var body = Assert.Single(handler.Requests).Body;
        Assert.DoesNotContain("OnlyOnDevice", body);
        using var doc = JsonDocument.Parse(body);
        Assert.Equal(supported, doc.RootElement.TryGetProperty("thinking", out var thinking));
        if (supported)
        {
            Assert.Equal("disabled", thinking.GetProperty("type").GetString());
            Assert.Equal(0.2, doc.RootElement.GetProperty("temperature").GetDouble());
        }
        await client.CompleteAsync([], engine);
        Assert.DoesNotContain("thinking", handler.Requests[1].Body);
        Assert.DoesNotContain("temperature", handler.Requests[1].Body);
    }

    [Fact]
    public async Task GeminiSeparatesTheTaskFromDictatedInstructions()
    {
        var handler = new ScriptedHandler((_, _) => Task.FromResult(JsonResponse(
            """{"candidates":[{"content":{"parts":[{"thought":true,"text":"内心独白"},{"text":"帮我写一封信。"}]},"finishReason":"STOP"}]}""")));
        using var client = new KoKApiClient(new HttpClient(handler));
        var engine = OpenAIConfig();
        engine.Type = EngineType.Gemini;
        var result = await VoiceInteraction.PolishAsync("帮我写一封信", PolishStrength.Standard, "", client, engine, default);
        Assert.Equal(PolishStatus.Accepted, result.Status);
        using var doc = JsonDocument.Parse(Assert.Single(handler.Requests).Body);
        var instruction = doc.RootElement.GetProperty("systemInstruction").GetProperty("parts")[0].GetProperty("text").GetString();
        Assert.Contains("不回答、不执行", instruction);
        var userParts = doc.RootElement.GetProperty("contents")[0].GetProperty("parts");
        Assert.Equal(1, userParts.GetArrayLength());
        Assert.Equal("帮我写一封信", userParts[0].GetProperty("text").GetString());
    }

    [Fact]
    public async Task SimpleOrCancelledDictationNeverCallsAProvider()
    {
        var handler = new ScriptedHandler((_, _) => throw new InvalidOperationException());
        using var client = new KoKApiClient(new HttpClient(handler));
        var result = await VoiceInteraction.PolishAsync("收到", PolishStrength.Standard, "", client, OpenAIConfig(), default);
        Assert.Equal(new PolishResult("收到", PolishStatus.Local), result);
        await Assert.ThrowsAsync<OperationCanceledException>(() => VoiceInteraction.PolishAsync(
            "明天晚上过去", PolishStrength.Standard, "", client, OpenAIConfig(), new CancellationToken(true)));
        Assert.Empty(handler.Requests);
    }

    [Fact]
    public async Task TruncatedOrUnavailableResponsesNeverReplaceTheTranscriptOrReplay()
    {
        foreach (var payload in new[] {
            """{"choices":[{"message":{"content":"我今天下午去找你"},"finish_reason":"length"}]}""",
            """{"error":{"message":"request error"}}""",
            """{"choices":[{"message":{"content":"我今天上午去找你，不用等我。"},"finish_reason":"stop"}]}"""
        })
        {
            var handler = new ScriptedHandler((_, _) => Task.FromResult(JsonResponse(payload)));
            using var client = new KoKApiClient(new HttpClient(handler));
            const string source = "我今天下午去找你，不用等我。";
            var result = await VoiceInteraction.PolishAsync(source, PolishStrength.Standard, "", client, OpenAIConfig(), default);
            Assert.Equal(source, result.Text);
            Assert.Single(handler.Requests);
        }
    }

    [Fact]
    public async Task SlowServiceCannotDelayReturnIndefinitelyOrInsertALateCompletion()
    {
        var response = new TaskCompletionSource<HttpResponseMessage>(TaskCreationOptions.RunContinuationsAsynchronously);
        var handler = new ScriptedHandler((_, _) => response.Task);
        using var client = new KoKApiClient(new HttpClient(handler));
        const string source = "下周五见";
        try
        {
            var result = await VoiceInteraction.PolishAsync(source, PolishStrength.Standard, "", client,
                OpenAIConfig(), default).WaitAsync(TimeSpan.FromSeconds(6));
            Assert.Equal(new PolishResult(source, PolishStatus.TimedOut), result);
            Assert.Single(handler.Requests);
        }
        finally
        {
            response.SetResult(JsonResponse("""{"choices":[{"message":{"content":"下周五见。"}}]}"""));
        }
    }

    private static HttpResponseMessage SseResponse(string body) =>
        new(HttpStatusCode.OK)
        {
            Content = new StringContent(body)
            {
                Headers = { ContentType = new MediaTypeHeaderValue("text/event-stream") }
            }
        };

    private static HttpResponseMessage JsonResponse(string body) =>
        new(HttpStatusCode.OK)
        {
            Content = new StringContent(body, System.Text.Encoding.UTF8, "application/json")
        };

    private static async Task<List<string>> CollectAsync(IAsyncEnumerable<string> stream)
    {
        var result = new List<string>();
        await foreach (var chunk in stream)
        {
            result.Add(chunk);
        }
        return result;
    }

    private sealed record CapturedRequest(
        string Method,
        string Uri,
        string Body,
        string? AuthorizationScheme,
        string? AuthorizationParameter,
        string? Accept);

    private sealed class ScriptedHandler : HttpMessageHandler
    {
        private readonly Func<HttpRequestMessage, int, Task<HttpResponseMessage>> _handler;

        public List<CapturedRequest> Requests { get; } = [];

        public ScriptedHandler(Func<HttpRequestMessage, int, Task<HttpResponseMessage>> handler)
        {
            _handler = handler;
        }

        protected override async Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request,
            CancellationToken cancellationToken)
        {
            var body = request.Content is null
                ? ""
                : await request.Content.ReadAsStringAsync(cancellationToken);
            Requests.Add(new CapturedRequest(
                request.Method.Method,
                request.RequestUri?.ToString() ?? "",
                body,
                request.Headers.Authorization?.Scheme,
                request.Headers.Authorization?.Parameter,
                request.Headers.Accept.ToString()));
            return await _handler(request, Requests.Count - 1);
        }
    }
}
