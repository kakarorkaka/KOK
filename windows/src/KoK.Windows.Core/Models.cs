namespace KoK.Windows.Core;

public enum EngineType
{
    DeepL,
    OpenAICompatible,
    Gemini
}

public enum VoiceRecognitionEngine
{
    System,
    BuiltinHyASR,
    TencentHyASR
}

public static class VoiceRecognitionEngineExtensions
{
    public static bool SendsAudioToCloud(this VoiceRecognitionEngine engine) =>
        engine != VoiceRecognitionEngine.System;
}

public static class EngineTypeExtensions
{
    public static bool SupportsChat(this EngineType type) => type != EngineType.DeepL;

    public static string FriendlyName(this EngineType type) => type switch
    {
        EngineType.DeepL => "DeepL 翻译协议",
        EngineType.OpenAICompatible => "通用（OpenAI 兼容）",
        EngineType.Gemini => "Google Gemini 协议",
        _ => type.ToString()
    };
}

public sealed class ProviderModel
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public string ModelName { get; set; } = "";
    public bool IsEnabled { get; set; } = true;
}

public sealed class Provider
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "";
    public EngineType Type { get; set; } = EngineType.OpenAICompatible;
    public string ApiUrl { get; set; } = "";
    public string ApiKey { get; set; } = "";
    public bool IsEnabled { get; set; } = true;
    public List<ProviderModel> Models { get; set; } = [];
    public string Note { get; set; } = "";
    public string Website { get; set; } = "";

    public IEnumerable<ProviderModel> EnabledModels => Models.Where(model => model.IsEnabled);
}

/// <summary>A flattened provider + model pair: the shape used by the protocol layer.</summary>
public sealed class EngineConfig
{
    public Guid Id { get; set; }
    public string Name { get; set; } = "";
    public EngineType Type { get; set; }
    public string ApiUrl { get; set; } = "";
    public string ApiKey { get; set; } = "";
    public string ModelName { get; set; } = "";
    public bool IsEnabled { get; set; } = true;
}

public enum ChatRole
{
    System,
    User,
    Assistant
}

public sealed class ChatMessage
{
    public ChatRole Role { get; set; }
    public string Content { get; set; } = "";

    [System.Text.Json.Serialization.JsonIgnore]
    public string? ImageJpeg { get; set; }

    public string RoleName => Role switch
    {
        ChatRole.System => "system",
        ChatRole.User => "user",
        ChatRole.Assistant => "assistant",
        _ => "user"
    };
}

public sealed class AppSettings
{
    public int SchemaVersion { get; set; } = 1;
    public string InstallId { get; set; } = "";
    public List<Provider> Providers { get; set; } = [];
    public Guid? SelectedEngineId { get; set; }
    public Guid? ChatEngineId { get; set; }
    public string GlobalSystemPrompt { get; set; } = "";
    public string ChatSystemPrompt { get; set; } = "";
    public TranslateDirection Direction { get; set; } = TranslateDirection.Auto;
    public string TranslateHotkey { get; set; } = "Ctrl+2";
    public string AskHotkey { get; set; } = "Ctrl+3";
    public string VoiceInputHotkey { get; set; } = "Ctrl+Shift+2";
    public string VoiceAskHotkey { get; set; } = "Ctrl+Shift+3";
    public string VoiceLanguage { get; set; } = "";
    public VoiceRecognitionEngine VoiceRecognitionEngine { get; set; } =
        VoiceRecognitionEngine.BuiltinHyASR;
    public string TencentAsrAppId { get; set; } = "";
    public string TencentAsrSecretId { get; set; } = "";
    public string TencentAsrSecretKey { get; set; } = "";
    // Empty on first install. Older installations persist their actual binding,
    // including Alt+C, and can explicitly remove it from Advanced settings.
    public string ScreenshotHotkey { get; set; } = "";
    public string ActionMenuHotkey { get; set; } = "";
    public bool VoiceAskAutoSend { get; set; } = true;
    public bool VoiceTriggerConfirmed { get; set; }
    public VoiceTrigger VoiceTrigger { get; set; } = VoiceTrigger.RightControl;
    public bool VoicePolish { get; set; }
    public PolishStrength VoicePolishStrength { get; set; } = PolishStrength.Standard;
    public bool UsePointedImages { get; set; } = true;
    public bool UseCopiedImages { get; set; } = true;
    public bool KeepDictationHistory { get; set; }
    public string VoiceTerms { get; set; } = "";
    public bool LaunchAtLogin { get; set; }

    public static AppSettings CreateDefault() => new();
}

public static class EngineConfigFactory
{
    public static EngineConfig Flatten(Provider provider, ProviderModel model) => new()
    {
        Id = model.Id,
        Name = model.Name,
        Type = provider.Type,
        ApiUrl = provider.ApiUrl,
        ApiKey = provider.ApiKey,
        ModelName = model.ModelName,
        IsEnabled = provider.IsEnabled && model.IsEnabled
    };

    public static IReadOnlyList<EngineConfig> FlattenAll(AppSettings settings) =>
        settings.Providers
            .Where(provider => provider.IsEnabled)
            .SelectMany(provider => provider.Models
                .Where(model => model.IsEnabled)
                .Select(model => Flatten(provider, model)))
            .ToList();
}
