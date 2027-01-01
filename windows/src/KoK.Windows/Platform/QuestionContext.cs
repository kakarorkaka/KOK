using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using KoK.Windows.Core;
using KoK.Windows.Screenshots;
using Drawing = System.Drawing;

namespace KoK.Windows.Platform;

internal sealed record QuestionContext(string? Text = null, BitmapSource? Preview = null,
    string? ImageJpeg = null, string? Label = null, string? Warning = null,
    uint? CopiedAt = null, uint? ObservedAt = null, bool ClearAttachments = false)
{
    public bool Empty => Text is null && ImageJpeg is null;

    public static QuestionContext FromImage(BitmapSource source, string label)
    {
        if (source.PixelWidth <= 0 || source.PixelHeight <= 0 ||
            (long)source.PixelWidth * source.PixelHeight > 64_000_000)
            return new(Warning: "图片尺寸过大，请框选需要的部分。");

        // Encode only pixels, never the source's EXIF, path or clipboard metadata.
        foreach (var size in new[] { 1536, 1200, 900, 640 })
        {
            var ratio = Math.Min(1d, (double)size / Math.Max(source.PixelWidth, source.PixelHeight));
            var width = Math.Max(1, (int)Math.Round(source.PixelWidth * ratio));
            var height = Math.Max(1, (int)Math.Round(source.PixelHeight * ratio));
            var canvas = new DrawingVisual();
            using (var dc = canvas.RenderOpen())
            {
                var bounds = new Rect(0, 0, width, height);
                dc.DrawRectangle(Brushes.White, null, bounds);
                dc.DrawImage(source, bounds);
            }
            var bitmap = new RenderTargetBitmap(width, height, 96, 96, PixelFormats.Pbgra32);
            bitmap.Render(canvas);
            bitmap.Freeze();
            var encoder = new JpegBitmapEncoder { QualityLevel = 88 };
            encoder.Frames.Add(BitmapFrame.Create(bitmap));
            using var stream = new MemoryStream();
            encoder.Save(stream);
            if (stream.Length <= 1_100_000)
                return new(Preview: bitmap, ImageJpeg: Convert.ToBase64String(stream.ToArray()),
                    Label: $"{label} · {width} × {height}");
        }
        return new(Warning: "图片太大，请缩小框选范围。");
    }
}

internal readonly record struct ContextOrigin(IntPtr Window, Drawing.Point Pointer, uint Sequence)
{
    public static ContextOrigin Current() => new(NativeMethods.GetForegroundWindow(),
        System.Windows.Forms.Cursor.Position, NativeMethods.GetClipboardSequenceNumber());
    public bool Active => Window != IntPtr.Zero && Window == NativeMethods.GetForegroundWindow();
}

/// Context is sampled only on demand. No background screen reads, clipboard polling or file access.
internal sealed class QuestionCapture
{
    private readonly CopiedImagePolicy _copies = new(NativeMethods.GetClipboardSequenceNumber());
    private readonly AppSettings _settings;
    private bool _autoEnabled;

    public QuestionCapture(AppSettings settings)
    {
        _settings = settings;
        _autoEnabled = settings.UseCopiedImages;
    }

    public void SettingsChanged()
    {
        if (_autoEnabled == _settings.UseCopiedImages) return;
        _autoEnabled = _settings.UseCopiedImages;
        // Do not resurrect image data copied while automatic import was off.
        _copies.Remember(NativeMethods.GetClipboardSequenceNumber());
    }

    private static QuestionContext Unavailable(string warning) =>
        new(Warning: warning, ClearAttachments: true);
    private static QuestionContext Changed() =>
        Unavailable("剪贴板已变化，请重新提问或按 Ctrl+V 粘贴当前图片。");

    public async Task<QuestionContext> CaptureAsync(ContextOrigin origin, CancellationToken token = default,
        bool clipboardOnly = false)
    {
        var changed = Unavailable("当前窗口已变化，请重新选择上下文。");
        if (token.IsCancellationRequested || !origin.Active) return changed;
        var automatic = _settings.UseCopiedImages;
        uint? observed = automatic ? origin.Sequence : null;
        try
        {
            var choice = _copies.Decide(origin.Sequence, NativeMethods.GetClipboardSequenceNumber(), automatic);
            if (choice == CopiedImagePolicy.Decision.Changed) return Changed();
            if (choice == CopiedImagePolicy.Decision.Inspect)
            {
                // Only a successful read of a non-image may fall through to
                // the pre-existing text selection or pointer. Everything else
                // goes to review, including an inaccessible/sensitive clipboard.
                var copied = ClipboardImage(origin.Sequence, automatic: true);
                if (token.IsCancellationRequested || !origin.Active) return changed;
                if (copied != null) return copied;
            }
            if (clipboardOnly) return new(ObservedAt: observed);
            var selected = await VerifiedSelection.CaptureAsync();
            if (token.IsCancellationRequested || !origin.Active) return changed;
            if (observed != null && observed != NativeMethods.GetClipboardSequenceNumber()) return Changed();
            if (selected != null) return new(Text: selected.Text, ObservedAt: observed);
            if (_settings.UsePointedImages)
            {
                BitmapSource? pointed = null;
                try
                {
                    using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token);
                    deadline.CancelAfter(TimeSpan.FromMilliseconds(650));
                    var stop = deadline.Token;
                    pointed = await Task.Run(() => PointedImage(origin, stop), stop).WaitAsync(stop);
                }
                catch (Exception) { /* Inaccessible or unresponsive UIA provider. */ }
                if (token.IsCancellationRequested || !origin.Active) return changed;
                if (pointed != null)
                    return QuestionContext.FromImage(pointed, "指向的图片") with { ObservedAt = observed };
            }
        }
        catch (Exception)
        {
            return Unavailable("无法读取内容，可以框选或粘贴图片。");
        }
        return new(ObservedAt: observed);
    }

    // Called on the UI dispatcher after any voice recognition wait, immediately
    // before Stage. A second request cannot reuse a not-yet-presented image.
    public QuestionContext? PrepareForReview(QuestionContext? candidate)
    {
        if (candidate == null) return null;
        var now = NativeMethods.GetClipboardSequenceNumber();
        if (candidate.ObservedAt is { } observed && now != observed) return Changed();
        if (candidate.CopiedAt is { } copy && !_copies.TryPresent(copy, now, _settings.UseCopiedImages))
            return Changed();
        return candidate;
    }

    public void RememberRestoredClipboard(uint prior, uint next) => _copies.Restore(prior, next);

    public QuestionContext? Paste()
    {
        var sequence = NativeMethods.GetClipboardSequenceNumber();
        var result = ClipboardImage(sequence, automatic: false);
        if (result?.ImageJpeg != null) _copies.Remember(sequence);
        return result;
    }

    private static QuestionContext? ClipboardImage(uint sequence, bool automatic)
    {
        try
        {
            if (sequence == 0 || sequence != NativeMethods.GetClipboardSequenceNumber()) return Changed();
            var data = Clipboard.GetDataObject();
            if (data == null) return Unavailable("暂时无法读取剪贴板，请重试。");
            var formats = data.GetFormats(autoConvert: false);
            var kind = CopiedImagePolicy.Classify(formats);
            if (sequence != NativeMethods.GetClipboardSequenceNumber()) return Changed();
            if (kind == CopiedImagePolicy.Source.None) return null;
            if (kind == CopiedImagePolicy.Source.Sensitive)
            {
                // Let an explicit ordinary text paste continue through the text box.
                if (!automatic && !Clipboard.ContainsImage() &&
                    !formats.Any(f => f.Equals("PNG", StringComparison.OrdinalIgnoreCase) ||
                                      f.StartsWith("image/", StringComparison.OrdinalIgnoreCase))) return null;
                return Unavailable("剪贴板含受保护内容，未自动带入。请改用框选补图。");
            }
            if (kind == CopiedImagePolicy.Source.Files)
                return Unavailable("请复制单张图片本身，或直接框选需要的区域。");
            if (kind == CopiedImagePolicy.Source.Unsupported)
                return Unavailable("剪贴板图片格式暂不支持，请改用框选补图。");
            var bitmap = kind == CopiedImagePolicy.Source.Png ? ReadPng(data, formats) : Clipboard.GetImage();
            if (bitmap == null) return Unavailable("无法读取这张图片，请重新复制或框选。");
            if (sequence != NativeMethods.GetClipboardSequenceNumber()) return Changed();
            var result = QuestionContext.FromImage(bitmap, "剪贴板图片");
            if (sequence != NativeMethods.GetClipboardSequenceNumber()) return Changed();
            if (result.ImageJpeg == null) return result with { ClearAttachments = true };
            return automatic ? result with { CopiedAt = sequence, ObservedAt = sequence } : result;
        }
        catch (Exception) { return Unavailable("剪贴板暂不可用，请重新复制或框选。"); }
    }

    private static BitmapSource? ReadPng(IDataObject data, string[] formats)
    {
        var name = formats.First(f => f.Equals("PNG", StringComparison.OrdinalIgnoreCase) ||
            f.Equals("image/png", StringComparison.OrdinalIgnoreCase));
        using var stream = data.GetData(name, autoConvert: false) switch
        {
            MemoryStream memory => memory,
            byte[] bytes => new MemoryStream(bytes, writable: false),
            _ => null
        };
        if (stream == null || stream.Length > 32 * 1024 * 1024) return null;
        stream.Position = 0;
        if (!CopiedImagePolicy.IsSinglePng(stream)) return null;
        stream.Position = 0;
        var decoder = new PngBitmapDecoder(stream, BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.OnLoad);
        return decoder.Frames.Count == 1 ? decoder.Frames[0] : null;
    }

    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Drawing.Point point);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr window, uint flags);

    private static BitmapSource? PointedImage(ContextOrigin origin, CancellationToken token)
    {
        if (token.IsCancellationRequested || !origin.Active) return null;
        NativeMethods.GetWindowThreadProcessId(origin.Window, out var owner);
        if (owner == 0 || owner == (uint)Environment.ProcessId) return null;
        var point = new Point(origin.Pointer.X, origin.Pointer.Y);
        var element = AutomationElement.FromPoint(point);
        // Some applications expose a nested text/link marker inside an image.
        // Follow a short parent path but never infer an image from its container.
        for (var depth = 0; depth < 3 && element != null; depth++)
        {
            var current = element.Current;
            if (current.IsPassword || current.IsOffscreen || token.IsCancellationRequested) return null;
            if (current.ControlType == ControlType.Image) break;
            element = TreeWalker.RawViewWalker.GetParent(element);
        }
        if (element == null) return null;
        var item = element.Current;
        if (item.ControlType != ControlType.Image || item.IsPassword || item.IsOffscreen) return null;
        var rect = item.BoundingRectangle;
        if (rect.IsEmpty || !rect.Contains(point) || rect.Width < 16 || rect.Height < 16 ||
            rect.Width * rect.Height > 16_000_000) return null;
        var bounds = Drawing.Rectangle.FromLTRB((int)Math.Ceiling(rect.Left), (int)Math.Ceiling(rect.Top),
            (int)Math.Floor(rect.Right), (int)Math.Floor(rect.Bottom));
        if (!ScreenCapture.VirtualBounds.Contains(bounds)) return null;
        bool Visible(int x, int y) => GetAncestor(WindowFromPoint(new(x, y)), 2) == origin.Window;
        if (!Visible(origin.Pointer.X, origin.Pointer.Y) ||
            !Visible(bounds.Left, bounds.Top) || !Visible(bounds.Right - 1, bounds.Bottom - 1) ||
            !Visible(bounds.Left, bounds.Bottom - 1) || !Visible(bounds.Right - 1, bounds.Top) ||
            !Visible(bounds.Left + bounds.Width / 2, bounds.Top + bounds.Height / 2) ||
            element.Current.BoundingRectangle != rect || !origin.Active) return null;
        if (token.IsCancellationRequested) return null;
        using var clipped = ScreenCapture.Capture(bounds);
        return origin.Active ? BitmapConversion.ToBitmapSource(clipped) : null;
    }
}
