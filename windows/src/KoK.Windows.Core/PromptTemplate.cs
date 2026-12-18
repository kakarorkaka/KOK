using System.Text.RegularExpressions;

namespace KoK.Windows.Core;

/// <summary>
/// Translation prompt variables, matching the macOS client:
/// {{TARGET_LANG}}, {TARGET_LANG} and their lowercase forms are all accepted.
/// </summary>
public static partial class PromptTemplate
{
    public static string Fill(string template, string targetLanguage, string sourceLanguage)
    {
        var result = template;
        foreach (var (variable, value) in new[]
                 {
                     ("TARGET_LANG", targetLanguage),
                     ("SOURCE_LANG", sourceLanguage)
                 })
        {
            var upper = variable;
            var lower = variable.ToLowerInvariant();
            foreach (var alias in new[] { $"{{{{{upper}}}}}", $"{{{{{lower}}}}}", $"{{{upper}}}", $"{{{lower}}}" })
            {
                result = result.Replace(alias, value, StringComparison.Ordinal);
            }
        }
        return result;
    }

    public static IReadOnlyList<string> UnresolvedPlaceholders(string template)
    {
        var known = new HashSet<string>(StringComparer.Ordinal)
        {
            "{{TARGET_LANG}}", "{{target_lang}}", "{TARGET_LANG}", "{target_lang}",
            "{{SOURCE_LANG}}", "{{source_lang}}", "{SOURCE_LANG}", "{source_lang}"
        };
        var unknown = new List<string>();
        foreach (Match match in PlaceholderRegex().Matches(template))
        {
            if (!known.Contains(match.Value) && !unknown.Contains(match.Value))
            {
                unknown.Add(match.Value);
            }
        }
        return unknown;
    }

    [GeneratedRegex(@"\{\{?[A-Za-z_][A-Za-z0-9_]*\}?\}", RegexOptions.CultureInvariant)]
    private static partial Regex PlaceholderRegex();
}
