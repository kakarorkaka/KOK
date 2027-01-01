using System.Windows;
using KoK.Windows.Core;

namespace KoK.Windows.Views;

public partial class WelcomeWindow : Window
{
    private readonly AppHost _host;

    public WelcomeWindow(AppHost host)
    {
        InitializeComponent();
        _host = host;
        var settings = host.Settings;
        var mic = settings.VoiceRecognitionEngine.SendsAudioToCloud()
            ? "当前识别会把录音直传腾讯云。" : "当前使用 Windows 本机识别。";
        var send = settings.VoiceAskAutoSend ? "语音提问自动发送文字和选区。" : "语音提问会先保留为草稿。";
        Disclosure.Text = mic + send + "附图需核对后发送。可从托盘设置调整语音键、识别引擎和自动发送。";
    }

    private void Later_Click(object sender, RoutedEventArgs e) => Close();

    private void Settings_Click(object sender, RoutedEventArgs e)
    {
        Close();
        _host.OpenSettings();
    }

    private void Enable_Click(object sender, RoutedEventArgs e)
    {
        _host.Settings.VoiceTrigger = VoiceTrigger.RightControl;
        _host.Settings.VoiceTriggerConfirmed = true;
        try
        {
            _host.NotifySettingsChanged();
            Close();
        }
        catch (Exception)
        {
            _host.Settings.VoiceTriggerConfirmed = false;
            ErrorText.Text = "无法保存，请检查本机配置目录是否可写。";
            ErrorText.Visibility = Visibility.Visible;
        }
    }
}
