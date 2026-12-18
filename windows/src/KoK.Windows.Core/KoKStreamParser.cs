using System.Text.Json;

namespace KoK.Windows.Core;

/// <summary>Pure parsing helpers for the OpenAI-compatible and Gemini stream formats.</summary>
public static class KoKStreamParser
{
    public static string? ExtractText(string json, EngineType type) => type switch
    {
        EngineType.OpenAICompatible => ExtractOpenAIDelta(json),
        EngineType.Gemini => ExtractGeminiText(json),
        _ => null
    };

    public static string? ExtractOpenAIDelta(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (!root.TryGetProperty("choices", out var choices)
                || choices.ValueKind != JsonValueKind.Array
                || choices.GetArrayLength() == 0)
            {
                return null;
            }
            var first = choices[0];
            if (first.TryGetProperty("delta", out var delta)
                && delta.ValueKind == JsonValueKind.Object
                && delta.TryGetProperty("content", out var content)
                && content.ValueKind == JsonValueKind.String)
            {
                return content.GetString();
            }
            return null;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static string? ExtractGeminiText(string json)
    {
        try
        {
            using var document = JsonDocument.Parse(json);
            var root = document.RootElement;
            if (!root.TryGetProperty("candidates", out var candidates)
                || candidates.ValueKind != JsonValueKind.Array
                || candidates.GetArrayLength() == 0)
            {
                return null;
            }
            if (!candidates[0].TryGetProperty("content", out var content)
                || !content.TryGetProperty("parts", out var parts)
                || parts.ValueKind != JsonValueKind.Array)
            {
                return null;
            }

            var text = string.Concat(parts.EnumerateArray()
                .Where(part => part.TryGetProperty("text", out var value)
                               && value.ValueKind == JsonValueKind.String)
                .Select(part => part.GetProperty("text").GetString() ?? ""));
            return text.Length == 0 ? null : text;
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>Extract the final answer from a non-streaming response.</summary>
    public static string? ExtractCompleteText(string body, EngineType type)
    {
        try
        {
            using var document = JsonDocument.Parse(body);
            var root = document.RootElement;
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
                return ExtractGeminiText(body);
            }
            return null;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
