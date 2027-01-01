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
    private bool _didLoadUsage;

    public SettingsWindow()
    {
        InitializeComponent();
        ShortcutRecorder.Attach(MenuKeyBox, TranslateHotkeyBox, AskHotkeyBox, VoiceInputHotkeyBox, VoiceAskHotkeyBox, ScreenshotHotkeyBox);
        _host = AppHost.Current ?? throw new InvalidOperationException("AppHost is not initialized");
        AboutVersionText.Text = $"KoK for Windows · {typeof(App).Assembly.GetName().Version?.ToString(3) ?? "7.0.0"} Preview 2";
        LoadFromSettings();
    }

    private void SectionChanged(object sender, SelectionChangedEventArgs e)
    {
        // Nested engine and provider selectors also bubble SelectionChanged.
        if (sender is TabControl tabs && e.OriginalSource == tabs &&
            tabs.Template?.FindName("PageScroll", tabs) is ScrollViewer page)
        {
            page.ScrollToTop();
            if (IsLoaded && !_didLoadUsage && tabs.SelectedItem == PlanSection && _host.Hotkeys.Started)
            {
                _didLoadUsage = true;
                _ = LoadUsageAsync(null);
            }
        }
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
            MenuKeyBox.Text = _host.Settings.ActionMenuHotkey;
            VoiceTriggerBox.SelectedIndex = (int)_host.Settings.VoiceTrigger;
            PolishLevelBox.SelectedIndex = (int)_host.Settings.VoicePolishStrength;
            PolishBox.IsChecked = _host.Settings.VoicePolish;
            PointedBox.IsChecked = _host.Settings.UsePointedImages;
            CopiedBox.IsChecked = _host.Settings.UseCopiedImages;
            FirstRunHint.Visibility = _host.Settings.VoiceTriggerConfirmed ? Visibility.Collapsed : Visibility.Visible;
            AutoSendBox.IsChecked = _host.Settings.VoiceAskAutoSend;
            KeepDictationsBox.IsChecked = _host.Settings.KeepDictationHistory;
            VoiceTermsBox.Text = _host.Settings.VoiceTerms;
            LoadVoiceEngines();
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

        ProviderTitleText.Text = provider.Name;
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
        if (!string.IsNullOrWhiteSpace(provider.Note) && !(provider.IsBuiltIn() && provider.Note == "免配置"))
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

    private void Example_Click(object sender, RoutedEventArgs e) => _host.OpenActionExample();
    private void Manage_Click(object sender, RoutedEventArgs e) => _host.ManageActions();

    private void ClearScreenshotKey_Click(object sender, RoutedEventArgs e)
    {
        ScreenshotHotkeyBox.Clear();
        SetStatus("保存后将解除截图快捷键。");
    }

    private void AdvancedCapture_Click(object sender, RoutedEventArgs e)
    {
        if (_host.Screenshots.Busy || _host.VoiceController.Busy)
        {
            SetStatus("请先结束当前语音或截图。");
            return;
        }
        // Keep unsaved preferences and allow long capture to use the original window.
        Hide();
        try { _host.Screenshots.Start(); }
        finally
        {
            if (!_host.IsShuttingDown && !_host.Screenshots.Busy && !_host.Screenshots.OpenedResult)
            {
                Show();
                Activate();
            }
        }
    }

    private void SaveButton_Click(object sender, RoutedEventArgs e)
    {
        var terms = TencentHyASRHotwords.PersonalTerms(VoiceTermsBox.Text);
        if (terms.Length > TencentHyASRHotwords.MaximumCount || terms.Any(t => !TencentHyASRHotwords.ValidTerm(t)))
        {
            SetStatus("最多 128 个热词，每词最多 30 字符，不含空格、英文逗号和竖线。", error: true);
            Sections.SelectedItem = VoiceSection;
            Sections.UpdateLayout();
            VoiceTermsBox.Focus();
            VoiceTermsBox.BringIntoView();
            return;
        }
        if (!_host.TryUpdateHotkeys(
                TranslateHotkeyBox.Text,
                AskHotkeyBox.Text,
                VoiceInputHotkeyBox.Text,
                VoiceAskHotkeyBox.Text,
                ScreenshotHotkeyBox.Text,
                MenuKeyBox.Text,
                out var hotkeyError))
        {
            if (!string.IsNullOrWhiteSpace(ScreenshotHotkeyBox.Text) &&
                (hotkeyError?.Contains("截图") == true || hotkeyError?.Contains(ScreenshotHotkeyBox.Text) == true))
            {
                AdvancedSection.IsExpanded = true;
                Sections.SelectedItem = HotkeySection;
                ScreenshotHotkeyBox.BringIntoView();
            }
            SetStatus(hotkeyError ?? "快捷键注册失败。", error: true);
            return;
        }

        _host.Settings.GlobalSystemPrompt = TranslationPromptBox.Text;
        _host.Settings.VoiceTrigger = (VoiceTrigger)Math.Max(0, VoiceTriggerBox.SelectedIndex);
        _host.Settings.VoiceTriggerConfirmed = true;
        _host.Settings.VoicePolish = PolishBox.IsChecked == true;
        _host.Settings.VoicePolishStrength = (PolishStrength)Math.Max(0, PolishLevelBox.SelectedIndex);
        _host.Settings.UsePointedImages = PointedBox.IsChecked == true;
        _host.Settings.UseCopiedImages = CopiedBox.IsChecked == true;
        FirstRunHint.Visibility = Visibility.Collapsed;
        _host.Settings.VoiceAskAutoSend = AutoSendBox.IsChecked == true;
        _host.Settings.KeepDictationHistory = KeepDictationsBox.IsChecked == true;
        _host.Settings.VoiceTerms = string.Join(Environment.NewLine, terms);
        _host.Settings.ChatSystemPrompt = ChatPromptBox.Text;
        _host.Settings.VoiceLanguage =
            (VoiceLanguageBox.SelectedItem as VoiceLanguageInfo)?.CultureName ?? "";
        _host.Settings.VoiceRecognitionEngine =
            (VoiceRecognitionEngineBox.SelectedItem as VoiceRecognitionEngineChoice)?.Value
            ?? VoiceRecognitionEngine.BuiltinHyASR;
        _host.Settings.TencentAsrAppId = TencentAsrAppIdBox.Text.Trim();
        _host.Settings.TencentAsrSecretId = TencentAsrSecretIdBox.Text.Trim();
        _host.Settings.TencentAsrSecretKey = TencentAsrSecretKeyBox.Password.Trim();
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

    private void LoadVoiceEngines()
    {
        VoiceRecognitionEngineBox.ItemsSource = UiChoices.VoiceRecognitionEngines;
        VoiceRecognitionEngineBox.SelectedItem = UiChoices.VoiceRecognitionEngines
            .FirstOrDefault(choice => choice.Value == _host.Settings.VoiceRecognitionEngine)
            ?? UiChoices.VoiceRecognitionEngines.First(choice =>
                choice.Value == VoiceRecognitionEngine.BuiltinHyASR);
        TencentAsrAppIdBox.Text = _host.Settings.TencentAsrAppId;
        TencentAsrSecretIdBox.Text = _host.Settings.TencentAsrSecretId;
        TencentAsrSecretKeyBox.Password = _host.Settings.TencentAsrSecretKey;
        UpdateVoiceEngineVisibility();
    }

    private void VoiceRecognitionEngineBox_SelectionChanged(
        object sender,
        SelectionChangedEventArgs e)
    {
        if (_loading)
        {
            return;
        }
        UpdateVoiceEngineVisibility();
    }

    private void UpdateVoiceEngineVisibility()
    {
        var engine = (VoiceRecognitionEngineBox.SelectedItem as VoiceRecognitionEngineChoice)?.Value
            ?? VoiceRecognitionEngine.BuiltinHyASR;
        TencentAsrCredentialsPanel.Visibility = engine == VoiceRecognitionEngine.TencentHyASR
            ? Visibility.Visible
            : Visibility.Collapsed;
        VoiceLanguagePanel.Visibility = engine.SendsAudioToCloud()
            ? Visibility.Collapsed
            : Visibility.Visible;
        VoiceRecognitionEngineHint.Text = engine switch
        {
            VoiceRecognitionEngine.System =>
                "使用 Windows 自带的桌面语音识别（System.Speech）。需要麦克风、Windows 语音识别语言包和系统麦克风权限。",
            VoiceRecognitionEngine.BuiltinHyASR =>
                "免配置：用安装 UUID 向 api.openvoice.top 换短时签名 URL，音频由本机直连腾讯云。内置技术词会作为热词。",
            VoiceRecognitionEngine.TencentHyASR =>
                "使用自己的腾讯云凭证；录音由本机直连腾讯云，不经过 api.openvoice.top。",
            _ => ""
        };
    }

    private async void RefreshUsage_Click(object sender, RoutedEventArgs e) => await LoadUsageAsync(null);

    private async void Redeem_Click(object sender, RoutedEventArgs e)
    {
        var code = CodeBox.Password.Trim();
        if (code.Length == 0) { PlanStatus.Text = "请先输入兑换码。"; CodeBox.Focus(); return; }
        CodeBox.Clear();
        await LoadUsageAsync(code);
    }

    private async Task LoadUsageAsync(string? code)
    {
        if (!UsageButton.IsEnabled) return;
        UsageButton.IsEnabled = RedeemButton.IsEnabled = false;
        PlanStatus.Text = code == null ? "正在刷新…" : "正在兑换，请勿重复提交。";
        try
        {
            using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            var id = _host.Settings.InstallId;
            var usage = code == null ? await _host.ApiClient.GetBuiltinUsageAsync(id, deadline.Token)
                : await _host.ApiClient.RedeemAsync(id, code, deadline.Token);
            if (usage == null) throw new InvalidOperationException("服务暂时不可用，请稍后重试。");
            PlanTitle.Text = usage.IsPro ? "KoK Pro" : "KoK 免费版";
            PlanPeriod.Text = usage.IsPro ? $"按月计量 · 有效至 {usage.ProUntil ?? "待确认"}" : $"每日额度 · {usage.Day}";
            ChatCredit.Text = BuiltinServiceUsage.Format(usage.TextBalance);
            AsrCredit.Text = BuiltinServiceUsage.Format(usage.SpeechBalance);
            PlanStatus.Text = code == null ? $"已于 {DateTime.Now:HH:mm} 更新" : "兑换成功，Pro 权益已生效。";
        }
        catch (ArgumentException error) { PlanStatus.Text = error.Message; }
        catch (InvalidOperationException error) { PlanStatus.Text = error.Message; }
        catch (Exception) { PlanStatus.Text = code == null ? "刷新失败，请检查网络后重试。" : "兑换结果待确认，请先刷新额度。"; }
        finally { UsageButton.IsEnabled = RedeemButton.IsEnabled = true; }
    }

    private void SetStatus(string text, bool error = false)
    {
        StatusText.Text = text;
        StatusText.Foreground = error
            ? (Brush)FindResource("KoKDangerBrush")
            : (Brush)FindResource("KoKInkSecondaryBrush");
    }
}
