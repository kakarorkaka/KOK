using System.Windows.Controls;
using System.Windows.Input;
using KoK.Windows.Core;

namespace KoK.Windows.Views;

internal static class ShortcutRecorder
{
    private static TextBox? _focused;
    internal static bool IsRecording => _focused?.IsKeyboardFocused == true;

    internal static void Attach(params TextBox[] boxes)
    {
        foreach (var box in boxes)
        {
            box.GotKeyboardFocus += (_, _) => { _focused = box; box.SelectAll(); };
            box.LostKeyboardFocus += (_, _) => { if (_focused == box) _focused = null; };
            box.PreviewKeyDown += (_, e) =>
            {
                var key = e.Key == Key.System ? e.SystemKey : e.Key;
                var mods = Keyboard.Modifiers;
                if (key is Key.Back or Key.Delete && mods == ModifierKeys.None) { box.Clear(); e.Handled = true; return; }
                if (mods is ModifierKeys.None or ModifierKeys.Shift) return;
                if (mods == ModifierKeys.Control && key is Key.C or Key.V or Key.X or Key.A or Key.Z) return;
                if (mods == ModifierKeys.Alt && key == Key.F4) return;
                e.Handled = TryRecord((int)mods, KeyInterop.VirtualKeyFromKey(key));
            };
        }
    }

    // WM_HOTKEY consumes registered gestures before WPF gets a KeyDown.
    internal static bool TryRecord(int modifiers, int vk)
    {
        if (_focused is not { IsKeyboardFocused: true } box || System.Windows.Window.GetWindow(box)?.IsActive != true) return false;
        var key = vk is >= 0x70 and <= 0x7B ? $"F{vk - 0x6F}" : ((char)vk).ToString();
        var gesture = new HotkeyGesture((HotkeyModifiers)(modifiers & 15), key);
        if (!gesture.IsValid || gesture.VirtualKey != vk) return false;
        box.Text = gesture.ToString();
        box.SelectAll();
        return true;
    }
}
