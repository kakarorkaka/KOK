using Drawing = System.Drawing;
using Imaging = System.Drawing.Imaging;
using KoK.Windows.Views;

namespace KoK.Windows.Screenshots;

/// <summary>
/// Captures the selected screen region repeatedly while the user scrolls the
/// page. Overlapping rows are detected and the new bottom strip is appended.
/// </summary>
public sealed class LongScreenshotController : IDisposable
{
    private readonly AppHost _host;
    private bool _active;
    private bool _finishRequested;
    private bool _cancelRequested;
    private CancellationTokenSource? _cts;
    private LongScreenshotHudForm? _hud;
    private bool _disposed;

    public bool IsActive => _active;

    public LongScreenshotController(AppHost host)
    {
        _host = host;
    }

    public async Task RunAsync(Drawing.Rectangle area)
    {
        if (_disposed || _active || area.Width < 8 || area.Height < 8)
        {
            return;
        }
        _active = true;
        _finishRequested = false;
        _cancelRequested = false;
        _cts = new CancellationTokenSource();
        try
        {
            if (!_host.Hotkeys.TryEnableLongCaptureKeys())
            {
                _host.Tray.ShowError(
                    "长截图没有开始",
                    "无法注册 Enter / Esc 临时快捷键，可能被其他程序占用。");
                return;
            }
            _host.Hotkeys.CaptureFinishPressed += OnFinishPressed;
            _host.Hotkeys.EscapeCancelPressed += OnCancelPressed;

            _hud = new LongScreenshotHudForm(area);
            _hud.FinishRequested += OnFinishPressed;
            _hud.CancelRequested += OnCancelPressed;
            _hud.UpdateProgress(0, area.Height, "向下滚动页面，KoK 会自动拼接。");
            _hud.Show();

            var capture = await CaptureAsync(area, _cts.Token);
            if (_cancelRequested || capture is null)
            {
                return;
            }
            var info = $"{capture.Image.Width} × {capture.Image.Height} 像素";
            if (capture.ReachedLimit)
            {
                info += " · 已达到长度上限";
            }
            var preview = new ImagePreviewWindow(capture.Image, "长截图预览", info);
            preview.Show();
            preview.Activate();
        }
        catch (OperationCanceledException)
        {
            // Esc or Cancel button.
        }
        catch (Exception error)
        {
            AppLog.Error("long screenshot: failed", error);
            _host.Tray.ShowError("长截图失败", error.Message);
        }
        finally
        {
            _host.Hotkeys.CaptureFinishPressed -= OnFinishPressed;
            _host.Hotkeys.EscapeCancelPressed -= OnCancelPressed;
            _host.Hotkeys.DisableLongCaptureKeys();
            if (_hud is not null)
            {
                _hud.FinishRequested -= OnFinishPressed;
                _hud.CancelRequested -= OnCancelPressed;
                try
                {
                    _hud.Close();
                    _hud.Dispose();
                }
                catch
                {
                    // shutting down
                }
                _hud = null;
            }
            _cts?.Dispose();
            _cts = null;
            _active = false;
        }
    }

    private sealed record LongCaptureResult(Drawing.Bitmap Image, bool ReachedLimit);

    private async Task<LongCaptureResult?> CaptureAsync(Drawing.Rectangle area, CancellationToken token)
    {
        var segments = new List<Drawing.Bitmap>();
        Drawing.Bitmap? initial = null;
        Drawing.Bitmap? previous = null;
        try
        {
            initial = ScreenCapture.Capture(area);
            segments.Add(initial);
            previous = initial;
            var totalHeight = initial.Height;
            var acceptedShifts = 0;
            var maxHeight = Math.Min(
                18000,
                Math.Max(area.Height, 32_000_000 / Math.Max(1, area.Width)));
            _hud?.UpdateProgress(0, totalHeight);
            var lastProgressAt = DateTime.UtcNow;
            var waitingHint = false;

            while (!_finishRequested && totalHeight < maxHeight)
            {
                await Task.Delay(130, token);
                if (_finishRequested)
                {
                    break;
                }
                if (!waitingHint && DateTime.UtcNow - lastProgressAt > TimeSpan.FromMilliseconds(1800))
                {
                    _hud?.UpdateProgress(acceptedShifts, totalHeight, "等待滚动…");
                    waitingHint = true;
                }

                Drawing.Bitmap current;
                try
                {
                    current = ScreenCapture.Capture(area);
                }
                catch
                {
                    continue;
                }

                var shift = LongScreenshotMatcher.FindVerticalShift(previous, current);
                if (shift <= 0 || shift >= area.Height)
                {
                    current.Dispose();
                    continue;
                }
                if (totalHeight + shift > maxHeight)
                {
                    current.Dispose();
                    break;
                }

                var stripRectangle = new Drawing.Rectangle(0, area.Height - shift, area.Width, shift);
                segments.Add(current.Clone(stripRectangle, Imaging.PixelFormat.Format32bppPArgb));
                if (!ReferenceEquals(previous, initial))
                {
                    previous?.Dispose();
                }
                previous = current;
                totalHeight += shift;
                acceptedShifts++;
                waitingHint = false;
                lastProgressAt = DateTime.UtcNow;
                _hud?.UpdateProgress(acceptedShifts, totalHeight);
            }

            var result = Compose(segments, area.Width, totalHeight);
            var reachedLimit = totalHeight >= maxHeight && !_finishRequested;
            return new LongCaptureResult(result, reachedLimit);
        }
        finally
        {
            if (previous is not null && !segments.Contains(previous))
            {
                previous.Dispose();
            }
            foreach (var segment in segments)
            {
                segment.Dispose();
            }
        }
    }

    private static Drawing.Bitmap Compose(
        IReadOnlyList<Drawing.Bitmap> segments,
        int width,
        int height)
    {
        var result = new Drawing.Bitmap(width, height, Imaging.PixelFormat.Format32bppPArgb);
        try
        {
            using var graphics = Drawing.Graphics.FromImage(result);
            var y = 0;
            foreach (var segment in segments)
            {
                graphics.DrawImageUnscaled(segment, 0, y);
                y += segment.Height;
            }
            return result;
        }
        catch
        {
            result.Dispose();
            throw;
        }
    }

    private void OnFinishPressed()
    {
        _finishRequested = true;
    }

    private void OnCancelPressed()
    {
        _cancelRequested = true;
        _cts?.Cancel();
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }
        _disposed = true;
        _cancelRequested = true;
        _cts?.Cancel();
        try
        {
            _hud?.Close();
        }
        catch
        {
            // already closed
        }
    }
}
