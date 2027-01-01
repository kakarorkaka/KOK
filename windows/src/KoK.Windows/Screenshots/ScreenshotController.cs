using KoK.Windows.Platform;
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

    internal bool OpenedResult { get; private set; }
    public bool Busy => _capturing || _long.IsActive;

    public void Start() => Capture(attachOnly: false);

    // A draft picker returns an attachment directly to its caller. Opening the
    // general question flow here would replace the current selection and thread.
    internal QuestionContext? PickImage() => Capture(attachOnly: true);

    [System.Runtime.InteropServices.DllImport("dwmapi.dll")]
    private static extern int DwmFlush();

    private QuestionContext? Capture(bool attachOnly)
    {
        if (_disposed || Busy || _host.VoiceController.Busy) return null;
        _capturing = true;
        OpenedResult = false;
        ScreenshotOutcome? outcome = null;
        try
        {
            // Wait for the desktop compositor to remove any just-hidden KoK panel.
            _ = DwmFlush();
            var bounds = ScreenCapture.VirtualBounds;
            using var screenshot = ScreenCapture.Capture(bounds);
            using var overlay = new ScreenshotOverlayForm(screenshot, bounds, attachOnly);
            overlay.ShowDialog();
            outcome = overlay.Outcome;
            if (outcome == null || _disposed || _host.IsShuttingDown) return null;
            if (attachOnly)
            {
                return outcome is { Action: ScreenshotAction.Ask, Image: { } image }
                    ? QuestionContext.FromImage(BitmapConversion.ToBitmapSource(image), "框选区域")
                    : null;
            }
            switch (outcome.Action)
            {
                case ScreenshotAction.Ask when outcome.Image != null:
                    _host.OpenQuestion(QuestionContext.FromImage(
                        BitmapConversion.ToBitmapSource(outcome.Image), "截图"));
                    OpenedResult = true;
                    break;
                case ScreenshotAction.Copy:
                    CopyToClipboard(outcome);
                    break;
                case ScreenshotAction.Save:
                    SaveToFile(outcome);
                    break;
                case ScreenshotAction.OcrTranslate when outcome.BaseImage != null:
                    _ocr.Show(outcome.BaseImage);
                    OpenedResult = true;
                    outcome.BaseImage = null;
                    break;
                case ScreenshotAction.LongScreenshot:
                    _ = _long.RunAsync(outcome.ScreenArea);
                    break;
            }
        }
        catch (Exception error)
        {
            AppLog.Error("screenshot: failed", error);
            if (attachOnly) return new(Warning: "框选未完成，已保留草稿。请重新框选或按 Ctrl+V 粘贴图片。");
            _host.Tray.ShowError("截图失败", error.Message);
        }
        finally
        {
            outcome?.Image?.Dispose();
            outcome?.BaseImage?.Dispose();
            _capturing = false;
        }
        return null;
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
