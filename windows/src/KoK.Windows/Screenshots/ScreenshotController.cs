using Drawing = System.Drawing;
using Forms = System.Windows.Forms;
using Imaging = System.Drawing.Imaging;

namespace KoK.Windows.Screenshots;

/// <summary>Owns the screenshot capture pipeline and the follow-up actions.</summary>
public sealed class ScreenshotController : IDisposable
{
    private readonly AppHost _host;
    private readonly ScreenshotOcrController _ocr;
    private readonly LongScreenshotController _long;
    private bool _capturing;
    private bool _disposed;

    public ScreenshotController(AppHost host)
    {
        _host = host;
        _ocr = new ScreenshotOcrController(host);
        _long = new LongScreenshotController(host);
    }

    public bool Busy => _capturing || _long.IsActive;

    public void Start()
    {
        if (_disposed || Busy || _host.VoiceController.Busy)
        {
            return;
        }
        _ = StartAsync();
    }

    private async Task StartAsync()
    {
        _capturing = true;
        try
        {
            var bounds = ScreenCapture.VirtualBounds;
            Drawing.Bitmap screenshot;
            try
            {
                screenshot = ScreenCapture.Capture(bounds);
            }
            catch (Exception error)
            {
                AppLog.Error("screenshot: capture failed", error);
                _host.Tray.ShowError("截图没有开始", error.Message);
                return;
            }

            var overlay = new ScreenshotOverlayForm(screenshot, bounds);
            overlay.ShowDialog();
            var outcome = overlay.Outcome;
            if (outcome is null)
            {
                return;
            }
            switch (outcome.Action)
            {
                case ScreenshotAction.Copy:
                    CopyToClipboard(outcome);
                    break;
                case ScreenshotAction.Save:
                    SaveToFile(outcome);
                    break;
                case ScreenshotAction.OcrTranslate:
                    if (outcome.BaseImage is not null)
                    {
                        _ocr.Show(outcome.BaseImage);
                        outcome.BaseImage = null;
                    }
                    break;
                case ScreenshotAction.LongScreenshot:
                    _ = _long.RunAsync(outcome.ScreenArea);
                    break;
            }
            outcome.Image?.Dispose();
            outcome.BaseImage?.Dispose();
            await Task.CompletedTask;
        }
        catch (Exception error)
        {
            AppLog.Error("screenshot: failed", error);
            _host.Tray.ShowError("截图失败", error.Message);
        }
        finally
        {
            _capturing = false;
        }
    }

    private void CopyToClipboard(ScreenshotOutcome outcome)
    {
        if (outcome.Image is null)
        {
            return;
        }
        try
        {
            Forms.Clipboard.SetImage(outcome.Image);
            _host.Tray.ShowInfo(
                "已复制截图",
                $"{outcome.Image.Width} × {outcome.Image.Height} 的截图已复制到剪贴板。");
        }
        catch (Exception error)
        {
            AppLog.Error("screenshot: clipboard copy failed", error);
            _host.Tray.ShowError("截图已生成，但复制失败", error.Message);
        }
    }

    private void SaveToFile(ScreenshotOutcome outcome)
    {
        if (outcome.Image is null)
        {
            return;
        }
        using var dialog = new Forms.SaveFileDialog
        {
            Title = "保存截图",
            Filter = "PNG 图片|*.png",
            AddExtension = true,
            OverwritePrompt = true,
            FileName = $"KoK-{DateTime.Now:yyyyMMdd-HHmmss}.png"
        };
        if (dialog.ShowDialog() != Forms.DialogResult.OK)
        {
            return;
        }
        try
        {
            outcome.Image.Save(dialog.FileName, Imaging.ImageFormat.Png);
            _host.Tray.ShowInfo("截图已保存", dialog.FileName);
        }
        catch (Exception error)
        {
            AppLog.Error("screenshot: save failed", error);
            _host.Tray.ShowError("保存截图失败", error.Message);
        }
    }

    public void Dispose()
    {
        _disposed = true;
        _ocr.Dispose();
        _long.Dispose();
    }
}
