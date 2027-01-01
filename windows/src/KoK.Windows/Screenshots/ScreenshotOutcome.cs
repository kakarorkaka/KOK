using Drawing = System.Drawing;

namespace KoK.Windows.Screenshots;

public enum ScreenshotAction
{
    Copy,
    Save,
    Ask,
    OcrTranslate,
    LongScreenshot
}

public sealed class ScreenshotOutcome
{
    public ScreenshotAction Action { get; init; }
    public Drawing.Rectangle ScreenArea { get; init; }
    public Drawing.Bitmap? Image { get; set; }
    public Drawing.Bitmap? BaseImage { get; set; }
}
