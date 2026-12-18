using Drawing = System.Drawing;
using Imaging = System.Drawing.Imaging;
using Forms = System.Windows.Forms;

namespace KoK.Windows.Screenshots;

public static class ScreenCapture
{
    public static Drawing.Rectangle VirtualBounds => Forms.SystemInformation.VirtualScreen;

    public static Drawing.Bitmap Capture(Drawing.Rectangle bounds)
    {
        if (bounds.Width <= 0 || bounds.Height <= 0)
        {
            throw new ArgumentException("截图区域为空", nameof(bounds));
        }

        var bitmap = new Drawing.Bitmap(bounds.Width, bounds.Height, Imaging.PixelFormat.Format32bppPArgb);
        try
        {
            using var graphics = Drawing.Graphics.FromImage(bitmap);
            graphics.CopyFromScreen(
                bounds.Location,
                Drawing.Point.Empty,
                bounds.Size,
                Drawing.CopyPixelOperation.SourceCopy);
            return bitmap;
        }
        catch
        {
            bitmap.Dispose();
            throw;
        }
    }
}
