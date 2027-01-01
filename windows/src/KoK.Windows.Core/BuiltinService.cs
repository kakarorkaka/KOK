namespace KoK.Windows.Core;

/// <summary>
/// Fixed IDs and wire contract for the built-in relay. These must stay stable:
/// they are the Windows counterpart of the macOS built-in provider.
/// </summary>
public static class KoKBuiltinService
{
    public static readonly Guid ProviderId = Guid.Parse("EA55ED3A-DE25-4025-80CD-A62E36509D8E");
    public static readonly Guid ModelId = Guid.Parse("D6A12F84-CC08-4710-A99F-DD70905F94ED");

    public const string ProviderName = "KoK 内置";
    public const string ModelDisplayName = "KoK 闪速";
    public const string ModelName = "kok-flash";
    public const string Endpoint = "https://api.openvoice.top/v1/chat/completions";
    public const string RedeemEndpoint = "https://api.openvoice.top/v1/redeem";
    public const string UsageEndpoint = "https://api.openvoice.top/v1/usage";
    public const string AsrSignEndpoint = "https://api.openvoice.top/v1/asr/hy/sign";

    public static Provider MakeProvider(string installId) => new()
    {
        Id = ProviderId,
        Name = ProviderName,
        Type = EngineType.OpenAICompatible,
        ApiUrl = Endpoint,
        ApiKey = installId,
        IsEnabled = true,
        Models =
        [
            new ProviderModel
            {
                Id = ModelId,
                Name = ModelDisplayName,
                ModelName = ModelName,
                IsEnabled = true
            }
        ],
        Note = "免配置"
    };

    public static bool IsBuiltIn(this Provider provider) => provider.Id == ProviderId;
}

public sealed class BuiltinServiceUsage
{
    public sealed class Amount
    {
        public int Limit { get; set; }
        public int Used { get; set; }
        public int? Remaining { get; set; }
    }

    public string Day { get; set; } = "";
    public string Model { get; set; } = "";
    public Amount? Install { get; set; }
    public sealed class MonthlyCredits
    {
        public Amount? Chat { get; set; }
        public Amount? Asr { get; set; }
    }

    public string? Plan { get; set; }
    public string? ProUntil { get; set; }
    public MonthlyCredits? Credits { get; set; }
    public bool IsPro => Plan == "pro";
    public Amount? AsrInstall { get; set; }
    public Amount? TextBalance => IsPro ? Credits?.Chat : Install;
    public Amount? SpeechBalance => IsPro ? Credits?.Asr : AsrInstall;
    public static string Format(Amount? value) => value switch
    {
        null => "暂时无法获取",
        { Limit: 0, Remaining: null } => "不限次数",
        { Remaining: int count } => $"{count:N0} / {value.Limit:N0} 次",
        _ => "暂时无法获取"
    };

    public Amount? Ip { get; set; }
    public Amount? Global { get; set; }
}
