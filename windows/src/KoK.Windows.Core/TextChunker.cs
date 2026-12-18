namespace KoK.Windows.Core;

/// <summary>
/// Splits recognized screenshot text into translation-sized groups. A long page
/// is translated chunk by chunk so output token limits cannot cut it off.
/// </summary>
public static class TextChunker
{
    public const int DefaultMaxCharacters = 1200;

    public static IReadOnlyList<string> Chunks(string? text, int maxCharacters = DefaultMaxCharacters)
    {
        var limit = Math.Max(1, maxCharacters);
        var normalized = (text ?? "")
            .Replace("\r\n", "\n", StringComparison.Ordinal)
            .Replace('\r', '\n');
        if (string.IsNullOrWhiteSpace(normalized))
        {
            return [];
        }

        var atoms = new List<string>();
        foreach (var line in normalized.Split('\n'))
        {
            if (line.Length <= limit)
            {
                atoms.Add(line);
            }
            else
            {
                for (var start = 0; start < line.Length; start += limit)
                {
                    atoms.Add(line.Substring(start, Math.Min(limit, line.Length - start)));
                }
            }
        }

        var chunks = new List<string>();
        var current = "";
        foreach (var atom in atoms)
        {
            if (current.Length == 0)
            {
                current = atom;
            }
            else if (current.Length + 1 + atom.Length <= limit)
            {
                current += "\n" + atom;
            }
            else
            {
                chunks.Add(current);
                current = atom;
            }
        }
        if (current.Length > 0)
        {
            chunks.Add(current);
        }
        return chunks.Where(chunk => !string.IsNullOrWhiteSpace(chunk)).ToList();
    }
}
