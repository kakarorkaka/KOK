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
