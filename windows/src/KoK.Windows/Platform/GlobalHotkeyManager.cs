using System.Windows.Interop;
using KoK.Windows.Core;

namespace KoK.Windows.Platform;

/// <summary>Message-only window for standard shortcuts and user actions.</summary>
public sealed class GlobalHotkeyManager : IDisposable
{
    private const int TranslateId = 0x4B01;
    private const int AskId = 0x4B02;
    private const int VoiceInputId = 0x4B03;
    private const int VoiceAskId = 0x4B04;
    private const int EscapeId = 0x4B05;
    private const int ScreenshotId = 0x4B06;
    private const int EnterId = 0x4B07;
    private const uint VirtualKeyEscape = 0x1B;
    private const uint VirtualKeyReturn = 0x0D;

    private HwndSource? _source;
    private HotkeyGesture? _translate;
    private HotkeyGesture? _ask;
    private HotkeyGesture? _voiceInput;
    private HotkeyGesture? _voiceAsk;
    private HotkeyGesture? _screenshot;
    private bool _escapeRegistered;
    private bool _enterRegistered;
    private readonly Dictionary<int, (HotkeyGesture Key, Guid Action)> _actions = new();
    private int _nextActionId = 0x5000;
    public bool Started => _source != null;
    public event Action<Guid, HotkeyGesture>? ActionPressed;

    public bool SetActions(IReadOnlyDictionary<HotkeyGesture, Guid> bindings, out string? error)
    {
        error = null;
        if (_source is null) { error = "请先检查全局快捷键。"; return false; }
        var added = new List<int>();
        foreach (var (gesture, action) in bindings)
        {
            if (_actions.Values.Any(old => old.Key == gesture)) continue;
            while (_actions.ContainsKey(_nextActionId)) AdvanceId();
            var id = _nextActionId;
            AdvanceId();
            if (!Register(id, gesture))
            {
                foreach (var undo in added) { NativeMethods.UnregisterHotKey(_source.Handle, undo); _actions.Remove(undo); }
                error = $"{gesture} 已被占用，请换一个组合。";
                return false;
            }
            _actions[id] = (gesture, action);
            added.Add(id);
        }
        foreach (var (id, old) in _actions.ToArray())
        {
            if (bindings.TryGetValue(old.Key, out var action)) _actions[id] = (old.Key, action);
            else { NativeMethods.UnregisterHotKey(_source.Handle, id); _actions.Remove(id); }
        }
        return true;
    }

    private void AdvanceId() => _nextActionId = _nextActionId == 0xBFFF ? 0x5000 : _nextActionId + 1;

    public event Action? TranslatePressed;
    public event Action? AskPressed;
    public event Action? VoiceInputPressed;
    public event Action? VoiceAskPressed;
    public event Action? ScreenshotPressed;
    public event Action? EscapeCancelPressed;
    public event Action? CaptureFinishPressed;

    public bool Start(
        string translateHotkey,
        string askHotkey,
        string voiceInputHotkey,
        string voiceAskHotkey,
        string screenshotHotkey,
        out string? error)
    {
        if (!TryParseHotkeys(translateHotkey, askHotkey, voiceInputHotkey, voiceAskHotkey,
                screenshotHotkey, out var translate, out var ask, out var voiceInput,
                out var voiceAsk, out var screenshot, out error))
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
        if (!SetGestures(translate, ask, voiceInput, voiceAsk, screenshot, out error))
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
        string screenshotHotkey,
        out string? error)
    {
        error = null;
        if (_source is null)
        {
            return Start(translateHotkey, askHotkey, voiceInputHotkey, voiceAskHotkey,
                screenshotHotkey, out error);
        }
        if (!TryParseHotkeys(translateHotkey, askHotkey, voiceInputHotkey, voiceAskHotkey,
                screenshotHotkey, out var translate, out var ask, out var voiceInput,
                out var voiceAsk, out var screenshot, out error))
        {
            return false;
        }
        return SetGestures(translate, ask, voiceInput, voiceAsk, screenshot, out error);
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

    /// <summary>While a long screenshot is active, Enter finishes and Esc cancels.</summary>
    public bool TryEnableLongCaptureKeys()
    {
        if (!TryEnableEscapeCancel())
        {
            return false;
        }
        if (_enterRegistered)
        {
            return true;
        }
        _enterRegistered = NativeMethods.RegisterHotKey(
            _source!.Handle, EnterId, NativeMethods.ModNoRepeat, VirtualKeyReturn);
        if (!_enterRegistered)
        {
            DisableEscapeCancel();
        }
        return _enterRegistered;
    }

    public void DisableLongCaptureKeys()
    {
        if (_source is not null && _enterRegistered)
        {
            NativeMethods.UnregisterHotKey(_source.Handle, EnterId);
        }
        _enterRegistered = false;
        DisableEscapeCancel();
    }

    private static bool TryParseHotkeys(
        string translateHotkey,
        string askHotkey,
        string voiceInputHotkey,
        string voiceAskHotkey,
        string screenshotHotkey,
        out HotkeyGesture translate,
        out HotkeyGesture ask,
        out HotkeyGesture voiceInput,
        out HotkeyGesture voiceAsk,
        out HotkeyGesture? screenshot,
        out string? error)
    {
        translate = null!;
        ask = null!;
        voiceInput = null!;
        voiceAsk = null!;
        screenshot = null;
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
        if (!HotkeyGesture.TryParseOptional(screenshotHotkey, out var parsedScreenshot))
        {
            error = $"截图快捷键无效：{screenshotHotkey}";
            return false;
        }

        translate = parsedTranslate;
        ask = parsedAsk;
        voiceInput = parsedVoiceInput;
        voiceAsk = parsedVoiceAsk;
        screenshot = parsedScreenshot;
        return true;
    }

    private bool SetGestures(
        HotkeyGesture translate,
        HotkeyGesture ask,
        HotkeyGesture voiceInput,
        HotkeyGesture voiceAsk,
        HotkeyGesture? screenshot,
        out string? error)
    {
        error = null;
        var pairs = new List<(int Id, HotkeyGesture Gesture, string Label)>
        {
            (TranslateId, translate, "翻译"),
            (AskId, ask, "提问"),
            (VoiceInputId, voiceInput, "语音输入"),
            (VoiceAskId, voiceAsk, "语音提问")
        };
        if (screenshot != null) pairs.Add((ScreenshotId, screenshot, "高级截图"));
        if (pairs.Select(pair => pair.Gesture).Distinct().Count() != pairs.Count)
        {
            error = "全局快捷键不能重复（翻译 / 提问 / 语音输入 / 语音提问 / 截图）";
            return false;
        }

        UnregisterMain();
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
        _screenshot = screenshot;
        return true;
    }

    private void RestoreOld()
    {
        if (_translate is not null) Register(TranslateId, _translate);
        if (_ask is not null) Register(AskId, _ask);
        if (_voiceInput is not null) Register(VoiceInputId, _voiceInput);
        if (_voiceAsk is not null) Register(VoiceAskId, _voiceAsk);
        if (_screenshot is not null) Register(ScreenshotId, _screenshot);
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
        NativeMethods.UnregisterHotKey(_source.Handle, ScreenshotId);
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == NativeMethods.WmHotkey)
        {
            handled = true;
            var packed = unchecked((int)lParam.ToInt64());
            if (Views.ShortcutRecorder.TryRecord(packed & 0xffff, (packed >> 16) & 0xffff)) return IntPtr.Zero;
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
                case ScreenshotId when _screenshot != null && _screenshot.VirtualKey == (uint)((packed >> 16) & 0xffff):
                    ScreenshotPressed?.Invoke();
                    break;
                case EscapeId:
                    EscapeCancelPressed?.Invoke();
                    break;
                case EnterId:
                    CaptureFinishPressed?.Invoke();
                    break;
                default:
                    if (_actions.TryGetValue(wParam.ToInt32(), out var binding)) ActionPressed?.Invoke(binding.Action, binding.Key);
                    break;
            }
        }
        return IntPtr.Zero;
    }

    public void Dispose()
    {
        if (_source is not null)
            foreach (var id in _actions.Keys) NativeMethods.UnregisterHotKey(_source.Handle, id);
        _actions.Clear();
        UnregisterMain();
        DisableLongCaptureKeys();
        _source?.RemoveHook(WndProc);
        _source?.Dispose();
        _source = null;
    }
}
