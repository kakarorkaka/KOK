using System.Windows;
using KoK.Windows.Core;
using KoK.Windows.Platform;
using KoK.Windows.Screenshots;
using KoK.Windows.Services;
using KoK.Windows.Views;

namespace KoK.Windows;

/// <summary>
/// Owns the Windows client state and connects global hotkeys, the tray and windows.
/// The Windows app deliberately keeps its own shell and settings storage while using
/// the same provider, prompt and relay wire contracts as the macOS client.
/// </summary>
public sealed partial class AppHost : IDisposable
{
    public static AppHost? Current { get; private set; }

    public SettingsStore SettingsStore { get; }
    public ResultHistoryStore History { get; }
    public ResultHistoryStore Dictations { get; }
    public KoKApiClient ApiClient { get; }
    public TranslationService TranslationService { get; }
    public GlobalHotkeyManager Hotkeys { get; }
    public TrayIconManager Tray { get; }
    public VoiceInputController VoiceController { get; }
    public ScreenshotController Screenshots { get; }
    internal QuestionCapture Capture { get; }
    private readonly VoiceTriggerMonitor _voiceKey;

    public AppSettings Settings => SettingsStore.Settings;

    public TranslationWindow? TranslationWindow { get; private set; }
    public AskWindow? AskWindow { get; private set; }
    public SettingsWindow? SettingsWindow { get; private set; }
    public HistoryWindow? HistoryWindow { get; private set; }

    public bool IsShuttingDown { get; private set; }

    private int _translateCaptureBusy;
    private int _askCaptureBusy;
    internal bool PreparingQuestion => _askCaptureBusy != 0;
    private bool _disposed;

    public AppHost(string? dataDirectory = null)
    {
        Current = this;
        KoKPaths.EnsureDataDirectory();
        var directory = dataDirectory ?? KoKPaths.DataDirectory;
        Directory.CreateDirectory(directory);
        SettingsStore = new SettingsStore(Path.Combine(directory, "settings.json"));
        Actions = new UserActionStore(Path.Combine(directory, "actions.json"));
        History = new ResultHistoryStore(Path.Combine(directory, "results.json"));
        Dictations = new ResultHistoryStore(Path.Combine(directory, "dictations.json"));
        ApiClient = new KoKApiClient();
        TranslationService = new TranslationService(ApiClient);
        Hotkeys = new GlobalHotkeyManager();
        Hotkeys.TranslatePressed += OnTranslateHotkey;
        Hotkeys.AskPressed += OnAskHotkey;
        Hotkeys.ActionPressed += (id, key) =>
        {
            if (CurrentActionKeys().TryGetValue(key, out var current) && current == id) OpenActionSelection(id);
        };
        Tray = new TrayIconManager(this);
        VoiceController = new VoiceInputController(this);
        Hotkeys.VoiceInputPressed += VoiceController.ToggleInput;
        Hotkeys.VoiceAskPressed += VoiceController.ToggleAsk;
        Hotkeys.EscapeCancelPressed += VoiceController.Cancel;
        Screenshots = new ScreenshotController(this);
        Capture = new QuestionCapture(Settings);
        _voiceKey = new VoiceTriggerMonitor(this);
        Hotkeys.ScreenshotPressed += Screenshots.Start;
    }

    public void Start()
    {
        Tray.Install();
        _voiceKey.Refresh();
        if (!Settings.VoiceTriggerConfirmed) new WelcomeWindow(this).Show();
        if (!Hotkeys.Start(
                Settings.TranslateHotkey,
                Settings.AskHotkey,
                Settings.VoiceInputHotkey,
                Settings.VoiceAskHotkey,
                Settings.ScreenshotHotkey,
                out var error))
        {
            // An old optional shortcut may now be owned by another application.
            // Keep its persisted value visible, but let the primary shortcuts work.
            if (!string.IsNullOrWhiteSpace(Settings.ScreenshotHotkey) &&
                Hotkeys.Start(Settings.TranslateHotkey, Settings.AskHotkey, Settings.VoiceInputHotkey,
                    Settings.VoiceAskHotkey, "", out _))
            {
                RefreshActionKeys();
                Tray.ShowError("未启用原截图快捷键", "其他快捷键可正常使用。可在「快捷键与启动 → 高级」更改或清除。");
                return;
            }
            AppLog.Error("hotkey start: " + error);
            Tray.ShowError("快捷键没有注册成功", error ?? "请在设置里换一组快捷键。");
        }
        else
        {
            AppLog.Info("startup: hotkeys registered");
            RefreshActionKeys();
        }
    }

    private void OnTranslateHotkey()
    {
        _ = TriggerTranslateAsync();
    }

    private void OnAskHotkey()
    {
        _ = TriggerAskAsync();
    }

    /// <summary>Ctrl+2: translate only verified text; otherwise offer manual entry.</summary>
    public async Task TriggerTranslateAsync()
    {
        if (IsShuttingDown || Screenshots.Busy || Interlocked.CompareExchange(ref _translateCaptureBusy, 1, 0) != 0)
        {
            return;
        }

        try
        {
            var verified = await VerifiedSelection.CaptureAsync();
            if (IsShuttingDown) return;
            if (verified is not null)
            {
                GetOrCreateTranslationWindow().ShowForText(verified.Text, false, verified);
                return;
            }
            GetOrCreateTranslationWindow().ShowManual();
        }
        catch (Exception error)
        {
            AppLog.Error("translate: failed to capture selection", error);
            Tray.ShowError("翻译没有开始", error.Message);
        }
        finally
        {
            Interlocked.Exchange(ref _translateCaptureBusy, 0);
        }
    }

    /// <summary>Ctrl+3: optionally carry the current selection as context, then open the ask panel.</summary>
    public async Task TriggerAskAsync()
    {
        if (IsShuttingDown || Screenshots.Busy || VoiceController.Busy || Interlocked.CompareExchange(ref _askCaptureBusy, 1, 0) != 0)
        {
            return;
        }
        try
        {
            var context = await Capture.CaptureAsync(ContextOrigin.Current());
            if (IsShuttingDown) return;
            OpenQuestion(context);
        }
        catch (Exception error)
        {
            AppLog.Error("ask: context capture failed", error);
            OpenQuestion(new QuestionContext(Warning: "未能带入内容，请重新提问或框选补图。", ClearAttachments: true));
        }
        finally
        {
            Interlocked.Exchange(ref _askCaptureBusy, 0);
        }
    }

    internal void OpenQuestion(QuestionContext? context, string? spoken = null, bool command = false)
    {
        if (IsShuttingDown) return;
        var window = GetOrCreateAskWindow();
        window.Stage(Capture.PrepareForReview(context), spoken, command);
        window.ShowAndFocus();
    }

    public void OpenAsk(string? context = null)
    {
        if (IsShuttingDown)
        {
            return;
        }
        var window = GetOrCreateAskWindow();
        if (!string.IsNullOrWhiteSpace(context))
        {
            window.SetContext(context);
        }
        window.ShowAndFocus();
    }

    public void OpenSettings()
    {
        if (IsShuttingDown)
        {
            return;
        }
        if (SettingsWindow != null)
        {
            if (!SettingsWindow.IsVisible) SettingsWindow.Show();
            if (SettingsWindow.WindowState == WindowState.Minimized) SettingsWindow.WindowState = WindowState.Normal;
            SettingsWindow.Activate();
            return;
        }
        var window = new SettingsWindow();
        window.Closed += (_, _) => SettingsWindow = null;
        SettingsWindow = window;
        window.Show();
        window.Activate();
    }

    public void OpenHistory()
    {
        if (IsShuttingDown)
        {
            return;
        }
        if (HistoryWindow is { IsVisible: true })
        {
            HistoryWindow.Activate();
            return;
        }
        var window = new HistoryWindow();
        window.Closed += (_, _) => HistoryWindow = null;
        HistoryWindow = window;
        window.Show();
        window.Activate();
    }

    public void NotifySettingsChanged()
    {
        SettingsStore.Save();
        Capture.SettingsChanged();
        _voiceKey.Refresh();
        TranslationWindow?.ReloadEngines();
        AskWindow?.ReloadEngines();
        HistoryWindow?.RefreshRecords();
    }

    public bool TryUpdateHotkeys(
        string translateText,
        string askText,
        string voiceInputText,
        string voiceAskText,
        string screenshotText,
        string actionMenuText,
        out string? error)
    {
        var primary = new[] { translateText, askText, voiceInputText, voiceAskText, screenshotText };
        if (!BuildActionKeys(Actions.Items, actionMenuText, primary, out var keys, out error)) return false;
        var oldKeys = CurrentActionKeys();
        var started = Hotkeys.Started;
        if (started && !Hotkeys.SetActions(keys, out error)) return false;
        if (!Hotkeys.Update(
                translateText,
                askText,
                voiceInputText,
                voiceAskText,
                screenshotText,
                out error))
        {
            Hotkeys.SetActions(oldKeys, out _);
            return false;
        }
        if (!started && !Hotkeys.SetActions(keys, out error)) { Hotkeys.Dispose(); return false; }
        HotkeyGesture.TryParse(translateText, out var translate);
        HotkeyGesture.TryParse(askText, out var ask);
        HotkeyGesture.TryParse(voiceInputText, out var voiceInput);
        HotkeyGesture.TryParse(voiceAskText, out var voiceAsk);
        HotkeyGesture.TryParseOptional(screenshotText, out var screenshot);
        Settings.TranslateHotkey = translate!.ToString();
        Settings.AskHotkey = ask!.ToString();
        Settings.VoiceInputHotkey = voiceInput!.ToString();
        Settings.VoiceAskHotkey = voiceAsk!.ToString();
        Settings.ScreenshotHotkey = screenshot?.ToString() ?? "";
        Settings.ActionMenuHotkey = actionMenuText.Trim();
        SettingsStore.Save();
        return true;
    }

    public TranslationRecord RecordTranslation(string sourceText, string outputText, string engineName)
    {
        var record = History.Add(new TranslationRecord
        {
            SourceText = sourceText,
            OutputText = outputText,
            EngineName = engineName,
            Timestamp = DateTimeOffset.Now
        });
        AppLog.Info($"translate: completed {outputText.Length} chars ({engineName})");
        HistoryWindow?.RefreshRecords();
        return record;
    }

    private TranslationWindow GetOrCreateTranslationWindow()
    {
        if (TranslationWindow is { IsLoaded: true })
        {
            return TranslationWindow;
        }
        var window = new TranslationWindow();
        window.Closed += (_, _) => TranslationWindow = null;
        TranslationWindow = window;
        return window;
    }

    private AskWindow GetOrCreateAskWindow()
    {
        if (AskWindow is { IsLoaded: true })
        {
            return AskWindow;
        }
        var window = new AskWindow();
        window.Closed += (_, _) => AskWindow = null;
        AskWindow = window;
        return window;
    }

    public void Shutdown()
    {
        if (IsShuttingDown)
        {
            return;
        }
        IsShuttingDown = true;
        Dispose();
        System.Windows.Application.Current?.Shutdown();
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
            TranslationWindow?.Close();
            AskWindow?.Close();
            SettingsWindow?.Close();
            HistoryWindow?.Close();
            _actionManager?.Close();
            _palette?.Close();
        }
        catch
        {
            // Windowing can already be shutting down.
        }
        _voiceKey.Dispose();
        Screenshots.Dispose();
        VoiceController.Dispose();
        Hotkeys.Dispose();
        Tray.Dispose();
        ApiClient.Dispose();
        if (ReferenceEquals(Current, this))
        {
            Current = null;
        }
    }
}
