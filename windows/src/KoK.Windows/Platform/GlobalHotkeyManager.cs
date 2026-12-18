using System.Windows.Interop;
using KoK.Windows.Core;

namespace KoK.Windows.Platform;

/// <summary>Message-only hotkey window hosting the four global shortcuts.</summary>
public sealed class GlobalHotkeyManager : IDisposable
{
    private const int TranslateId = 0x4B01;
    private const int AskId = 0x4B02;
    private const int VoiceInputId = 0x4B03;
    private const int VoiceAskId = 0x4B04;
    private const int EscapeId = 0x4B05;
    private const uint VirtualKeyEscape = 0x1B;

    private HwndSource? _source;
    private HotkeyGesture? _translate;
    private HotkeyGesture? _ask;
    private HotkeyGesture? _voiceInput;
    private HotkeyGesture? _voiceAsk;
    private bool _escapeRegistered;

    public event Action? TranslatePressed;
    public event Action? AskPressed;
    public event Action? VoiceInputPressed;
    public event Action? VoiceAskPressed;
    public event Action? EscapeCancelPressed;

    public bool Start(
        string translateHotkey,
        string askHotkey,
        string voiceInputHotkey,
        string voiceAskHotkey,
        out string? error)
    {
        if (!TryParseHotkeys(translateHotkey, askHotkey, voiceInputHotkey, voiceAskHotkey,
                out var translate, out var ask, out var voiceInput, out var voiceAsk, out error))
        {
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
        if (!SetGestures(translate, ask, voiceInput, voiceAsk, out error))
        {
            Dispose();
            return false;
        }
        return true;
    }

    public bool Update(
        string translateHotkey,
        string askHotkey,
        string voiceInputHotkey,
        string voiceAskHotkey,
        out string? error)
    {
        error = null;
        if (_source is null)
        {
            return Start(translateHotkey, askHotkey, voiceInputHotkey, voiceAskHotkey, out error);
        }
        if (!TryParseHotkeys(translateHotkey, askHotkey, voiceInputHotkey, voiceAskHotkey,
                out var translate, out var ask, out var voiceInput, out var voiceAsk, out error))
        {
            return false;
        }
        return SetGestures(translate, ask, voiceInput, voiceAsk, out error);
    }

    /// <summary>
    /// Register Esc only while a voice or long-screenshot session is active, so
    /// cancellation works without stealing focus from the target application.
    /// </summary>
    public bool TryEnableEscapeCancel()
    {
        if (_source is null)
        {
            return false;
        }
        if (_escapeRegistered)
        {
            return true;
        }
        _escapeRegistered = NativeMethods.RegisterHotKey(
            _source.Handle, EscapeId, NativeMethods.ModNoRepeat, VirtualKeyEscape);
        return _escapeRegistered;
    }

    public void DisableEscapeCancel()
    {
        if (_source is not null && _escapeRegistered)
        {
            NativeMethods.UnregisterHotKey(_source.Handle, EscapeId);
        }
        _escapeRegistered = false;
    }

    private static bool TryParseHotkeys(
        string translateHotkey,
        string askHotkey,
        string voiceInputHotkey,
        string voiceAskHotkey,
        out HotkeyGesture translate,
        out HotkeyGesture ask,
        out HotkeyGesture voiceInput,
        out HotkeyGesture voiceAsk,
        out string? error)
    {
        translate = null!;
        ask = null!;
        voiceInput = null!;
        voiceAsk = null!;
        error = null;

        if (!HotkeyGesture.TryParse(translateHotkey, out var parsedTranslate) || parsedTranslate is null)
        {
            error = $"翻译快捷键无效：{translateHotkey}";
            return false;
        }
        if (!HotkeyGesture.TryParse(askHotkey, out var parsedAsk) || parsedAsk is null)
        {
            error = $"提问快捷键无效：{askHotkey}";
            return false;
        }
        if (!HotkeyGesture.TryParse(voiceInputHotkey, out var parsedVoiceInput) || parsedVoiceInput is null)
        {
            error = $"语音输入快捷键无效：{voiceInputHotkey}";
            return false;
        }
        if (!HotkeyGesture.TryParse(voiceAskHotkey, out var parsedVoiceAsk) || parsedVoiceAsk is null)
        {
            error = $"语音提问快捷键无效：{voiceAskHotkey}";
            return false;
        }

        translate = parsedTranslate;
        ask = parsedAsk;
        voiceInput = parsedVoiceInput;
        voiceAsk = parsedVoiceAsk;
        return true;
    }

    private bool SetGestures(
        HotkeyGesture translate,
        HotkeyGesture ask,
        HotkeyGesture voiceInput,
        HotkeyGesture voiceAsk,
        out string? error)
    {
        error = null;
        var all = new[] { translate, ask, voiceInput, voiceAsk };
        if (all.Distinct().Count() != all.Length)
        {
            error = "全局快捷键不能重复（翻译 / 提问 / 语音输入 / 语音提问）";
            return false;
        }

        UnregisterMain();
        var pairs = new (int Id, HotkeyGesture Gesture, string Label)[]
        {
            (TranslateId, translate, "翻译"),
            (AskId, ask, "提问"),
            (VoiceInputId, voiceInput, "语音输入"),
            (VoiceAskId, voiceAsk, "语音提问")
        };
        foreach (var (id, gesture, label) in pairs)
        {
            if (!Register(id, gesture))
            {
                error = $"注册{label}快捷键失败：{gesture}（可能已被其他应用占用）";
                UnregisterMain();
                RestoreOld();
                return false;
            }
        }

        _translate = translate;
        _ask = ask;
        _voiceInput = voiceInput;
        _voiceAsk = voiceAsk;
        return true;
    }

    private void RestoreOld()
    {
        if (_translate is not null) Register(TranslateId, _translate);
        if (_ask is not null) Register(AskId, _ask);
        if (_voiceInput is not null) Register(VoiceInputId, _voiceInput);
        if (_voiceAsk is not null) Register(VoiceAskId, _voiceAsk);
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

    private void UnregisterMain()
    {
        if (_source is null)
        {
            return;
        }
        NativeMethods.UnregisterHotKey(_source.Handle, TranslateId);
        NativeMethods.UnregisterHotKey(_source.Handle, AskId);
        NativeMethods.UnregisterHotKey(_source.Handle, VoiceInputId);
        NativeMethods.UnregisterHotKey(_source.Handle, VoiceAskId);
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
                case VoiceInputId:
                    VoiceInputPressed?.Invoke();
                    break;
                case VoiceAskId:
                    VoiceAskPressed?.Invoke();
                    break;
                case EscapeId:
                    EscapeCancelPressed?.Invoke();
                    break;
            }
        }
        return IntPtr.Zero;
    }

    public void Dispose()
    {
        UnregisterMain();
        DisableEscapeCancel();
        _source?.RemoveHook(WndProc);
        _source?.Dispose();
        _source = null;
    }
}
