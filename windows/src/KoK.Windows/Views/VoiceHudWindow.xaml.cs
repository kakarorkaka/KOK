using System.Windows;
using System.Windows.Media;

namespace KoK.Windows.Views;

public partial class VoiceHudWindow : Window
{
    public event Action? CancelRequested;

    public VoiceHudWindow()
    {
        InitializeComponent();
        Loaded += (_, _) => PositionOverWorkArea();
    }

    public void SetStatus(string status, string hint, bool canCancel)
    {
        StatusText.Text = status;
        HintText.Text = hint;
        CancelButton.Visibility = canCancel ? Visibility.Visible : Visibility.Collapsed;
    }

    public void SetTranscript(string text)
    {
        if (string.IsNullOrWhiteSpace(text))
        {
            TranscriptText.Text = "开始说话…";
            TranscriptText.Foreground = new SolidColorBrush(Color.FromRgb(0x99, 0x9F, 0xA6));
        }
        else
        {
            TranscriptText.Text = text;
            TranscriptText.Foreground = Brushes.White;
        }
    }

    public void ShowWithoutActivation()
    {
        if (!IsVisible)
        {
            Show();
        }
        PositionOverWorkArea();
    }

    private void PositionOverWorkArea()
    {
        var area = SystemParameters.WorkArea;
        Left = area.Left + Math.Max(0, (area.Width - ActualWidth) / 2);
        Top = area.Bottom - ActualHeight - 80;
    }

    private void CancelButton_Click(object sender, RoutedEventArgs e) => CancelRequested?.Invoke();
}
