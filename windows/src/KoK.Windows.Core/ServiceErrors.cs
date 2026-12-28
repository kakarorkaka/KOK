using System.Globalization;

namespace KoK.Windows.Core;

public enum ApiProblem
{
    InsufficientBalance,
    BuiltinQuotaExceeded,
    BuiltinCreditsExceeded,
    BuiltinUnavailable,
    BuiltinBusy,
    Timeout,
    EmptyResponse,
    InvalidKey,
    ModelNotFound,
    BadRequest,
    RateLimited,
    ContextTooLong,
    ServiceUnavailable,
    Unknown
}

public static class ApiProblemExtensions
{
    public static ApiProblem Classify(string detail)
    {
        var lower = detail.ToLowerInvariant();
        var status = HttpStatus(detail);

        if (lower.Contains("kok_credits_exceeded") || detail.Contains("本月额度")
            || detail.Contains("本月的内置额度"))
            return ApiProblem.BuiltinCreditsExceeded;
        if (lower.Contains("kok_quota_exceeded") || detail.Contains("今日内置额度"))
            return ApiProblem.BuiltinQuotaExceeded;
        if (lower.Contains("kok_upstream_unavailable") || lower.Contains("kok_internal_error"))
            return ApiProblem.BuiltinUnavailable;
        if (lower.Contains("kok_upstream_busy"))
            return ApiProblem.BuiltinBusy;
        if (lower.Contains("kok_empty_response"))
            return ApiProblem.EmptyResponse;
        if (lower.Contains("kok_upstream_timeout") || status == 408 || status == 504)
            return ApiProblem.Timeout;
        if (lower.Contains("context_length_exceeded") || lower.Contains("kok_context_too_long")
            || lower.Contains("maximum context"))
            return ApiProblem.ContextTooLong;
        if (lower.Contains("insufficient balance") || lower.Contains("insufficient_quota")
            || lower.Contains("quota exceeded") || detail.Contains("余额不足"))
            return ApiProblem.InsufficientBalance;
        if (lower.Contains("invalid_api_key") || lower.Contains("invalid api key")
            || lower.Contains("unauthorized") || status == 401)
            return ApiProblem.InvalidKey;
        if (lower.Contains("model_not_found") || lower.Contains("model not found")
            || lower.Contains("no such model") || lower.Contains("does not exist")
            || status == 404)
            return ApiProblem.ModelNotFound;
        if (lower.Contains("bad_request") || lower.Contains("bad request") || status == 400)
            return ApiProblem.BadRequest;
        if (lower.Contains("rate limit") || lower.Contains("too many requests") || status == 429)
            return ApiProblem.RateLimited;
        if (lower.Contains("service unavailable") || lower.Contains("overloaded")
            || status == 502 || status == 503)
            return ApiProblem.ServiceUnavailable;
        return ApiProblem.Unknown;
    }

    /// <summary>
    /// Reads the status from the "HTTP {status}" prefix produced by ApiErrorDetail.
    /// Provider text after the prefix must not be mistaken for a status code.
    /// </summary>
    private static int? HttpStatus(string detail)
    {
        const string prefix = "HTTP ";
        if (!detail.StartsWith(prefix, StringComparison.Ordinal))
        {
            return null;
        }
        var start = prefix.Length;
        var end = start;
        while (end < detail.Length && detail[end] is >= '0' and <= '9')
        {
            end++;
        }
        if (end == start || (end < detail.Length && detail[end] != ':'))
        {
            return null;
        }
        return int.TryParse(detail.AsSpan(start, end - start), NumberStyles.None,
            CultureInfo.InvariantCulture, out var status) ? status : null;
    }

    public static string? Hint(this ApiProblem problem) => problem switch
    {
        ApiProblem.InsufficientBalance => "账户余额不足，请到服务商后台充值，或换一个引擎",
        ApiProblem.BuiltinQuotaExceeded => "内置服务今日额度已用完，明天会自动恢复；也可以添加自己的引擎",
        ApiProblem.BuiltinCreditsExceeded => "内置服务本月额度已用完，下个月 1 日恢复；也可以添加自己的引擎",
        ApiProblem.BuiltinUnavailable => "内置服务暂时不可用，请稍后再试或切换服务",
        ApiProblem.BuiltinBusy => "内置服务繁忙，请稍后再试",
        ApiProblem.Timeout => "等待响应超时，请重试",
        ApiProblem.EmptyResponse => "没有返回有效内容，请重试",
        ApiProblem.InvalidKey => "API Key 无效或已过期，请到设置里重新填写",
        ApiProblem.ModelNotFound => "这个模型不存在或已下线，去设置里换一个模型",
        ApiProblem.BadRequest => "服务商拒绝了这次请求，可能是这个模型不支持这种用法，去设置里换一个模型再试",
        ApiProblem.RateLimited => "请求过于频繁，稍等几秒再试",
        ApiProblem.ContextTooLong => "内容太长超出了模型上下文，试试选中更少的内容",
        ApiProblem.ServiceUnavailable => "服务商暂时不可用，稍后再试",
        _ => null
    };

    public static bool NeedsEngineSettings(this ApiProblem problem) => problem
        is ApiProblem.InsufficientBalance
        or ApiProblem.BuiltinQuotaExceeded
        or ApiProblem.BuiltinCreditsExceeded
        or ApiProblem.InvalidKey
        or ApiProblem.ModelNotFound
        or ApiProblem.BadRequest;
}

public enum ServiceErrorKind
{
    MissingApiKey,
    UnsupportedEngine,
    ApiError,
    EmptyResponse,
    Timeout,
    Network,
    InvalidConfig
}

public sealed class KoKServiceException : Exception
{
    private const string UnknownStreamErrorHint = "模型服务返回错误，请稍后重试";

    public ServiceErrorKind Kind { get; }
    public bool NeedsSettings { get; }
    public int? StatusCode { get; }
    public string? Detail { get; }
    public bool IsRetryable { get; }

    public KoKServiceException(
        string message,
        ServiceErrorKind kind = ServiceErrorKind.ApiError,
        bool needsSettings = false,
        int? statusCode = null,
        string? detail = null,
        bool isRetryable = false,
        Exception? inner = null)
        : base(message, inner)
    {
        Kind = kind;
        NeedsSettings = needsSettings;
        StatusCode = statusCode;
        Detail = detail;
        IsRetryable = isRetryable;
    }

    public static KoKServiceException MissingApiKey(string engineName) =>
        new($"请在设置中填入 {engineName} 的 API Key", ServiceErrorKind.MissingApiKey, needsSettings: true);

    public static KoKServiceException UnsupportedEngine(string engineName) =>
        new($"{engineName} 不支持对话，请改用 OpenAI 兼容或 Gemini 引擎",
            ServiceErrorKind.UnsupportedEngine, needsSettings: true);

    public static KoKServiceException EmptyResponse(string engineName) =>
        new($"{engineName} 没有返回内容", ServiceErrorKind.EmptyResponse, isRetryable: true);

    public static KoKServiceException Timeout() =>
        new("模型服务 45 秒没有响应，已中止这次请求。可以点「重试」，或换个引擎。",
            ServiceErrorKind.Timeout, isRetryable: true);

    public static KoKServiceException Network(Exception error) =>
        new($"无法连接到模型服务：{error.Message}", ServiceErrorKind.Network, isRetryable: true, inner: error);

    public static KoKServiceException ApiError(
        string engineName,
        int status,
        string body,
        bool includeRawDetail = true)
    {
        var detail = ApiErrorDetail(status, body);
        var problem = ApiProblemExtensions.Classify(detail);
        var hint = problem.Hint();
        var message = hint is not null
            ? includeRawDetail
                ? $"{hint}\n原始信息：{Shorten(detail, 140)}"
                : hint
            : includeRawDetail
                ? Shorten(detail, 200)
                : UnknownStreamErrorHint;
        return new KoKServiceException(
            $"{engineName} 接口错误: {message}",
            ServiceErrorKind.ApiError,
            needsSettings: problem.NeedsEngineSettings(),
            statusCode: status,
            detail: detail,
            isRetryable: !problem.NeedsEngineSettings());
    }

    public static string ApiErrorDetail(int statusCode, string body)
    {
        var trimmed = Shorten(body.Trim(), 300);
        return trimmed.Length == 0 ? $"HTTP {statusCode}" : $"HTTP {statusCode}: {trimmed}";
    }

    private static string Shorten(string value, int max) =>
        value.Length <= max ? value : value[..max];
}
