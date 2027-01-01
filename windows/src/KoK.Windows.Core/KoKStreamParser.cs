using System.Text.Json;

namespace KoK.Windows.Core;

/// <summary>Pure parsing helpers for the OpenAI-compatible and Gemini stream formats.</summary>
public static class KoKStreamParser
{
    private const string FallbackStreamError = "模型服务返回了流式错误";

    internal readonly record struct StreamFrame(string? Text, string? Error, string? Finish = null);

    public static string? ExtractText(string json, EngineType type) => ReadFrame(json, type).Text;

    /// <summary>
    /// True when an SSE data payload carries a top-level, non-null "error" field.
    /// Providers can keep HTTP 200 and report a failure in-band; the built-in relay does
    /// this after partial output. A null error ({"error":null}) and error-looking fields
    /// nested inside a choice are not stream errors, and non-JSON frames stay ignored so
    /// compatible-but-sloppy providers keep working.
    /// </summary>
    public static bool IsStreamErrorPayload(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            return HasTopLevelError(document.RootElement);
        }
        catch (JsonException)
        {
            return false;
        }
    }

    /// <summary>
    /// Reads one SSE data payload with a single JSON parse. The error check and text
    /// extraction share the same document, so normal frames pay no extra parse, and an
    /// in-band error is reduced to a short description instead of raw JSON for the UI.
    /// </summary>
    internal static StreamFrame ReadFrame(string json, EngineType type)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (HasTopLevelError(root))
            {
                return new StreamFrame(null, DescribeStreamError(root.GetProperty("error")));
            }

            var text = type switch
            {
                EngineType.OpenAICompatible => ExtractOpenAIDelta(root),
                EngineType.Gemini => ExtractGeminiText(root),
                _ => null
            };
            var gemini = type == EngineType.Gemini;
            string? finish = null;
            if (root.ValueKind == JsonValueKind.Object && root.TryGetProperty(gemini ? "candidates" : "choices", out var rows)
                && rows.ValueKind == JsonValueKind.Array && rows.GetArrayLength() > 0 && rows[0].ValueKind == JsonValueKind.Object
                && rows[0].TryGetProperty(gemini ? "finishReason" : "finish_reason", out var reason) && reason.ValueKind == JsonValueKind.String)
                finish = reason.GetString();
            return new StreamFrame(text, null, finish);
        }
        catch (JsonException)
        {
            return new StreamFrame(null, null, "invalid-json");
        }
    }

    private static bool HasTopLevelError(JsonElement root) =>
        root.ValueKind == JsonValueKind.Object
        && root.TryGetProperty("error", out var error)
        && error.ValueKind != JsonValueKind.Null;

    private static string DescribeStreamError(JsonElement error)
    {
        if (error.ValueKind == JsonValueKind.String)
        {
            var message = error.GetString()?.Trim();
            return string.IsNullOrEmpty(message) ? FallbackStreamError : message;
        }
        if (error.ValueKind != JsonValueKind.Object)
        {
            return FallbackStreamError;
        }

        var code = ReadErrorField(error, "code") ?? ReadErrorField(error, "type");
        var detail = ReadErrorField(error, "message");
        if (string.IsNullOrEmpty(code))
        {
            return string.IsNullOrEmpty(detail) ? FallbackStreamError : detail;
        }
        return string.IsNullOrEmpty(detail) ? code : $"{code}: {detail}";
    }

    private static string? ReadErrorField(JsonElement error, string name)
    {
        if (!error.TryGetProperty(name, out var value))
        {
            return null;
        }
        var text = value.ValueKind switch
        {
            JsonValueKind.String => value.GetString(),
            JsonValueKind.Number => value.GetRawText(),
            _ => null
        };
        return string.IsNullOrWhiteSpace(text) ? null : text.Trim();
    }

    public static string? ExtractOpenAIDelta(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            return ExtractOpenAIDelta(document.RootElement);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    private static string? ExtractOpenAIDelta(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object
            || !root.TryGetProperty("choices", out var choices)
            || choices.ValueKind != JsonValueKind.Array
            || choices.GetArrayLength() == 0)
        {
            return null;
        }
        var first = choices[0];
        if (first.ValueKind == JsonValueKind.Object
            && first.TryGetProperty("delta", out var delta)
            && delta.ValueKind == JsonValueKind.Object
            && delta.TryGetProperty("content", out var content)
            && content.ValueKind == JsonValueKind.String)
        {
            return content.GetString();
        }
        return null;
    }

    public static string? ExtractGeminiText(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            return ExtractGeminiText(document.RootElement);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    private static string? ExtractGeminiText(JsonElement root, bool omitThoughts = false)
    {
        if (root.ValueKind != JsonValueKind.Object
            || !root.TryGetProperty("candidates", out var candidates)
            || candidates.ValueKind != JsonValueKind.Array
            || candidates.GetArrayLength() == 0)
        {
            return null;
        }
        var first = candidates[0];
        if (first.ValueKind != JsonValueKind.Object
            || !first.TryGetProperty("content", out var content)
            || content.ValueKind != JsonValueKind.Object
            || !content.TryGetProperty("parts", out var parts)
            || parts.ValueKind != JsonValueKind.Array)
        {
            return null;
        }

        var text = string.Concat(parts.EnumerateArray()
            .Where(part => part.ValueKind == JsonValueKind.Object
                           && !(omitThoughts && part.TryGetProperty("thought", out var thought) && thought.ValueKind == JsonValueKind.True)
                           && part.TryGetProperty("text", out var value)
                           && value.ValueKind == JsonValueKind.String)
            .Select(part => part.GetProperty("text").GetString() ?? ""));
        return text.Length == 0 ? null : text;
    }

    /// <summary>Extract the final answer from a non-streaming response.</summary>
    public static string? ExtractCompleteText(string body, EngineType type, bool rejectTruncation = false)
    {
        try
        {
            using var document = JsonDocument.Parse(body);
            var root = document.RootElement;
            if (rejectTruncation)
            {
                var gemini = type == EngineType.Gemini;
                if (root.ValueKind != JsonValueKind.Object || HasTopLevelError(root) ||
                    !root.TryGetProperty(gemini ? "candidates" : "choices", out var rows) ||
                    rows.ValueKind != JsonValueKind.Array || rows.GetArrayLength() == 0 ||
                    rows[0].ValueKind != JsonValueKind.Object) return null;
                if (rows[0].TryGetProperty(gemini ? "finishReason" : "finish_reason", out var reason) &&
                    (reason.ValueKind != JsonValueKind.String ||
                     !string.Equals(reason.GetString(), "stop", StringComparison.OrdinalIgnoreCase))) return null;
            }
            if (type == EngineType.OpenAICompatible)
            {
                if (!root.TryGetProperty("choices", out var choices)
                    || choices.ValueKind != JsonValueKind.Array
                    || choices.GetArrayLength() == 0)
                {
                    return null;
                }
                if (!choices[0].TryGetProperty("message", out var message)
                    || !message.TryGetProperty("content", out var content))
                {
                    return null;
                }
                return content.ValueKind == JsonValueKind.String
                    ? content.GetString()
                    : null;
            }

            if (type == EngineType.Gemini)
            {
                return ExtractGeminiText(root, omitThoughts: rejectTruncation);
            }
            return null;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
