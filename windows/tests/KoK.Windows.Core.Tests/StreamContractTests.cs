using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

/// <summary>
/// Cross-platform contract tests. The same JSON samples under tests/contracts/streaming
/// are consumed by KoKTests/StreamContractTests.swift, so both clients agree on when an
/// HTTP 200 stream completes and when a top-level SSE error must surface instead.
/// </summary>
public class StreamContractTests
{
    private static readonly string ContractsDirectory =
        Path.Combine(AppContext.BaseDirectory, "contracts");

    public static IEnumerable<object[]> SampleFiles() =>
        Directory.EnumerateFiles(ContractsDirectory, "*.json")
            .OrderBy(path => path, StringComparer.Ordinal)
            .Select(path => new object[] { Path.GetFileName(path) });

    [Fact]
    public void SharedSamples_CoverRequiredStreamCases()
    {
        var samples = LoadSamples();

        Assert.True(samples.Count >= 10, $"Expected the shared contract set, found {samples.Count} samples.");
        var ids = samples.Select(sample => sample.Id).ToHashSet(StringComparer.Ordinal);
        Assert.Equal(samples.Count, ids.Count);
        foreach (var required in new[]
                 {
                     "openai-stream-normal",
                     "openai-stream-partial-then-error",
                     "openai-stream-error-before-content",
                     "openai-stream-error-null",
                     "openai-stream-nested-error",
                     "openai-stream-empty-body",
                     "openai-stream-whitespace-body",
                     "gemini-stream-partial-then-error"
                 })
        {
            Assert.Contains(required, ids);
        }
    }

    [Fact]
    public void StreamErrorPayload_OnlyAcceptsTopLevelNonNullError()
    {
        Assert.True(KoKStreamParser.IsStreamErrorPayload("""{"error":{"code":"x"}}"""));
        Assert.True(KoKStreamParser.IsStreamErrorPayload("""{"error":"x"}"""));
        Assert.True(KoKStreamParser.IsStreamErrorPayload("""{"error":{}}"""));
        Assert.False(KoKStreamParser.IsStreamErrorPayload("""{"error":null}"""));
        Assert.False(KoKStreamParser.IsStreamErrorPayload(
            """{"choices":[{"delta":{"content":"ok"},"error":{"code":"nested"}}]}"""));
        Assert.False(KoKStreamParser.IsStreamErrorPayload("not json"));
        Assert.False(KoKStreamParser.IsStreamErrorPayload("[DONE]"));
    }

    [Theory]
    [MemberData(nameof(SampleFiles))]
    public async Task StreamAsync_MatchesSharedContract(string fileName)
    {
        var sample = LoadSample(Path.Combine(ContractsDirectory, fileName));
        var handler = new ContractHandler(sample);
        using var http = new HttpClient(handler);
        using var client = new KoKApiClient(http);

        var chunks = new List<string>();
        KoKServiceException? error = null;
        try
        {
            await foreach (var chunk in client.StreamAsync(Messages(), sample.ToConfig()))
            {
                chunks.Add(chunk);
            }
        }
        catch (KoKServiceException exception)
        {
            error = exception;
        }

        Assert.Equal(sample.Expected.Chunks, chunks);

        if (sample.Expected.StreamError)
        {
            Assert.NotNull(error);
            Assert.Equal(ServiceErrorKind.ApiError, error!.Kind);
            Assert.Equal(sample.HttpStatus, error.StatusCode);
            Assert.DoesNotContain("{\"error\"", error.Message);
            if (sample.Expected.ErrorCode is { } errorCode)
            {
                Assert.Contains(errorCode, error.Detail ?? "");
            }
            if (sample.Expected.NeedsSettings is { } needsSettings)
            {
                Assert.Equal(needsSettings, error.NeedsSettings);
            }
        }
        else
        {
            Assert.Null(error);
        }

        // The shared stream request must be sent exactly once; an in-band SSE error is a
        // real answer, not a reason to replay the prompt through CompleteAsync.
        Assert.Equal(1, handler.Requests);

        if (sample.Expected.BlankBody)
        {
            var empty = await Assert.ThrowsAsync<KoKServiceException>(
                () => client.CompleteAsync(Messages(), sample.ToConfig()));
            Assert.Equal(ServiceErrorKind.EmptyResponse, empty.Kind);
        }
    }

    [Fact]
    public async Task RelayInBandError_ShowsStableChineseHintWithoutJsonOrFallback()
    {
        var sample = LoadSample(Path.Combine(ContractsDirectory, "openai-stream-partial-then-error.json"));
        var handler = new ContractHandler(sample);
        using var http = new HttpClient(handler);
        using var client = new KoKApiClient(http);

        var chunks = new List<string>();
        var error = await Assert.ThrowsAsync<KoKServiceException>(async () =>
        {
            await foreach (var chunk in client.StreamAsync(Messages(), sample.ToConfig()))
            {
                chunks.Add(chunk);
            }
        });

        Assert.Equal(new[] { "部分内容" }, chunks);
        Assert.Equal(ServiceErrorKind.ApiError, error.Kind);
        Assert.Equal(200, error.StatusCode);
        Assert.False(error.NeedsSettings);
        Assert.Contains("内置服务暂时不可用", error.Message);
        Assert.DoesNotContain("\"error\"", error.Message);
        Assert.DoesNotContain("HTTP 200", error.Message);
        Assert.Contains("kok_upstream_unavailable", error.Detail);
        Assert.Equal(1, handler.Requests);
    }

    [Fact]
    public async Task UnknownStringStreamError_ShowsGenericHintWithoutEchoingProviderText()
    {
        var sample = LoadSample(Path.Combine(ContractsDirectory, "openai-stream-error-string.json"));
        var handler = new ContractHandler(sample);
        using var http = new HttpClient(handler);
        using var client = new KoKApiClient(http);

        var chunks = new List<string>();
        var error = await Assert.ThrowsAsync<KoKServiceException>(async () =>
        {
            await foreach (var chunk in client.StreamAsync(Messages(), sample.ToConfig()))
            {
                chunks.Add(chunk);
            }
        });

        Assert.Equal(new[] { "Hi" }, chunks);
        Assert.Equal(ServiceErrorKind.ApiError, error.Kind);
        Assert.Equal(200, error.StatusCode);
        Assert.False(error.NeedsSettings);
        Assert.Contains("模型服务返回错误", error.Message);
        Assert.DoesNotContain("upstream connection lost", error.Message);
        Assert.Contains("upstream connection lost", error.Detail);
        Assert.Equal(1, handler.Requests);
    }

    private static List<ChatMessage> Messages() =>
        [new ChatMessage { Role = ChatRole.User, Content = "hello" }];

    private static List<Sample> LoadSamples() =>
        Directory.EnumerateFiles(ContractsDirectory, "*.json")
            .OrderBy(path => path, StringComparer.Ordinal)
            .Select(LoadSample)
            .ToList();

    private static Sample LoadSample(string path)
    {
        using var document = JsonDocument.Parse(File.ReadAllText(path));
        var root = document.RootElement;
        var expected = root.GetProperty("expected");
        return new Sample(
            root.GetProperty("id").GetString() ?? "",
            root.GetProperty("protocol").GetString() ?? "",
            root.GetProperty("contentType").GetString() ?? "text/event-stream",
            root.GetProperty("httpStatus").GetInt32(),
            root.GetProperty("body").GetString() ?? "",
            new Expected(
                expected.GetProperty("chunks").EnumerateArray()
                    .Select(chunk => chunk.GetString() ?? "")
                    .ToArray(),
                expected.GetProperty("streamError").GetBoolean(),
                expected.TryGetProperty("errorCode", out var errorCode)
                && errorCode.ValueKind == JsonValueKind.String
                    ? errorCode.GetString()
                    : null,
                expected.TryGetProperty("needsSettings", out var needsSettings)
                && needsSettings.ValueKind != JsonValueKind.Null
                    ? needsSettings.GetBoolean()
                    : null,
                expected.GetProperty("blankBody").GetBoolean()));
    }

    /// <summary>
    /// Shared sample expectations. Chunks are the exact text chunks the stream must emit
    /// before completing or failing. StreamError marks an in-band top-level SSE error that
    /// must surface instead of completing. ErrorCode, when present, must appear in the
    /// error detail. NeedsSettings, when present, asserts the actionable-error flag.
    /// BlankBody means the raw body has no non-whitespace bytes, so the body check must
    /// report an empty response.
    /// </summary>
    private sealed record Expected(
        IReadOnlyList<string> Chunks,
        bool StreamError,
        string? ErrorCode,
        bool? NeedsSettings,
        bool BlankBody);

    private sealed record Sample(
        string Id,
        string Protocol,
        string ContentType,
        int HttpStatus,
        string Body,
        Expected Expected)
    {
        public EngineConfig ToConfig() => Protocol switch
        {
            "openai" => new EngineConfig
            {
                Id = Guid.Parse("00000000-0000-0000-0000-000000000001"),
                Name = "contract-engine",
                Type = EngineType.OpenAICompatible,
                ApiUrl = "https://contract.invalid/v1/chat/completions",
                ApiKey = "sk-contract",
                ModelName = "contract-model"
            },
            "gemini" => new EngineConfig
            {
                Id = Guid.Parse("00000000-0000-0000-0000-000000000002"),
                Name = "contract-engine",
                Type = EngineType.Gemini,
                ApiUrl = "https://contract.invalid/v1beta/models/{{MODEL}}:generateContent",
                ApiKey = "contract-key",
                ModelName = "contract-model"
            },
            _ => throw new InvalidOperationException(
                $"Unknown protocol '{Protocol}' in shared sample {Id}.")
        };
    }

    private sealed class ContractHandler : HttpMessageHandler
    {
        private readonly Sample _sample;

        public ContractHandler(Sample sample)
        {
            _sample = sample;
        }

        public int Requests { get; private set; }

        protected override Task<HttpResponseMessage> SendAsync(
            HttpRequestMessage request,
            CancellationToken cancellationToken)
        {
            Requests++;
            var content = new StringContent(_sample.Body, Encoding.UTF8);
            content.Headers.ContentType = MediaTypeHeaderValue.Parse(_sample.ContentType);
            return Task.FromResult(new HttpResponseMessage((HttpStatusCode)_sample.HttpStatus)
            {
                Content = content
            });
        }
    }
}
