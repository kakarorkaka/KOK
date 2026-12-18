using Drawing = System.Drawing;
using KoK.Windows.Views;

namespace KoK.Windows.Screenshots;

public sealed class ScreenshotOcrController : IDisposable
{
    private readonly AppHost _host;
    private ScreenshotOcrWindow? _window;

    public ScreenshotOcrController(AppHost host)
    {
        _host = host;
    }

    public void Show(Drawing.Bitmap image)
    {
        if (_window is { IsVisible: true })
        {
            _window.ReplaceImage(image);
            _window.Activate();
            return;
        }
        var window = new ScreenshotOcrWindow(image);
        window.Closed += (_, _) => _window = null;
        _window = window;
        window.Show();
        window.Activate();
    }

    public void Dispose()
    {
        _window?.Close();
        _window = null;
    }
}
