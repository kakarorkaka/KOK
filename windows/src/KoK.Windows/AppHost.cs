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
public sealed class AppHost : IDisposable
{
    public static AppHost? Current { get; private set; }

    public SettingsStore SettingsStore { get; }
    public ResultHistoryStore History { get; }
    public KoKApiClient ApiClient { get; }
    public TranslationService TranslationService { get; }
    public GlobalHotkeyManager Hotkeys { get; }
    public TrayIconManager Tray { get; }
    public VoiceInputController VoiceController { get; }
    public ScreenshotController Screenshots { get; }

    public AppSettings Settings => SettingsStore.Settings;

    public TranslationWindow? TranslationWindow { get; private set; }
    public AskWindow? AskWindow { get; private set; }
    public SettingsWindow? SettingsWindow { get; private set; }
    public HistoryWindow? HistoryWindow { get; private set; }

    public bool IsShuttingDown { get; private set; }

    private int _translateCaptureBusy;
    private int _askCaptureBusy;
    private bool _disposed;

    public AppHost(string? dataDirectory = null)
    {
        Current = this;
        KoKPaths.EnsureDataDirectory();
        var directory = dataDirectory ?? KoKPaths.DataDirectory;
        Directory.CreateDirectory(directory);
        SettingsStore = new SettingsStore(Path.Combine(directory, "settings.json"));
        History = new ResultHistoryStore(Path.Combine(directory, "results.json"));
        ApiClient = new KoKApiClient();
        TranslationService = new TranslationService(ApiClient);
        Hotkeys = new GlobalHotkeyManager();
        Hotkeys.TranslatePressed += OnTranslateHotkey;
        Hotkeys.AskPressed += OnAskHotkey;
        Tray = new TrayIconManager(this);
        VoiceController = new VoiceInputController(this);
        Hotkeys.VoiceInputPressed += VoiceController.ToggleInput;
        Hotkeys.VoiceAskPressed += VoiceController.ToggleAsk;
        Hotkeys.EscapeCancelPressed += VoiceController.Cancel;
        Screenshots = new ScreenshotController(this);
        Hotkeys.ScreenshotPressed += Screenshots.Start;
    }

    public void Start()
    {
        Tray.Install();
        if (!Hotkeys.Start(
                Settings.TranslateHotkey,
                Settings.AskHotkey,
                Settings.VoiceInputHotkey,
                Settings.VoiceAskHotkey,
                Settings.ScreenshotHotkey,
                out var error))
        {
            AppLog.Error("hotkey start: " + error);
            Tray.ShowError("快捷键没有注册成功", error ?? "请在设置里换一组快捷键。");
        }
        else
        {
            AppLog.Info("startup: hotkeys registered");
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

    /// <summary>Ctrl+2: copy the current selection, then show the streaming translation panel.</summary>
    public async Task TriggerTranslateAsync()
    {
        if (IsShuttingDown || Interlocked.CompareExchange(ref _translateCaptureBusy, 1, 0) != 0)
        {
            return;
        }

        try
        {
            var capture = await ClipboardService.CaptureSelectionAsync();
            if (capture.FromOwnApp)
            {
                Tray.ShowInfo("KoK", "请先切到要翻译的窗口并选中文字。");
                return;
            }
            if (string.IsNullOrWhiteSpace(capture.Text))
            {
                Tray.ShowInfo("KoK", ClipboardService.IsLikelyTerminal(capture.SourceWindow)
                    ? "终端里的 Ctrl+C 会发送中断信号，KoK 不会模拟复制。请换一个可复制的窗口。"
                    : "未检测到选中的文字，请先选中文字再按快捷键。");
                return;
            }

            AppLog.Info($"translate: captured {capture.Text.Length} chars");
            var window = GetOrCreateTranslationWindow();
            window.ShowForText(capture.Text, capture.Truncated, capture.SourceWindow);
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
        if (IsShuttingDown || Interlocked.CompareExchange(ref _askCaptureBusy, 1, 0) != 0)
        {
            return;
        }
        try
        {
            var capture = await ClipboardService.CaptureSelectionAsync(TimeSpan.FromMilliseconds(700));
            var context = capture.FromOwnApp || string.IsNullOrWhiteSpace(capture.Text)
                ? null
                : capture.Text;
            if (context is not null)
            {
                AppLog.Info($"ask: captured context {context.Length} chars");
            }
            OpenAsk(context);
        }
        catch (Exception error)
        {
            AppLog.Error("ask: context capture failed", error);
            OpenAsk();
        }
        finally
        {
            Interlocked.Exchange(ref _askCaptureBusy, 0);
        }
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
        if (SettingsWindow is { IsVisible: true })
        {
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
        out string? error)
    {
        if (!Hotkeys.Update(
                translateText,
                askText,
                voiceInputText,
                voiceAskText,
                screenshotText,
                out error))
        {
            return false;
        }
        HotkeyGesture.TryParse(translateText, out var translate);
        HotkeyGesture.TryParse(askText, out var ask);
        HotkeyGesture.TryParse(voiceInputText, out var voiceInput);
        HotkeyGesture.TryParse(voiceAskText, out var voiceAsk);
        HotkeyGesture.TryParse(screenshotText, out var screenshot);
        Settings.TranslateHotkey = translate!.ToString();
        Settings.AskHotkey = ask!.ToString();
        Settings.VoiceInputHotkey = voiceInput!.ToString();
        Settings.VoiceAskHotkey = voiceAsk!.ToString();
        Settings.ScreenshotHotkey = screenshot!.ToString();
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
        }
        catch
        {
            // Windowing can already be shutting down.
        }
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
