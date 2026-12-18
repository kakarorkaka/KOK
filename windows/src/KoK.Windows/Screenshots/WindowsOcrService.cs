using Drawing = System.Drawing;
using Imaging = System.Drawing.Imaging;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;

namespace KoK.Windows.Screenshots;

/// <summary>Windows built-in OCR (Windows.Media.Ocr), no network or extra install.</summary>
public static class WindowsOcrService
{
    private const int MaximumDimension = 2600;

    public static IReadOnlyList<string> AvailableLanguages()
    {
        try
        {
            return OcrEngine.AvailableRecognizerLanguages
                .Select(language => language.DisplayName)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
        }
        catch
        {
            return [];
        }
    }

    public static async Task<string> RecognizeAsync(
        Drawing.Bitmap image,
        CancellationToken cancellationToken = default)
    {
        cancellationToken.ThrowIfCancellationRequested();
        OcrEngine? engine = null;
        try
        {
            engine = OcrEngine.TryCreateFromUserProfileLanguages();
        }
        catch
        {
            // Some Windows Server/CI images have no user profile OCR engine.
        }
        if (engine is null)
        {
            try
            {
                var languages = OcrEngine.AvailableRecognizerLanguages;
                if (languages.Count > 0)
                {
                    engine = OcrEngine.TryCreateFromLanguage(languages[0]);
                }
            }
            catch
            {
                // handled below as a missing language pack
            }
        }
        if (engine is null)
        {
            throw new InvalidOperationException(
                "Windows 没有可用的 OCR 语言包。请在 Windows 设置 → 时间和语言 → 语言和区域中添加语言并安装 OCR 支持。");
        }

        Drawing.Bitmap? scaled = null;
        try
        {
            var source = image;
            if (image.Width > MaximumDimension || image.Height > MaximumDimension)
            {
                var scale = Math.Min(
                    MaximumDimension / (double)image.Width,
                    MaximumDimension / (double)image.Height);
                var width = Math.Max(1, (int)(image.Width * scale));
                var height = Math.Max(1, (int)(image.Height * scale));
                scaled = new Drawing.Bitmap(width, height, Imaging.PixelFormat.Format32bppPArgb);
                using var graphics = Drawing.Graphics.FromImage(scaled);
                graphics.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
                graphics.DrawImage(image, 0, 0, width, height);
                source = scaled;
            }

            using var memory = new MemoryStream();
            source.Save(memory, Imaging.ImageFormat.Png);
            cancellationToken.ThrowIfCancellationRequested();

            using var stream = new InMemoryRandomAccessStream();
            using (var writer = new DataWriter(stream.GetOutputStreamAt(0)))
            {
                writer.WriteBytes(memory.ToArray());
                await writer.StoreAsync();
                await writer.FlushAsync();
                writer.DetachStream();
            }
            stream.Seek(0);
            cancellationToken.ThrowIfCancellationRequested();

            var decoder = await BitmapDecoder.CreateAsync(stream);
            using var softwareBitmap = await decoder.GetSoftwareBitmapAsync(
                BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
            cancellationToken.ThrowIfCancellationRequested();
            var result = await engine.RecognizeAsync(softwareBitmap);
            cancellationToken.ThrowIfCancellationRequested();

            var lines = result.Lines
                .Where(line => !string.IsNullOrWhiteSpace(line.Text))
                .Select(line => new
                {
                    line.Text,
                    Top = line.Words.Count > 0 ? line.Words.Min(word => word.BoundingRect.Y) : 0,
                    Left = line.Words.Count > 0 ? line.Words.Min(word => word.BoundingRect.X) : 0
                })
                .OrderBy(line => Math.Round(line.Top / 6.0))
                .ThenBy(line => line.Left)
                .Select(line => line.Text.Trim())
                .Where(text => text.Length > 0)
                .ToList();
            return string.Join("\n", lines);
        }
        finally
        {
            scaled?.Dispose();
        }
    }
}
