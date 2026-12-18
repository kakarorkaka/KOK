using System.Text;

namespace KoK.Windows.Core;

/// <summary>Auto translates Chinese to English and everything else to Chinese.</summary>
public enum TranslateDirection
{
    Auto,
    Zh,
    En,
    Ja,
    Ko
}

public sealed record TranslationTarget(string Code, string LanguageName, string SourceName);

public static class TranslateDirectionExtensions
{
    public static string Title(this TranslateDirection direction) => direction switch
    {
        TranslateDirection.Auto => "自动",
        TranslateDirection.Zh => "中文",
        TranslateDirection.En => "English",
        TranslateDirection.Ja => "日本語",
        TranslateDirection.Ko => "한국어",
        _ => direction.ToString()
    };

    public static string TargetName(this TranslateDirection direction) => direction switch
    {
        TranslateDirection.Zh => "Simplified Chinese",
        TranslateDirection.En => "English",
        TranslateDirection.Ja => "Japanese",
        TranslateDirection.Ko => "Korean",
        _ => ""
    };

    /// <summary>DeepL language code; auto is resolved by <see cref="MakeTarget"/>.</summary>
    public static string DeepLCode(this TranslateDirection direction) => direction switch
    {
        TranslateDirection.Zh => "ZH",
        TranslateDirection.En => "EN-US",
        TranslateDirection.Ja => "JA",
        TranslateDirection.Ko => "KO",
        _ => ""
    };

    public static TranslationTarget MakeTarget(this TranslateDirection direction, string sourceText)
    {
        var hasHan = ContainsHan(sourceText);
        var sourceName = hasHan ? "Simplified Chinese" : "English";

        if (direction == TranslateDirection.Auto)
        {
            return hasHan
                ? new TranslationTarget("EN-US", "English", sourceName)
                : new TranslationTarget("ZH", "Simplified Chinese", sourceName);
        }

        return new TranslationTarget(direction.DeepLCode(), direction.TargetName(), sourceName);
    }

    public static bool ContainsHan(string text)
    {
        foreach (var rune in text.EnumerateRunes())
        {
            var value = rune.Value;
            if (value is >= 0x3400 and <= 0x4DBF
                or >= 0x4E00 and <= 0x9FFF
                or >= 0xF900 and <= 0xFAFF
                or >= 0x20000 and <= 0x2A6DF)
            {
                return true;
            }
        }
        return false;
    }

    public static string DirectionNotice(TranslateDirection direction) => direction switch
    {
        TranslateDirection.Auto => "下次翻译会自动判断方向（中文译成英文，其余译成中文）",
        _ => $"下次翻译将译成 {direction.Title()}"
    };
}

public sealed class TranslationRecord
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Kind { get; set; } = "translate";
    public string SourceText { get; set; } = "";
    public string OutputText { get; set; } = "";
    public string EngineName { get; set; } = "";
    public DateTimeOffset Timestamp { get; set; } = DateTimeOffset.Now;

    public string Summary => string.IsNullOrEmpty(OutputText) ? SourceText : OutputText;
}
