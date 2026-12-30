using System.Windows;
using System.Windows.Threading;
using KoK.Windows.Core;
using KoK.Windows.Platform;
using KoK.Windows.Views;

namespace KoK.Windows.Services;

/// <summary>
/// Toggle-to-talk voice controller for the two Windows voice shortcuts:
/// voice typing inserts into the window that was focused at start; voice ask
/// sends the transcript into the ask panel. Only dictation can opt into local history.
/// </summary>
public sealed class VoiceInputController : IDisposable
{
    private enum VoiceMode
    {
        None,
        Input,
        Ask,
        Draft
    }

    private readonly AppHost _host;
    private IVoiceRecognitionSession? _service;
    private VoiceHudWindow? _hud;
    private DispatcherTimer? _maxDurationTimer;
    private VoiceMode _mode;
    private IntPtr _targetWindow;
    private int _session;
    private bool _finishing;
    private bool _disposed;
    private Action<string?>? _draft;
    public bool Busy => _mode != VoiceMode.None || _finishing;

    public bool BeginDraft(Action<string?> completed)
    {
        if (Busy || _disposed) return false;
        _draft = completed;
        Start(VoiceMode.Draft);
        if (_mode == VoiceMode.Draft) return true;
        _draft = null;
        return false;
    }

    public void FinishDraft()
    {
        if (_mode == VoiceMode.Draft) _ = FinishAsync();
    }

    private void DeliverDraft(string? text)
    {
        var callback = _draft;
        _draft = null;
        callback?.Invoke(text);
    }

    public VoiceInputController(AppHost host)
    {
        _host = host;
    }

    public void ToggleInput() => Toggle(VoiceMode.Input);

    public void ToggleAsk() => Toggle(VoiceMode.Ask);

    private void Toggle(VoiceMode mode)
    {
        if (_disposed || _finishing)
        {
            return;
        }
        if (_mode == VoiceMode.None)
        {
            Start(mode);
        }
        else if (_mode == mode)
        {
            _ = FinishAsync();
        }
    }

    private void Start(VoiceMode mode)
    {
        if (_host.Screenshots.Busy) return;
        IVoiceRecognitionSession service = _host.Settings.VoiceRecognitionEngine switch
        {
            VoiceRecognitionEngine.System => new VoiceRecognitionService(),
            _ => new TencentHyASRRecognitionService(_host.Settings)
        };
        try
        {
            _targetWindow = mode == VoiceMode.Input
                ? NativeMethods.GetForegroundWindow()
                : IntPtr.Zero;
            service.Start(_host.Settings.VoiceLanguage);

            _session++;
            _service = service;
            _mode = mode;
            service.TranscriptChanged += OnTranscriptChanged;
            service.ErrorOccurred += OnRecognitionError;

            var hud = new VoiceHudWindow();
            hud.CancelRequested += Cancel;
            _hud = hud;
            var escapeAvailable = _host.Hotkeys.TryEnableEscapeCancel();
            hud.SetStatus("正在听…", ListeningHint(mode, escapeAvailable), canCancel: true);
            hud.SetTranscript(service.Transcript);
            hud.ShowWithoutActivation();

            _maxDurationTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(60) };
            _maxDurationTimer.Tick += OnMaxDurationReached;
            _maxDurationTimer.Start();
            AppLog.Info($"voice: started {mode}");
        }
        catch (Exception error)
        {
            _host.Hotkeys.DisableEscapeCancel();
            service.Dispose();
            CloseHud();
            _service = null;
            _mode = VoiceMode.None;
            AppLog.Error("voice: start failed", error);
            _host.Tray.ShowError("语音没有开始", error.Message);
        }
    }

    private string ListeningHint(VoiceMode mode, bool escapeAvailable)
    {
        var shortcut = mode == VoiceMode.Input
            ? _host.Settings.VoiceInputHotkey
            : _host.Settings.VoiceAskHotkey;
        var action = mode == VoiceMode.Input ? "结束并插入" : _host.Settings.VoiceAskAutoSend ? "结束并发送" : "结束后核对";
        var cloud = _host.Settings.VoiceRecognitionEngine.SendsAudioToCloud()
            ? "录音会发到腾讯云 · "
            : "";
        if (mode == VoiceMode.Draft) return $"{cloud}点「结束听写」填入草稿 · 不自动执行 · 最长 60 秒";
        return $"{cloud}再次按 {shortcut} {action} · {(escapeAvailable ? "Esc 取消" : "点「取消」停止")} · 最长 60 秒";
    }

    private void OnTranscriptChanged(string text)
    {
        var session = _session;
        var dispatcher = Application.Current?.Dispatcher;
        dispatcher?.BeginInvoke(new Action(() =>
        {
            if (session == _session && _mode != VoiceMode.None)
            {
                _hud?.SetTranscript(text);
            }
        }));
    }

    private void OnRecognitionError(string message)
    {
        var session = _session;
        var dispatcher = Application.Current?.Dispatcher;
        dispatcher?.BeginInvoke(new Action(() =>
        {
            if (session != _session || _mode == VoiceMode.None)
            {
                return;
            }
            AppLog.Error("voice: " + message);
            _host.Tray.ShowError("语音识别出错", message);
            Cancel();
        }));
    }

    private void OnMaxDurationReached(object? sender, EventArgs e)
    {
        _ = FinishAsync();
    }

    private async Task FinishAsync()
    {
        if (_finishing || _mode == VoiceMode.None)
        {
            return;
        }

        _finishing = true;
        _maxDurationTimer?.Stop();
        _host.Hotkeys.DisableEscapeCancel();
        var mode = _mode;
        var service = _service;
        var targetWindow = _targetWindow;
        _mode = VoiceMode.None;
        _service = null;
        _session++;
        try
        {
            _hud?.SetStatus(
                "正在完成…",
                mode == VoiceMode.Input ? "正在识别并插入文字…" : "正在整理转写…",
                canCancel: false);

            var text = service is null
                ? ""
                : (await service.StopAsync()).Trim();
            service?.Dispose();
            service = null;
            CloseHud();

            if (text.Length == 0)
            {
                _host.Tray.ShowInfo("没听清", "没有识别到语音，请再说一次。");
                return;
            }

            if (_disposed) return;
            if (mode == VoiceMode.Draft) DeliverDraft(text);
            else if (mode == VoiceMode.Input)
            {
                if (_host.Settings.KeepDictationHistory)
                {
                    try { _host.Dictations.Add(new TranslationRecord { Kind = "dictation", EngineName = "听写", OutputText = text }); }
                    catch (Exception) { _host.Tray.ShowError("未保存听写记录", "请检查本地存储空间和访问权限。"); }
                }
                var inserted = await ClipboardService.PasteTextAsync(text, targetWindow);
                if (inserted)
                {
                    _host.Tray.ShowInfo("已插入", "语音文字已插入当前光标处。");
                }
                else
                {
                    _host.OpenAsk();
                    _host.AskWindow?.SetDraftText(text);
                    _host.Tray.ShowError(
                        "没有插入成功",
                        "语音文字已放进提问输入框，可以复制或重新发送。");
                }
            }
            else
            {
                _host.OpenAsk();
                if (_host.Settings.VoiceAskAutoSend) _host.AskWindow?.AskWithTranscript(text);
                else _host.AskWindow?.SetDraftText(text);
            }
        }
        catch (Exception error)
        {
            AppLog.Error("voice: finishing failed", error);
            CloseHud();
            service?.Dispose();
            _host.Tray.ShowError("语音处理失败", error.Message);
        }
        finally
        {
            DeliverDraft(null);
            CloseHud();
            _finishing = false;
        }
    }

    public void Cancel()
    {
        if (_finishing || _mode == VoiceMode.None)
        {
            return;
        }
        _finishing = true;
        try
        {
            _maxDurationTimer?.Stop();
            _host.Hotkeys.DisableEscapeCancel();
            var service = _service;
            _service = null;
            _mode = VoiceMode.None;
            _session++;
            service?.Cancel();
            service?.Dispose();
            AppLog.Info("voice: cancelled");
        }
        finally
        {
            DeliverDraft(null);
            CloseHud();
            _finishing = false;
        }
    }

    private void CloseHud()
    {
        if (_maxDurationTimer is not null)
        {
            _maxDurationTimer.Stop();
            _maxDurationTimer.Tick -= OnMaxDurationReached;
            _maxDurationTimer = null;
        }
        if (_hud is not null)
        {
            _hud.CancelRequested -= Cancel;
            try
            {
                _hud.Close();
            }
            catch
            {
                // already closed during app shutdown
            }
            _hud = null;
        }
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }
        _disposed = true;
        try
        {
            Cancel();
        }
        catch
        {
            // ignore cleanup errors
        }
        CloseHud();
        _service?.Dispose();
        _service = null;
    }
}
