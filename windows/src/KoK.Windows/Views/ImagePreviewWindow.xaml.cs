using System.Windows;
using System.Windows.Media;
using KoK.Windows.Screenshots;
using Drawing = System.Drawing;
using Forms = System.Windows.Forms;
using Imaging = System.Drawing.Imaging;

namespace KoK.Windows.Views;

public partial class ImagePreviewWindow : Window
{
    private Drawing.Bitmap? _bitmap;

    public ImagePreviewWindow(Drawing.Bitmap bitmap, string heading, string info)
    {
        InitializeComponent();
        _bitmap = bitmap;
        Title = $"KoK · {heading}";
        InfoText.Text = info;
        PreviewImage.Source = BitmapConversion.ToBitmapSource(bitmap);
        Closed += (_, _) =>
        {
            _bitmap?.Dispose();
            _bitmap = null;
        };
    }

    private void CopyButton_Click(object sender, RoutedEventArgs e)
    {
        if (_bitmap is null)
        {
            return;
        }
        try
        {
            Forms.Clipboard.SetImage(_bitmap);
            StatusText.Text = "已复制到剪贴板";
        }
        catch (Exception error)
        {
            StatusText.Text = $"复制失败：{error.Message}";
            StatusText.Foreground = (Brush)FindResource("KoKDangerBrush");
        }
    }

    private void SaveButton_Click(object sender, RoutedEventArgs e)
    {
        if (_bitmap is null)
        {
            return;
        }
        var dialog = new Microsoft.Win32.SaveFileDialog
        {
            Title = "保存长截图",
            Filter = "PNG 图片|*.png",
            AddExtension = true,
            OverwritePrompt = true,
            FileName = $"KoK-Long-{DateTime.Now:yyyyMMdd-HHmmss}.png"
        };
        if (dialog.ShowDialog(this) != true)
        {
            return;
        }
        try
        {
            _bitmap.Save(dialog.FileName, Imaging.ImageFormat.Png);
            StatusText.Text = $"已保存：{dialog.FileName}";
            StatusText.Foreground = (Brush)FindResource("KoKInkSecondaryBrush");
        }
        catch (Exception error)
        {
            StatusText.Text = $"保存失败：{error.Message}";
            StatusText.Foreground = (Brush)FindResource("KoKDangerBrush");
        }
    }

    private void CloseButton_Click(object sender, RoutedEventArgs e) => Close();
}
