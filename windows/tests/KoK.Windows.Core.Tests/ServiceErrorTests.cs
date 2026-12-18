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
