namespace KoK.Windows.Core;

/// <summary>Prompt defaults mirrored from the macOS client.</summary>
public static class DefaultPrompts
{
    public const string Translation =
        "You are a professional translator. Translate the user's text to {{TARGET_LANG}}. "
        + "Only output the translated text directly. Do not add any explanations, notes, or punctuation "
        + "that wasn't in the original text.";

    public const string Chat =
        "You are a concise, helpful assistant. Answer directly in the user's language. "
        + "Prefer short paragraphs and bullet points, and use fenced code blocks for code.";

    public static string ResolveTranslation(string prompt) =>
        string.IsNullOrWhiteSpace(prompt) ? Translation : prompt;

    public static string ResolveChat(string prompt) =>
        string.IsNullOrWhiteSpace(prompt) ? Chat : prompt;
}
