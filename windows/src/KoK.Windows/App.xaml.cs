using System.Windows;

namespace KoK.Windows;

public partial class App : Application
{
    private Mutex? _mutex;
    private AppHost? _host;

    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        if (e.Args.Contains("--smoke-test", StringComparer.OrdinalIgnoreCase))
        {
            RunSmokeTest();
            return;
        }

        var createdNew = false;
        _mutex = new Mutex(true, @"Local\KoK.Windows.SingleInstance", out createdNew);
        if (!createdNew)
        {
            MessageBox.Show("KoK 已经在运行，请从系统托盘的 KoK 图标打开。", "KoK",
                MessageBoxButton.OK, MessageBoxImage.Information);
            Shutdown(0);
            return;
        }

        try
        {
            _host = new AppHost();
            _host.Start();
        }
        catch (Exception error)
        {
            AppLog.Error("startup: fatal", error);
            MessageBox.Show($"KoK 启动失败：{error.Message}", "KoK",
                MessageBoxButton.OK, MessageBoxImage.Error);
            Shutdown(1);
        }
    }

    protected override void OnExit(ExitEventArgs e)
    {
        _host?.Dispose();
        _host = null;
        if (_mutex is not null)
        {
            try
            {
                _mutex.ReleaseMutex();
            }
            catch
            {
                // already released
            }
            _mutex.Dispose();
            _mutex = null;
        }
        base.OnExit(e);
    }

    /// <summary>
    /// CI smoke test: create the real host and every top-level window using an
    /// isolated data directory, then exit. This exercises XAML loading without
    /// touching the user's settings, tray or global hotkeys.
    /// </summary>
    private void RunSmokeTest()
    {
        var tempDirectory = Path.Combine(
            Path.GetTempPath(),
            "kok-windows-smoke-" + Guid.NewGuid().ToString("N"));
        try
        {
            var host = new AppHost(tempDirectory);
            _host = host;
            var windows = new Window[]
            {
                new Views.TranslationWindow(),
                new Views.AskWindow(),
                new Views.SettingsWindow(),
                new Views.HistoryWindow(),
                new Views.ProviderEditorWindow()
            };
            foreach (var window in windows)
            {
                window.Show();
                window.UpdateLayout();
                window.Close();
            }
            AppLog.Info("smoke: OK");
            Shutdown(0);
        }
        catch (Exception error)
        {
            AppLog.Error("smoke: FAILED", error);
            Shutdown(1);
        }
    }
}
