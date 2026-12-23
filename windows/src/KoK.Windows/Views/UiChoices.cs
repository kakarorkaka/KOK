using KoK.Windows.Core;

namespace KoK.Windows.Views;

public sealed class EngineChoice
{
    public Guid Id { get; init; }
    public string Display { get; init; } = "";
    public EngineConfig Config { get; init; } = new();

    public override string ToString() => Display;
}

public sealed class DirectionChoice
{
    public TranslateDirection Value { get; init; }
    public string Display { get; init; } = "";

    public override string ToString() => Display;
}

public sealed class EngineTypeChoice
{
    public EngineType Value { get; init; }
    public string Display { get; init; } = "";

    public override string ToString() => Display;
}

public sealed class VoiceRecognitionEngineChoice
{
    public VoiceRecognitionEngine Value { get; init; }
    public string Display { get; init; } = "";

    public override string ToString() => Display;
}

public static class UiChoices
{
    public static IReadOnlyList<DirectionChoice> Directions { get; } = Enum
        .GetValues<TranslateDirection>()
        .Select(direction => new DirectionChoice
        {
            Value = direction,
            Display = direction.Title()
        })
        .ToList();

    public static IReadOnlyList<EngineTypeChoice> EngineTypes { get; } = Enum
        .GetValues<EngineType>()
        .Select(type => new EngineTypeChoice
        {
            Value = type,
            Display = type.FriendlyName()
        })
        .ToList();

    public static IReadOnlyList<VoiceRecognitionEngineChoice> VoiceRecognitionEngines { get; } =
    [
        new() { Value = VoiceRecognitionEngine.System, Display = "系统（本机）" },
        new() { Value = VoiceRecognitionEngine.BuiltinHyASR, Display = "混元 ASR 3.0（KoK 内置）" },
        new() { Value = VoiceRecognitionEngine.TencentHyASR, Display = "混元 ASR 3.0（腾讯云）" }
    ];

    public static IReadOnlyList<EngineChoice> BuildEngines(SettingsStore store, bool chatOnly)
    {
        var result = new List<EngineChoice>();
        foreach (var (providerName, engines) in store.EngineGroups(chatOnly))
        {
            foreach (var engine in engines)
            {
                result.Add(new EngineChoice
                {
                    Id = engine.Id,
                    Display = $"{providerName} · {engine.Name}",
                    Config = engine
                });
            }
        }
        return result;
    }
}
