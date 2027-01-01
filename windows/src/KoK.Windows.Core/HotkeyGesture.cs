using System.Globalization;

namespace KoK.Windows.Core;

[Flags]
public enum HotkeyModifiers
{
    None = 0,
    Alt = 1,
    Control = 2,
    Shift = 4,
    Windows = 8
}

/// <summary>
/// A small, strict parser for the hotkey strings stored in settings
/// (for example <c>Ctrl+2</c> or <c>Ctrl+Alt+F3</c>).
/// </summary>
public sealed record HotkeyGesture(HotkeyModifiers Modifiers, string Key)
{
    public uint Win32Modifiers
    {
        get
        {
            uint value = 0;
            if (Modifiers.HasFlag(HotkeyModifiers.Alt)) value |= 0x0001;
            if (Modifiers.HasFlag(HotkeyModifiers.Control)) value |= 0x0002;
            if (Modifiers.HasFlag(HotkeyModifiers.Shift)) value |= 0x0004;
            if (Modifiers.HasFlag(HotkeyModifiers.Windows)) value |= 0x0008;
            return value;
        }
    }

    public uint VirtualKey
    {
        get
        {
            if (Key.Length == 1)
            {
                var c = char.ToUpperInvariant(Key[0]);
                if (c is >= 'A' and <= 'Z' or >= '0' and <= '9')
                {
                    return c;
                }
            }
            if (Key.Length >= 2 && (Key[0] == 'F' || Key[0] == 'f')
                && int.TryParse(Key[1..], NumberStyles.None, CultureInfo.InvariantCulture, out var number)
                && number is >= 1 and <= 12)
            {
                return (uint)(0x70 + number - 1);
            }
            return 0;
        }
    }

    public bool IsValid => Key.Length > 0 && VirtualKey != 0 && Modifiers != HotkeyModifiers.None;

    public static bool TryParse(string? text, out HotkeyGesture? gesture)
    {
        gesture = null;
        if (string.IsNullOrWhiteSpace(text))
        {
            return false;
        }

        var tokens = text.Split('+', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (tokens.Length < 2)
        {
            return false;
        }

        var modifiers = HotkeyModifiers.None;
        string? key = null;
        foreach (var token in tokens)
        {
            switch (token.ToLowerInvariant())
            {
                case "ctrl":
                case "control":
                    modifiers |= HotkeyModifiers.Control;
                    continue;
                case "alt":
                    modifiers |= HotkeyModifiers.Alt;
                    continue;
                case "shift":
                    modifiers |= HotkeyModifiers.Shift;
                    continue;
                case "win":
                case "windows":
                    modifiers |= HotkeyModifiers.Windows;
                    continue;
            }

            if (key is not null || !IsSupportedKey(token))
            {
                return false;
            }
            key = token;
        }

        if (key is null)
        {
            return false;
        }

        gesture = new HotkeyGesture(modifiers, NormalizeKey(key));
        return gesture.IsValid;
    }

    public static bool TryParseOptional(string? text, out HotkeyGesture? gesture)
    {
        gesture = null;
        return string.IsNullOrWhiteSpace(text) || TryParse(text, out gesture);
    }

    public static HotkeyGesture Parse(string text)
    {
        if (!TryParse(text, out var gesture) || gesture is null)
        {
            throw new FormatException($"无效的快捷键：{text}");
        }
        return gesture;
    }

    public override string ToString()
    {
        var parts = new List<string>(5);
        if (Modifiers.HasFlag(HotkeyModifiers.Control)) parts.Add("Ctrl");
        if (Modifiers.HasFlag(HotkeyModifiers.Alt)) parts.Add("Alt");
        if (Modifiers.HasFlag(HotkeyModifiers.Shift)) parts.Add("Shift");
        if (Modifiers.HasFlag(HotkeyModifiers.Windows)) parts.Add("Win");
        parts.Add(Key);
        return string.Join("+", parts);
    }

    private static bool IsSupportedKey(string token)
    {
        if (token.Length == 1)
        {
            var c = char.ToUpperInvariant(token[0]);
            return c is >= 'A' and <= 'Z' or >= '0' and <= '9';
        }
        if (token.Length >= 2 && (token[0] == 'F' || token[0] == 'f')
            && int.TryParse(token[1..], NumberStyles.None, CultureInfo.InvariantCulture, out var number)
            && number is >= 1 and <= 12)
        {
            return true;
        }
        return false;
    }

    private static string NormalizeKey(string token)
    {
        if (token.Length == 1)
        {
            return char.ToUpperInvariant(token[0]).ToString();
        }
        return "F" + token[1..];
    }
}
