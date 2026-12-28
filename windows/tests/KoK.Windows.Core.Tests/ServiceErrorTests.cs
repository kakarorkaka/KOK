using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public class ServiceErrorTests
{
    [Theory]
    [InlineData("HTTP 401: invalid_api_key", ApiProblem.InvalidKey)]
    [InlineData("HTTP 404: model_not_found", ApiProblem.ModelNotFound)]
    [InlineData("HTTP 429: rate limit", ApiProblem.RateLimited)]
    [InlineData("HTTP 429: kok_quota_exceeded", ApiProblem.BuiltinQuotaExceeded)]
    [InlineData("HTTP 400: context_length_exceeded", ApiProblem.ContextTooLong)]
    [InlineData("HTTP 503: service unavailable", ApiProblem.ServiceUnavailable)]
    public void Classify_MapsKnownProviderErrors(string detail, ApiProblem expected)
    {
        Assert.Equal(expected, ApiProblemExtensions.Classify(detail));
    }

    [Theory]
    [InlineData("HTTP 200: kok_upstream_unavailable", ApiProblem.BuiltinUnavailable, false)]
    [InlineData("HTTP 200: kok_upstream_busy", ApiProblem.BuiltinBusy, false)]
    [InlineData("HTTP 200: kok_upstream_timeout", ApiProblem.Timeout, false)]
    [InlineData("HTTP 200: kok_empty_response", ApiProblem.EmptyResponse, false)]
    [InlineData("HTTP 200: kok_credits_exceeded", ApiProblem.BuiltinCreditsExceeded, true)]
    [InlineData("HTTP 200: kok_internal_error", ApiProblem.BuiltinUnavailable, false)]
    public void Classify_MapsBuiltinRelayCodesIndependentlyOfHttpStatus(
        string detail,
        ApiProblem expected,
        bool needsSettings)
    {
        var problem = ApiProblemExtensions.Classify(detail);

        Assert.Equal(expected, problem);
        Assert.Equal(needsSettings, problem.NeedsEngineSettings());
        Assert.False(string.IsNullOrEmpty(problem.Hint()));
    }

    [Theory]
    [InlineData("HTTP 500: upstream timeout 504", ApiProblem.Unknown)]
    [InlineData("HTTP 200: provider error 408", ApiProblem.Unknown)]
    [InlineData("HTTP 500: model 404 400 401 429 502 503", ApiProblem.Unknown)]
    [InlineData("HTTP 503: request id 400401408", ApiProblem.ServiceUnavailable)]
    [InlineData("HTTP 504: gateway timeout", ApiProblem.Timeout)]
    [InlineData("HTTP 408: request timeout", ApiProblem.Timeout)]
    [InlineData("HTTP 200: insufficient_quota", ApiProblem.InsufficientBalance)]
    public void Classify_OnlyTreatsHttpPrefixAsStatus(string detail, ApiProblem expected)
    {
        Assert.Equal(expected, ApiProblemExtensions.Classify(detail));
    }

    [Fact]
    public void ApiError_CarriesActionableMessageAndSettingsFlag()
    {
        var error = KoKServiceException.ApiError("测试引擎", 401, "{\"error\":\"invalid_api_key\"}");

        Assert.Equal(ServiceErrorKind.ApiError, error.Kind);
        Assert.Equal(401, error.StatusCode);
        Assert.True(error.NeedsSettings);
        Assert.Contains("API Key 无效", error.Message);
    }

    [Fact]
    public void StreamApiError_UsesStableChineseHintWithoutRawJson()
    {
        var error = KoKServiceException.ApiError(
            "测试引擎",
            200,
            "kok_upstream_unavailable: 内置服务暂时不可用，请稍后再试或添加自己的引擎。",
            includeRawDetail: false);

        Assert.Equal(ServiceErrorKind.ApiError, error.Kind);
        Assert.Equal(200, error.StatusCode);
        Assert.False(error.NeedsSettings);
        Assert.True(error.IsRetryable);
        Assert.Contains("内置服务暂时不可用", error.Message);
        Assert.DoesNotContain("{\"error\"", error.Message);
        Assert.DoesNotContain("HTTP 200", error.Message);
        Assert.Contains("kok_upstream_unavailable", error.Detail);
    }

    [Fact]
    public void StreamApiError_KeepsQuotaSettingsFlag()
    {
        var error = KoKServiceException.ApiError(
            "测试引擎",
            200,
            "insufficient_quota: You exceeded your current quota",
            includeRawDetail: false);

        Assert.Equal(ServiceErrorKind.ApiError, error.Kind);
        Assert.True(error.NeedsSettings);
        Assert.Contains("账户余额不足", error.Message);
        Assert.Contains("insufficient_quota", error.Detail);
    }

    [Fact]
    public void StreamApiError_UnknownError_DoesNotEchoRawText()
    {
        var error = KoKServiceException.ApiError(
            "测试引擎",
            200,
            "private-upstream-text",
            includeRawDetail: false);

        Assert.Equal(ServiceErrorKind.ApiError, error.Kind);
        Assert.Equal(200, error.StatusCode);
        Assert.False(error.NeedsSettings);
        Assert.Contains("模型服务返回错误", error.Message);
        Assert.DoesNotContain("private-upstream-text", error.Message);
        Assert.Contains("private-upstream-text", error.Detail);
    }

    [Fact]
    public void MissingKey_IsMarkedAsSettingsProblem()
    {
        var error = KoKServiceException.MissingApiKey("测试引擎");

        Assert.Equal(ServiceErrorKind.MissingApiKey, error.Kind);
        Assert.True(error.NeedsSettings);
        Assert.Contains("测试引擎", error.Message);
    }

    [Fact]
    public void ContextTooLong_IsNotASettingsProblem()
    {
        var problem = ApiProblemExtensions.Classify("HTTP 400: context_length_exceeded");

        Assert.Equal(ApiProblem.ContextTooLong, problem);
        Assert.False(problem.NeedsEngineSettings());
    }
}
