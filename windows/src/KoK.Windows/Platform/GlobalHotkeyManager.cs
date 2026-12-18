using System.Runtime.InteropServices;
using System.Windows.Interop;
using KoK.Windows.Core;

namespace KoK.Windows.Platform;

/// <summary>Message-only hotkey window hosting both global shortcuts.</summary>
public sealed class GlobalHotkeyManager : IDisposable
{
    private const int TranslateId = 0x4B01;
    private const int AskId = 0x4B02;

    private HwndSource? _source;
    private HotkeyGesture? _translate;
    private HotkeyGesture? _ask;

    public event Action? TranslatePressed;
    public event Action? AskPressed;

    public bool Start(string translateHotkey, string askHotkey, out string? error)
    {
        if (!HotkeyGesture.TryParse(translateHotkey, out var translate) || translate is null)
        {
            error = $"翻译快捷键无效：{translateHotkey}";
            return false;
        }
        if (!HotkeyGesture.TryParse(askHotkey, out var ask) || ask is null)
        {
            error = $"提问快捷键无效：{askHotkey}";
            return false;
        }

        var parameters = new HwndSourceParameters("KoK.Hotkeys")
        {
            WindowStyle = 0,
            ExtendedWindowStyle = 0,
            Width = 0,
            Height = 0,
            PositionX = 0,
            PositionY = 0
        };
        try
        {
            _source = new HwndSource(parameters);
            _source.AddHook(WndProc);
        }
        catch (Exception exception)
        {
            _source?.Dispose();
            _source = null;
            error = $"无法创建全局快捷键窗口：{exception.Message}";
            return false;
        }
        if (!SetGestures(translate, ask, out error))
        {
            Dispose();
            return false;
        }
        return true;
    }

    public bool Update(string translateHotkey, string askHotkey, out string? error)
    {
        error = null;
        if (_source is null)
        {
            return Start(translateHotkey, askHotkey, out error);
        }
        if (!HotkeyGesture.TryParse(translateHotkey, out var translate) || translate is null)
        {
            error = $"翻译快捷键无效：{translateHotkey}";
            return false;
        }
        if (!HotkeyGesture.TryParse(askHotkey, out var ask) || ask is null)
        {
            error = $"提问快捷键无效：{askHotkey}";
            return false;
        }
        return SetGestures(translate, ask, out error);
    }

    private bool SetGestures(HotkeyGesture translate, HotkeyGesture ask, out string? error)
    {
        error = null;
        if (translate == ask)
        {
            error = "翻译和提问不能使用同一个快捷键";
            return false;
        }

        UnregisterAll();
        var ok = Register(TranslateId, translate);
        if (!ok)
        {
            error = $"注册快捷键失败：{translate}（可能已被其他应用占用）";
            RestoreOld();
            return false;
        }
        ok = Register(AskId, ask);
        if (!ok)
        {
            error = $"注册快捷键失败：{ask}（可能已被其他应用占用）";
            UnregisterAll();
            RestoreOld();
            return false;
        }
        _translate = translate;
        _ask = ask;
        return true;
    }

    private void RestoreOld()
    {
        if (_translate is not null)
        {
            Register(TranslateId, _translate);
        }
        if (_ask is not null)
        {
            Register(AskId, _ask);
        }
    }

    private bool Register(int id, HotkeyGesture gesture)
    {
        return _source is not null
            && NativeMethods.RegisterHotKey(
                _source.Handle,
                id,
                gesture.Win32Modifiers | NativeMethods.ModNoRepeat,
                gesture.VirtualKey);
    }

    private void UnregisterAll()
    {
        if (_source is null)
        {
            return;
        }
        NativeMethods.UnregisterHotKey(_source.Handle, TranslateId);
        NativeMethods.UnregisterHotKey(_source.Handle, AskId);
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == NativeMethods.WmHotkey)
        {
            handled = true;
            switch (wParam.ToInt32())
            {
                case TranslateId:
                    TranslatePressed?.Invoke();
                    break;
                case AskId:
                    AskPressed?.Invoke();
                    break;
            }
        }
        return IntPtr.Zero;
    }

    public void Dispose()
    {
        UnregisterAll();
        _source?.RemoveHook(WndProc);
        _source?.Dispose();
        _source = null;
    }
}
