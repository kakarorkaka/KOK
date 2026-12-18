using System.Windows.Media.Imaging;
using Drawing = System.Drawing;
using Imaging = System.Drawing.Imaging;

namespace KoK.Windows.Screenshots;

public static class BitmapConversion
{
    /// <summary>Freeze a WPF image from a System.Drawing bitmap without locking the file/stream.</summary>
    public static BitmapImage ToBitmapSource(Drawing.Bitmap bitmap)
    {
        using var memory = new MemoryStream();
        bitmap.Save(memory, Imaging.ImageFormat.Png);
        memory.Position = 0;
        var image = new BitmapImage();
        image.BeginInit();
        image.CacheOption = BitmapCacheOption.OnLoad;
        image.StreamSource = memory;
        image.EndInit();
        image.Freeze();
        return image;
    }
}
