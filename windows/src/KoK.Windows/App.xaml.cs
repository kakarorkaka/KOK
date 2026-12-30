using System.Windows;
using KoK.Windows.Platform;
using KoK.Windows.Screenshots;
using KoK.Windows.Services;
using Drawing = System.Drawing;
using Imaging = System.Drawing.Imaging;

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
    private async void RunSmokeTest()
    {
        var tempDirectory = Path.Combine(
            Path.GetTempPath(),
            "kok-windows-smoke-" + Guid.NewGuid().ToString("N"));
        try
        {
            var host = new AppHost(tempDirectory);
            _host = host;

            var originalText = ClipboardService.TryGetText();
            var snapshot = ClipboardSnapshot.TryCapture();
            var marker = "KoK Windows clipboard smoke " + Guid.NewGuid().ToString("N");
            if (!ClipboardService.TrySetText(marker)
                || ClipboardService.TryGetText() != marker)
            {
                throw new InvalidOperationException("Clipboard round-trip failed");
            }
            var changedSequence = NativeMethods.GetClipboardSequenceNumber();
            if (snapshot is null || !snapshot.RestoreIfUnchanged(changedSequence))
            {
                throw new InvalidOperationException("Clipboard snapshot restore failed");
            }
            if (ClipboardService.TryGetText() != originalText)
            {
                throw new InvalidOperationException("Clipboard did not restore its original text");
            }

            var windows = new Window[]
            {
                new Views.TranslationWindow(),
                new Views.ActionPaletteWindow(host, "示例", null),
                new Views.ActionManagerWindow(host.Actions, _ => null, () => { }, () => { }),
                new Views.AskWindow(),
                new Views.SettingsWindow(),
                new Views.HistoryWindow(),
                new Views.ProviderEditorWindow(),
                new Views.VoiceHudWindow()
            };
            foreach (var window in windows)
            {
                window.Show();
                window.UpdateLayout();
                if (window is Views.SettingsWindow settings)
                {
                    // The selected tab is the only page WPF realizes. Exercise every page,
                    // including the popup template, at the smallest supported size.
                    settings.Width = settings.MinWidth;
                    settings.Height = settings.MinHeight;
                    for (var index = 0; index < settings.Sections.Items.Count; index++)
                    {
                        settings.Sections.SelectedIndex = index;
                        settings.UpdateLayout();
                        var tab = (System.Windows.Controls.TabItem)settings.Sections.Items[index];
                        if (tab.Content is not FrameworkElement { IsVisible: true, ActualWidth: > 0 })
                            throw new InvalidOperationException($"Settings page {index} did not render");
                    }
                    settings.Sections.SelectedIndex = 0;
                    settings.UpdateLayout();
                    var selector = settings.TranslationEngineBox;
                    selector.IsDropDownOpen = true;
                    selector.UpdateLayout();
                    if (selector.Template.FindName("PART_Popup", selector) is not System.Windows.Controls.Primitives.Popup { IsOpen: true })
                        throw new InvalidOperationException("Engine selector did not open");
                    selector.IsDropDownOpen = false;
                }
                window.Close();
            }

            // Exercise the frozen-screen overlay and real GDI screen capture.
            var screenBounds = ScreenCapture.VirtualBounds;
            var screenShot = ScreenCapture.Capture(screenBounds);
            var overlay = new ScreenshotOverlayForm(screenShot, screenBounds);
            overlay.Show();
            overlay.Update();
            overlay.ExerciseAnnotationUi();
            overlay.Close();

            using (var preview = new Drawing.Bitmap(160, 80, Imaging.PixelFormat.Format32bppPArgb))
            {
                using (var graphics = Drawing.Graphics.FromImage(preview))
                {
                    graphics.Clear(Drawing.Color.White);
                    graphics.DrawString("KoK", new Drawing.Font("Segoe UI", 20), Drawing.Brushes.Black, 8, 8);
                }
                var previewWindow = new Views.ImagePreviewWindow(preview, "smoke", "160 × 80");
                previewWindow.Show();
                previewWindow.UpdateLayout();
                previewWindow.Close();
            }

            using (var hud = new LongScreenshotHudForm(new Drawing.Rectangle(0, 0, 160, 90)))
            {
                hud.Show();
                hud.Update();
                hud.Close();
            }

            using (var ocrImage = new Drawing.Bitmap(320, 120, Imaging.PixelFormat.Format32bppPArgb))
            {
                var ocrWindow = new Views.ScreenshotOcrWindow(ocrImage, autoRun: false);
                ocrWindow.Show();
                ocrWindow.UpdateLayout();
                ocrWindow.Close();
            }
            ExerciseLongScreenshotMatcher();
            await ExerciseOcrAsync();

            AppLog.Info($"smoke: speech recognizers = {VoiceRecognitionService.InstalledLanguages().Count}");
            AppLog.Info($"smoke: OCR languages = {string.Join(", ", WindowsOcrService.AvailableLanguages())}");
            AppLog.Info("smoke: OK");
            Shutdown(0);
        }
        catch (Exception error)
        {
            AppLog.Error("smoke: FAILED", error);
            Shutdown(1);
        }
    }

    private static void ExerciseLongScreenshotMatcher()
    {
        const int width = 420;
        const int height = 420;
        const int shift = 37;
        using var previous = new Drawing.Bitmap(width, height, Imaging.PixelFormat.Format32bppPArgb);
        using (var graphics = Drawing.Graphics.FromImage(previous))
        {
            graphics.Clear(Drawing.Color.White);
            using var titleFont = new Drawing.Font("Segoe UI", 16, Drawing.FontStyle.Bold);
            using var bodyFont = new Drawing.Font("Segoe UI", 11);
            for (var index = 0; index < 8; index++)
            {
                var y = 8 + index * 44;
                using var band = new Drawing.SolidBrush(
                    Drawing.Color.FromArgb(255, 20 + index * 20, 70 + index * 12, 150 - index * 10));
                graphics.FillRectangle(band, 12, y, 70, 28);
                graphics.DrawString($"KoK long screenshot line {index} — scroll test",
                    index == 0 ? titleFont : bodyFont, Drawing.Brushes.Black, 96, y + 3);
            }
        }
        using var current = new Drawing.Bitmap(width, height, Imaging.PixelFormat.Format32bppPArgb);
        using (var graphics = Drawing.Graphics.FromImage(current))
        {
            graphics.Clear(Drawing.Color.White);
            graphics.DrawImage(previous,
                new Drawing.Rectangle(0, 0, width, height - shift),
                new Drawing.Rectangle(0, shift, width, height - shift),
                Drawing.GraphicsUnit.Pixel);
            using var font = new Drawing.Font("Segoe UI", 12);
            graphics.DrawString("fresh bottom content for the next scroll", font,
                Drawing.Brushes.DarkGreen, 20, height - shift + 8);
        }

        var found = LongScreenshotMatcher.FindVerticalShift(previous, current);
        if (found != shift)
        {
            throw new InvalidOperationException(
                $"Long screenshot matcher expected {shift}, got {found}");
        }
        if (LongScreenshotMatcher.FindVerticalShift(previous, previous) != 0)
        {
            throw new InvalidOperationException("Long screenshot matcher should ignore static frames");
        }
    }

    private static async Task ExerciseOcrAsync()
    {
        if (WindowsOcrService.AvailableLanguages().Count == 0)
        {
            AppLog.Info("smoke: no OCR language installed; OCR check skipped");
            return;
        }
        using var image = new Drawing.Bitmap(620, 150, Imaging.PixelFormat.Format32bppPArgb);
        using (var graphics = Drawing.Graphics.FromImage(image))
        {
            graphics.Clear(Drawing.Color.White);
            using var font = new Drawing.Font("Segoe UI", 30, Drawing.FontStyle.Regular);
            graphics.DrawString("KoK screenshot OCR 2026", font, Drawing.Brushes.Black, 18, 36);
        }
        var text = await WindowsOcrService.RecognizeAsync(image);
        if (!text.Contains("KoK", StringComparison.OrdinalIgnoreCase)
            || !text.Contains("OCR", StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException($"Windows OCR returned unexpected text: {text}");
        }
    }
}
