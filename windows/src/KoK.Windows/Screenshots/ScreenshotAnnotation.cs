using Drawing = System.Drawing;
using Drawing2D = System.Drawing.Drawing2D;
using Imaging = System.Drawing.Imaging;

namespace KoK.Windows.Screenshots;

public enum ScreenshotTool
{
    None,
    Rectangle,
    Ellipse,
    Arrow,
    Brush,
    Mosaic,
    Text
}

public sealed class ScreenshotAnnotation
{
    public ScreenshotTool Kind { get; init; }
    public Drawing.Color Ink { get; init; } = Drawing.Color.FromArgb(0xFF, 0x3B, 0x30);
    public float LineWidth { get; init; } = 4;
    public Drawing.RectangleF Rect { get; init; }
    public Drawing.PointF Start { get; init; }
    public Drawing.PointF End { get; init; }
    public IReadOnlyList<Drawing.PointF> Points { get; init; } = Array.Empty<Drawing.PointF>();
    public string Text { get; init; } = "";
    public float FontSize { get; init; } = 18;
}

/// <summary>Draws the same annotations both on the live overlay and on the exported bitmap.</summary>
public static class ScreenshotAnnotationRenderer
{
    private const int MosaicCell = 12;

    public static void Render(
        Drawing.Graphics graphics,
        Drawing.Rectangle clip,
        Drawing.Bitmap screenshot,
        IEnumerable<ScreenshotAnnotation> annotations)
    {
        graphics.SmoothingMode = Drawing2D.SmoothingMode.AntiAlias;
        foreach (var annotation in annotations)
        {
            Draw(graphics, clip, screenshot, annotation);
        }
    }

    private static void Draw(
        Drawing.Graphics graphics,
        Drawing.Rectangle clip,
        Drawing.Bitmap screenshot,
        ScreenshotAnnotation annotation)
    {
        switch (annotation.Kind)
        {
            case ScreenshotTool.Rectangle:
                using (var pen = MakePen(annotation))
                {
                    graphics.DrawRectangle(pen, annotation.Rect.X, annotation.Rect.Y,
                        annotation.Rect.Width, annotation.Rect.Height);
                }
                break;
            case ScreenshotTool.Ellipse:
                using (var pen = MakePen(annotation))
                {
                    graphics.DrawEllipse(pen, annotation.Rect);
                }
                break;
            case ScreenshotTool.Arrow:
                DrawArrow(graphics, annotation);
                break;
            case ScreenshotTool.Brush:
                DrawBrush(graphics, annotation);
                break;
            case ScreenshotTool.Mosaic:
                DrawMosaic(graphics, clip, screenshot, annotation.Rect);
                break;
            case ScreenshotTool.Text:
                DrawText(graphics, annotation);
                break;
        }
    }

    private static Drawing.Pen MakePen(ScreenshotAnnotation annotation)
    {
        var pen = new Drawing.Pen(annotation.Ink, Math.Max(1, annotation.LineWidth))
        {
            StartCap = Drawing2D.LineCap.Round,
            EndCap = Drawing2D.LineCap.Round,
            LineJoin = Drawing2D.LineJoin.Round
        };
        return pen;
    }

    private static void DrawArrow(Drawing.Graphics graphics, ScreenshotAnnotation annotation)
    {
        using var pen = MakePen(annotation);
        var dx = annotation.End.X - annotation.Start.X;
        var dy = annotation.End.Y - annotation.Start.Y;
        var length = MathF.Sqrt(dx * dx + dy * dy);
        if (length < 1)
        {
            return;
        }
        graphics.DrawLine(pen, annotation.Start, annotation.End);

        var headLength = Math.Clamp(length * 0.28f, 12, 28);
        var angle = MathF.Atan2(dy, dx);
        const float spread = 0.48f;
        var left = new Drawing.PointF(
            annotation.End.X - headLength * MathF.Cos(angle - spread),
            annotation.End.Y - headLength * MathF.Sin(angle - spread));
        var right = new Drawing.PointF(
            annotation.End.X - headLength * MathF.Cos(angle + spread),
            annotation.End.Y - headLength * MathF.Sin(angle + spread));
        graphics.DrawLines(pen, new[] { left, annotation.End, right });
    }

    private static void DrawBrush(Drawing.Graphics graphics, ScreenshotAnnotation annotation)
    {
        if (annotation.Points.Count < 2)
        {
            return;
        }
        using var pen = MakePen(annotation);
        graphics.DrawLines(pen, annotation.Points.ToArray());
    }

    private static void DrawMosaic(
        Drawing.Graphics graphics,
        Drawing.Rectangle clip,
        Drawing.Bitmap screenshot,
        Drawing.RectangleF rawRect)
    {
        var rect = Drawing.Rectangle.Intersect(clip, Drawing.Rectangle.Round(rawRect));
        if (rect.Width <= 0 || rect.Height <= 0)
        {
            return;
        }

        var cell = Math.Max(4, MosaicCell);
        using var brush = new Drawing.SolidBrush(Drawing.Color.Gray);
        for (var y = rect.Top; y < rect.Bottom; y += cell)
        {
            for (var x = rect.Left; x < rect.Right; x += cell)
            {
                var sampleX = Math.Min(screenshot.Width - 1, x + cell / 2);
                var sampleY = Math.Min(screenshot.Height - 1, y + cell / 2);
                if (sampleX < 0 || sampleY < 0)
                {
                    continue;
                }
                brush.Color = screenshot.GetPixel(sampleX, sampleY);
                var width = Math.Min(cell, rect.Right - x);
                var height = Math.Min(cell, rect.Bottom - y);
                graphics.FillRectangle(brush, x, y, width, height);
            }
        }
    }

    private static void DrawText(Drawing.Graphics graphics, ScreenshotAnnotation annotation)
    {
        if (string.IsNullOrEmpty(annotation.Text))
        {
            return;
        }
        using var font = new Drawing.Font("Microsoft YaHei UI", Math.Max(10, annotation.FontSize),
            Drawing.FontStyle.Bold, Drawing.GraphicsUnit.Pixel);
        using var shadow = new Drawing.SolidBrush(Drawing.Color.FromArgb(150, 0, 0, 0));
        using var brush = new Drawing.SolidBrush(annotation.Ink);
        var y = annotation.Start.Y;
        foreach (var line in annotation.Text.Replace("\r", "").Split('\n'))
        {
            var lineHeight = font.GetHeight(graphics) + 2;
            graphics.DrawString(line, font, shadow, annotation.Start.X + 1, y + 1);
            graphics.DrawString(line, font, brush, annotation.Start.X, y);
            y += lineHeight;
        }
    }

    public static Drawing.Bitmap RenderCropped(
        Drawing.Bitmap screenshot,
        Drawing.Rectangle selection,
        IReadOnlyList<ScreenshotAnnotation> annotations)
    {
        var crop = Drawing.Rectangle.Intersect(
            new Drawing.Rectangle(Drawing.Point.Empty, screenshot.Size), selection);
        if (crop.Width <= 0 || crop.Height <= 0)
        {
            throw new InvalidOperationException("截图选区为空");
        }

        var result = new Drawing.Bitmap(crop.Width, crop.Height, Imaging.PixelFormat.Format32bppPArgb);
        try
        {
            using var graphics = Drawing.Graphics.FromImage(result);
            graphics.DrawImage(
                screenshot,
                new Drawing.Rectangle(0, 0, crop.Width, crop.Height),
                crop,
                Drawing.GraphicsUnit.Pixel);
            graphics.TranslateTransform(-crop.X, -crop.Y);
            graphics.SetClip(new Drawing.Rectangle(crop.X, crop.Y, crop.Width, crop.Height));
            Render(graphics, crop, screenshot, annotations);
            return result;
        }
        catch
        {
            result.Dispose();
            throw;
        }
    }
}
