namespace KoK.Windows.Core;

public sealed record ProviderTemplate(
    string Name,
    EngineType Type,
    string ApiUrl,
    string KeyPlaceholder,
    string[] ModelIds,
    string Note = "");

/// <summary>The Windows subset of the macOS provider presets.</summary>
public static class ProviderPresets
{
    public static readonly IReadOnlyList<ProviderTemplate> All =
    [
        new(
            "DeepSeek",
            EngineType.OpenAICompatible,
            "https://api.deepseek.com/chat/completions",
            "sk-...",
            ["deepseek-chat", "deepseek-reasoner"]),
        new(
            "OpenAI",
            EngineType.OpenAICompatible,
            "https://api.openai.com/v1/chat/completions",
            "sk-...",
            ["gpt-4o", "gpt-4o-mini"]),
        new(
            "Google Gemini",
            EngineType.Gemini,
            "https://generativelanguage.googleapis.com/v1beta/models/{{MODEL}}:generateContent",
            "AIza...",
            ["gemini-2.0-flash", "gemini-2.0-flash-lite"],
            "模型 ID 会自动填进地址里的 {{MODEL}}"),
        new(
            "DeepL",
            EngineType.DeepL,
            "https://api-free.deepl.com/v2/translate",
            "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx:fx",
            [],
            "DeepL 仅用于翻译，不支持对话"),
        new(
            "硅基流动 SiliconFlow",
            EngineType.OpenAICompatible,
            "https://api.siliconflow.cn/v1/chat/completions",
            "sk-...",
            []),
        new(
            "OpenRouter",
            EngineType.OpenAICompatible,
            "https://openrouter.ai/api/v1/chat/completions",
            "sk-or-...",
            []),
        new(
            "自定义",
            EngineType.OpenAICompatible,
            "",
            "填入你的 API Key",
            [])
    ];

    public static Provider CreateProvider(ProviderTemplate template, string? nameOverride = null)
    {
        var provider = new Provider
        {
            Name = nameOverride ?? template.Name,
            Type = template.Type,
            ApiUrl = template.ApiUrl,
            ApiKey = "",
            Note = template.Note
        };
        foreach (var modelId in template.ModelIds)
        {
            provider.Models.Add(new ProviderModel
            {
                Name = modelId,
                ModelName = modelId
            });
        }
        return provider;
    }
}
