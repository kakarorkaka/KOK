using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using KoK.Windows.Core;
using KoK.Windows.Services;

namespace KoK.Windows.Views;

public partial class SettingsWindow : Window
{
    private readonly AppHost _host;
    private bool _loading;

    public SettingsWindow()
    {
        InitializeComponent();
        _host = AppHost.Current ?? throw new InvalidOperationException("AppHost is not initialized");
        AboutVersionText.Text = $"KoK for Windows · {typeof(App).Assembly.GetName().Version?.ToString(3) ?? "5.20.0"} Preview";
        LoadFromSettings();
    }

    private void LoadFromSettings()
    {
        _loading = true;
        try
        {
            TranslationPromptBox.Text = _host.Settings.GlobalSystemPrompt;
            ChatPromptBox.Text = _host.Settings.ChatSystemPrompt;
            TranslateHotkeyBox.Text = _host.Settings.TranslateHotkey;
            AskHotkeyBox.Text = _host.Settings.AskHotkey;
            VoiceInputHotkeyBox.Text = _host.Settings.VoiceInputHotkey;
            VoiceAskHotkeyBox.Text = _host.Settings.VoiceAskHotkey;
            ScreenshotHotkeyBox.Text = _host.Settings.ScreenshotHotkey;
            LoadVoiceLanguages();
            LaunchAtLoginBox.IsChecked = StartupManager.IsEnabled();
            RefreshProviderList(selectId: null);
        }
        finally
        {
            _loading = false;
        }
        UpdateProviderDetails();
    }

    private void RefreshProviderList(Guid? selectId)
    {
        _loading = true;
        try
        {
            ProviderListBox.ItemsSource = null;
            ProviderListBox.ItemsSource = _host.Settings.Providers;
            var selected = _host.Settings.Providers.FirstOrDefault(provider => provider.Id == selectId)
                ?? _host.Settings.Providers.FirstOrDefault();
            ProviderListBox.SelectedItem = selected;
            RefreshEngineBoxes();
        }
        finally
        {
            _loading = false;
        }
        UpdateProviderDetails();
    }

    private void RefreshEngineBoxes()
    {
        var translationEngines = UiChoices.BuildEngines(_host.SettingsStore, chatOnly: false);
        TranslationEngineBox.ItemsSource = translationEngines;
        TranslationEngineBox.SelectedItem = translationEngines
            .FirstOrDefault(choice => choice.Id == _host.Settings.SelectedEngineId)
            ?? translationEngines.FirstOrDefault();

        var chatEngines = UiChoices.BuildEngines(_host.SettingsStore, chatOnly: true);
        ChatEngineBox.ItemsSource = chatEngines;
        ChatEngineBox.SelectedItem = chatEngines
            .FirstOrDefault(choice => choice.Id == _host.Settings.ChatEngineId)
            ?? chatEngines.FirstOrDefault();
    }

    private void UpdateProviderDetails()
    {
        var provider = ProviderListBox.SelectedItem as Provider;
        if (provider is null)
        {
            ProviderTitleText.Text = "没有服务商";
            ProviderDetailsBox.Text = "";
            EditProviderButton.IsEnabled = false;
            DeleteProviderButton.IsEnabled = false;
            return;
        }

        ProviderTitleText.Text = provider.Name + (provider.IsBuiltIn() ? " · 内置" : "");
        var models = provider.Models.Any()
            ? string.Join("、", provider.Models.Take(12).Select(model => model.Name))
            : "无";
        var keyStatus = provider.IsBuiltIn()
            ? "设备标识（免配置）"
            : string.IsNullOrWhiteSpace(provider.ApiKey) ? "未填写" : "已保存";
        var lines = new List<string>
        {
            provider.Type.FriendlyName(),
            provider.ApiUrl,
            $"模型：{models}",
            $"API Key：{keyStatus}"
        };
        if (!string.IsNullOrWhiteSpace(provider.Note))
        {
            lines.Add(provider.Note);
        }
        ProviderDetailsBox.Text = string.Join("\n", lines);
        EditProviderButton.IsEnabled = !provider.IsBuiltIn();
        DeleteProviderButton.IsEnabled = !provider.IsBuiltIn();
    }

    private void ProviderListBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        UpdateProviderDetails();
    }

    private void AddProviderButton_Click(object sender, RoutedEventArgs e)
    {
        var dialog = new ProviderEditorWindow { Owner = this };
        if (dialog.ShowDialog() != true || dialog.Result is null)
        {
            return;
        }
        try
        {
            _host.SettingsStore.AddProvider(dialog.Result);
            _host.NotifySettingsChanged();
            RefreshProviderList(dialog.Result.Id);
            SetStatus("已添加服务商");
        }
        catch (Exception error)
        {
            SetStatus($"添加服务商失败：{error.Message}", error: true);
        }
    }

    private void EditProviderButton_Click(object sender, RoutedEventArgs e)
    {
        var provider = ProviderListBox.SelectedItem as Provider;
        if (provider is null || provider.IsBuiltIn())
        {
            return;
        }
        var dialog = new ProviderEditorWindow(provider) { Owner = this };
        if (dialog.ShowDialog() != true || dialog.Result is null)
        {
            return;
        }
        try
        {
            _host.SettingsStore.UpdateProvider(dialog.Result);
            _host.NotifySettingsChanged();
            RefreshProviderList(provider.Id);
            SetStatus("已保存服务商");
        }
        catch (Exception error)
        {
            SetStatus($"保存服务商失败：{error.Message}", error: true);
        }
    }

    private void DeleteProviderButton_Click(object sender, RoutedEventArgs e)
    {
        var provider = ProviderListBox.SelectedItem as Provider;
        if (provider is null || provider.IsBuiltIn())
        {
            return;
        }
        var result = MessageBox.Show(this,
            $"删除服务商「{provider.Name}」及其 {provider.Models.Count} 个模型？",
            "KoK", MessageBoxButton.OKCancel, MessageBoxImage.Question);
        if (result != MessageBoxResult.OK)
        {
            return;
        }
        try
        {
            _host.SettingsStore.DeleteProvider(provider.Id);
            _host.NotifySettingsChanged();
            RefreshProviderList(selectId: null);
            SetStatus("已删除服务商");
        }
        catch (Exception error)
        {
            SetStatus($"删除服务商失败：{error.Message}", error: true);
        }
    }

    private void TranslationEngineBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || TranslationEngineBox.SelectedItem is not EngineChoice choice)
        {
            return;
        }
        _host.SettingsStore.SelectTranslationEngine(choice.Id);
        _host.NotifySettingsChanged();
    }

    private void ChatEngineBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loading || ChatEngineBox.SelectedItem is not EngineChoice choice)
        {
            return;
        }
        _host.SettingsStore.SelectChatEngine(choice.Id);
        _host.NotifySettingsChanged();
    }

    private void SaveButton_Click(object sender, RoutedEventArgs e)
    {
        if (!_host.TryUpdateHotkeys(
                TranslateHotkeyBox.Text,
                AskHotkeyBox.Text,
                VoiceInputHotkeyBox.Text,
                VoiceAskHotkeyBox.Text,
                ScreenshotHotkeyBox.Text,
                out var hotkeyError))
        {
            SetStatus(hotkeyError ?? "快捷键注册失败。", error: true);
            return;
        }

        _host.Settings.GlobalSystemPrompt = TranslationPromptBox.Text;
        _host.Settings.ChatSystemPrompt = ChatPromptBox.Text;
        _host.Settings.VoiceLanguage =
            (VoiceLanguageBox.SelectedItem as VoiceLanguageInfo)?.CultureName ?? "";
        TranslateHotkeyBox.Text = _host.Settings.TranslateHotkey;
        AskHotkeyBox.Text = _host.Settings.AskHotkey;
        VoiceInputHotkeyBox.Text = _host.Settings.VoiceInputHotkey;
        VoiceAskHotkeyBox.Text = _host.Settings.VoiceAskHotkey;
        ScreenshotHotkeyBox.Text = _host.Settings.ScreenshotHotkey;
        _host.NotifySettingsChanged();

        var launchAtLogin = LaunchAtLoginBox.IsChecked == true;
        if (!StartupManager.SetEnabled(launchAtLogin))
        {
            SetStatus("无法更新开机自启设置，其他设置已保存。", error: true);
        }
        else
        {
            _host.Settings.LaunchAtLogin = launchAtLogin;
            _host.SettingsStore.Save();
            SetStatus("已保存");
        }
    }

    private void CloseButton_Click(object sender, RoutedEventArgs e) => Close();

    private void LoadVoiceLanguages()
    {
        var installed = VoiceRecognitionService.InstalledLanguages();
        var choices = new List<VoiceLanguageInfo>
        {
            new("", "跟随系统默认")
        };
        choices.AddRange(installed);
        VoiceLanguageBox.ItemsSource = choices;
        VoiceLanguageBox.SelectedItem = choices.FirstOrDefault(choice =>
            choice.CultureName.Equals(_host.Settings.VoiceLanguage, StringComparison.OrdinalIgnoreCase))
            ?? choices[0];
        VoiceLanguageHint.Text = installed.Count == 0
            ? "Windows 没有安装可用的语音识别语言。请在 Windows 设置 → 语言中安装对应语言的语音识别。"
            : "使用 Windows 自带的桌面语音识别（System.Speech）。需要麦克风权限，语言包在 Windows 设置中管理。";
    }

    private void SetStatus(string text, bool error = false)
    {
        StatusText.Text = text;
        StatusText.Foreground = error
            ? (Brush)FindResource("KoKDangerBrush")
            : (Brush)FindResource("KoKInkSecondaryBrush");
    }
}
