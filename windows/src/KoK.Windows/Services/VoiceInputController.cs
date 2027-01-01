using System.Diagnostics;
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
        Command,
        Draft
    }

    private readonly AppHost _host;
    private IVoiceRecognitionSession? _service;
    private VoiceHudWindow? _hud;
    private DispatcherTimer? _maxDurationTimer;
    private VoiceMode _mode;
    private Task<DictationTarget?>? _target;
    private Task<QuestionContext>? _context;
    private CancellationTokenSource? _captureLifetime;
    private ContextOrigin? _origin;
    private readonly CancellationTokenSource _shutdown = new();
    public bool Dictating => _mode == VoiceMode.Input;

    internal bool BeginCommand(ContextOrigin origin)
    {
        if (_disposed || Busy || _host.Screenshots.Busy || _host.PreparingQuestion) return false;
        Start(VoiceMode.Command, origin);
        return _mode == VoiceMode.Command;
    }

    internal void EndCommand()
    {
        if (_mode == VoiceMode.Command) _ = FinishAsync();
    }

    internal void CancelCommand()
    {
        if (_mode == VoiceMode.Command) Cancel();
    }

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

    private void Start(VoiceMode mode, ContextOrigin? origin = null)
    {
        if (_host.Screenshots.Busy) return;
        IVoiceRecognitionSession service = _host.Settings.VoiceRecognitionEngine switch
        {
            VoiceRecognitionEngine.System => new VoiceRecognitionService(),
            _ => new TencentHyASRRecognitionService(_host.Settings)
        };
        try
        {
            _origin = origin;
            _target = mode == VoiceMode.Input
                ? DictationTarget.ReadAsync(NativeMethods.GetForegroundWindow()) : null;
            var session = ++_session;
            _service = service;
            _mode = mode;
            service.TranscriptChanged += text => OnTranscriptChanged(session, text);
            service.ErrorOccurred += message => OnRecognitionError(session, message);
            service.Start(_host.Settings.VoiceLanguage);

            var hud = new VoiceHudWindow();
            hud.CancelRequested += Cancel;
            _hud = hud;
            var escapeAvailable = _host.Hotkeys.TryEnableEscapeCancel();
            var title = mode switch
            {
                VoiceMode.Command => "正在听指令",
                VoiceMode.Input => "正在听写",
                VoiceMode.Draft => "正在起草",
                _ => "正在听问题"
            };
            hud.SetStatus(title, ListeningHint(mode, escapeAvailable), canCancel: true);
            hud.SetTranscript(service.Transcript);
            hud.ShowWithoutActivation();
            if (mode == VoiceMode.Command && origin != null)
            {
                // The microphone must already be live before the clipboard or
                // image encoder can occupy the dispatcher. Use the press origin,
                // never whichever image happens to be present after the hold.
                _captureLifetime = CancellationTokenSource.CreateLinkedTokenSource(_shutdown.Token);
                _context = _host.Capture.CaptureAsync(origin.Value, _captureLifetime.Token,
                    clipboardOnly: _host.AskWindow?.IsActive == true);
                _ = ShowContextAsync(_context, _session, escapeAvailable);
            }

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
            ReleaseCapture();
            AppLog.Error("voice: start failed", error);
            _host.Tray.ShowError("语音没有开始", error.Message);
        }
    }

    private async Task ShowContextAsync(Task<QuestionContext> task, int session, bool escape)
    {
        var value = await task;
        if (_session != session || _mode != VoiceMode.Command) return;
        var source = value.Text != null ? $"选中 {value.Text.Length} 字" :
            value.ImageJpeg != null ? value.Label + " · 发送前核对" :
            value.Warning != null ? "未带入内容 · 发送前核对" :
            _host.AskWindow?.IsActive == true ? "当前对话" : "未带入选区";
        _hud?.SetStatus("正在听指令", $"{source} · " + ListeningHint(_mode, escape), true);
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
        if (mode == VoiceMode.Command) return $"{cloud}松开结束 · {(escapeAvailable ? "Esc 取消" : "点取消停止")}";
        if (mode == VoiceMode.Input && _host.Settings.VoiceTriggerConfirmed && _host.Settings.VoiceTrigger != VoiceTrigger.Disabled)
            shortcut = VoiceInteraction.KeyName(_host.Settings.VoiceTrigger) + " 或 " + shortcut;
        if (mode == VoiceMode.Draft) return $"{cloud}点「结束听写」填入草稿 · 不自动执行 · 最长 60 秒";
        return $"{cloud}再次按 {shortcut} {action} · {(escapeAvailable ? "Esc 取消" : "点「取消」停止")} · 最长 60 秒";
    }

    private void OnTranscriptChanged(int session, string text)
    {
        var dispatcher = Application.Current?.Dispatcher;
        dispatcher?.BeginInvoke(new Action(() =>
        {
            if (session == _session && _mode != VoiceMode.None)
            {
                _hud?.SetTranscript(text);
            }
        }));
    }

    private void OnRecognitionError(int session, string message)
    {
        var dispatcher = Application.Current?.Dispatcher;
        dispatcher?.BeginInvoke(new Action(() =>
        {
            if (session != _session || _mode == VoiceMode.None)
            {
                return;
            }
            AppLog.Error("voice: recognition interrupted");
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
        var targetTask = _target;
        var contextTask = _context;
        var origin = _origin;
        _target = null;
        _context = null;
        _origin = null;
        _mode = VoiceMode.None;
        _service = null;
        _session++;
        try
        {
            _hud?.SetStatus(
                "正在完成…",
                mode == VoiceMode.Input ? "正在识别并插入文字…" : "正在整理转写…",
                canCancel: false);

            var finish = Stopwatch.StartNew();
            var text = service is null
                ? ""
                : (await service.StopAsync()).Trim();
            var asrMs = finish.ElapsedMilliseconds;
            var finalized = service?.Finalized == true;
            var connectionProblem = (service as TencentHyASRRecognitionService)?.LastError;
            service?.Dispose();
            service = null;
            if (_disposed) return;
            if (!finalized && mode != VoiceMode.Draft)
            {
                if (text.Length != 0)
                {
                    var incomplete = contextTask == null ? new QuestionContext() : await contextTask;
                    _host.OpenQuestion(incomplete with { Warning = "识别中断，请核对草稿后再使用。" }, text, mode == VoiceMode.Command);
                }
                else _host.Tray.ShowError("语音未完成", connectionProblem ?? "识别未完成，请检查网络或麦克风后重试。");
                return;
            }
            if (mode == VoiceMode.Input && text.Length > 0 && _host.Settings.VoicePolish &&
                _host.SettingsStore.ChatEngine is { } engine)
            {
                var polishStarted = finish.ElapsedMilliseconds;
                var level = _host.Settings.VoicePolishStrength;
                var polish = VoiceInteraction.PolishAsync(text, level, _host.Settings.VoiceTerms,
                    _host.ApiClient, engine, _shutdown.Token);
                if (!polish.IsCompleted)
                    _hud?.SetStatus("正在整理听写", "保留原意与数字，超时使用原文。", false);
                var result = await polish;
                text = result.Text;
                AppLog.Info($"voice: finalAsrMs={asrMs}, polishMs={finish.ElapsedMilliseconds - polishStarted}, polish={result.Status}");
            }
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
                var target = targetTask == null ? null : await targetTask;
                var inserted = target != null && !_disposed && await ClipboardService.PasteTextAsync(text, target, _host.Capture.RememberRestoredClipboard, _shutdown.Token);
                if (_disposed) return;
                if (inserted)
                {
                    _host.Tray.ShowInfo("已插入", "语音文字已插入当前光标处。");
                }
                else
                {
                    _host.OpenQuestion(new QuestionContext(Warning: "无法确认原输入位置，已保留听写。可复制到目标应用。"), text);
                }
            }
            else
            {
                var context = contextTask == null ? null : await contextTask;
                if (origin is { Active: false })
                    context = new QuestionContext(Warning: "窗口已切换，请核对后发送。", ClearAttachments: true);
                if (!_disposed) _host.OpenQuestion(context, text, mode == VoiceMode.Command);
            }
        }
        catch (OperationCanceledException) when (_disposed) { }
        catch (Exception error)
        {
            AppLog.Error("voice: finishing failed", error);
            CloseHud();
            service?.Dispose();
            _host.Tray.ShowError("语音处理失败", error.Message);
        }
        finally
        {
            ReleaseCapture();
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
            ReleaseCapture();
            DeliverDraft(null);
            CloseHud();
            _finishing = false;
        }
    }

    private void ReleaseCapture()
    {
        _captureLifetime?.Cancel();
        _captureLifetime?.Dispose();
        _captureLifetime = null;
        _target = null;
        _context = null;
        _origin = null;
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
        _shutdown.Cancel();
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
