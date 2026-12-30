using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using KoK.Windows.Core;
using KoK.Windows.Platform;
using KoK.Windows.Services;

namespace KoK.Windows.Views;

public partial class ActionPaletteWindow : Window
{
    private readonly AppHost _host;
    private VerifiedSelection? _origin;
    private CancellationTokenSource? _request;
    private UserAction? _completed;
    private bool _dictating, _closed, _writing;
    internal bool HasWork => _dictating || _writing || _request != null || SourceBox.Text.Length > 0 || Query.Text.Length > 0 || Output.Text.Length > 0;

    internal ActionPaletteWindow(AppHost host, string text, VerifiedSelection? origin)
    {
        _host = host;
        InitializeComponent();
        SourceBox.Text = text;
        _origin = origin;
        SourceBox.TextChanged += (_, _) => { _origin = null; Reset(); };
        Query.TextChanged += (_, _) => RefreshActions();
        Activated += (_, _) => RefreshActions();
        Loaded += (_, _) => (text.Length == 0 ? SourceBox : Query).Focus();
        Closed += (_, _) =>
        {
            _closed = true;
            _request?.Cancel();
            if (_dictating) _host.VoiceController.Cancel();
            _origin = null;
        };
        RefreshActions();
    }

    internal void RefreshActions()
    {
        var query = Query.Text.Trim();
        var items = _host.Actions.Search(query).Where(a => a.Enabled).ToList();
        if (query.Length > 0) items.Add(new UserAction { Id = Guid.Empty, Name = "执行：" + query, Instruction = query });
        Choices.ItemsSource = items;
        Choices.SelectedIndex = items.Count > 0 ? 0 : -1;
        var engine = _host.SettingsStore.ChatEngine;
        var speech = _host.Settings.VoiceRecognitionEngine.SendsAudioToCloud() ? "腾讯云" : "系统识别";
        Notice.Text = (engine == null ? "未配置提问服务。" : $"执行时将原文和要求发给 {engine.Name}，可能消耗额度。") + $"语音：{speech}，仅填入草稿。";
        Controls();
    }

    private bool Writable => _origin?.CanReplace == true && _completed is { AllowReplace: true } &&
        _host.Actions.Items.Any(a => a == _completed && a.Enabled && a.AllowReplace);

    private void Controls()
    {
        bool idle = !_writing && !_dictating && _request == null;
        SourceBox.IsReadOnly = Query.IsReadOnly = !idle;
        Choices.IsEnabled = Paste.IsEnabled = SpeakInstruction.IsEnabled = idle;
        Dictate.IsEnabled = idle || _dictating;
        Dictate.Content = _dictating ? "结束听写" : "说出原文";
        Save.IsEnabled = idle && !string.IsNullOrWhiteSpace(Query.Text);
        Stop.Visibility = _request != null ? Visibility.Visible : Visibility.Collapsed;
        Copy.IsEnabled = idle && _completed != null;
        Continue.IsEnabled = Copy.IsEnabled && ActionPolicy.Fits(Output.Text, 20000);
        Replace.Visibility = Copy.IsEnabled && Writable ? Visibility.Visible : Visibility.Collapsed;
    }

    private void Reset()
    {
        _completed = null;
        Output.Clear();
        Status.Text = "点选动作运行 · ↑ ↓ 选择 · Enter 执行";
        Controls();
    }

    internal async Task RunAsync(UserAction action)
    {
        if (_closed || _request != null || _dictating || _writing || !action.Enabled) return;
        if (action.Id != Guid.Empty && !_host.Actions.Items.Contains(action)) { RefreshActions(); return; }
        Reset();
        var engine = _host.SettingsStore.ChatEngine;
        if (engine == null) { Status.Text = "请先在设置中选择提问服务。"; return; }
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(90));
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(timeout.Token);
        _request = cts;
        Controls();
        try
        {
            var payload = ActionPolicy.Request(action.Instruction, _origin?.Text ?? SourceBox.Text);
            Status.Text = $"正在处理 · {engine.Name}";
            var stream = _host.ApiClient.StreamAsync(payload, engine, cts.Token, requireCompletion: true);
            var result = await ActionPolicy.RunAsync(stream, chunk => Output.AppendText(chunk), cts.Token);
            if (_closed || cts.IsCancellationRequested) return;
            Output.Text = result;
            _completed = action;
            Status.Text = $"已完成 · {engine.Name}";
            if (action.Id != Guid.Empty)
            {
                try { _host.Actions.MarkUsed(action.Id); }
                catch (Exception) { Status.Text = "已完成，未能更新最近使用记录。"; }
            }
        }
        catch (OperationCanceledException) { Status.Text = timeout.IsCancellationRequested ? "已超时，请缩短原文。" : "已停止，结果不完整。"; }
        catch (Exception ex) { Status.Text = ex is ArgumentException or InvalidDataException or KoKServiceException ? ex.Message : "处理失败，请检查服务或网络。"; }
        finally { _request = null; if (!_closed) RefreshActions(); }
    }

    private async void SelectAction(object sender, RoutedEventArgs e)
    {
        if (((Button)sender).DataContext is UserAction action) await RunAsync(action);
    }

    private void HandleKeys(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            e.Handled = true;
            if (_request != null) _request.Cancel();
            else if (_dictating) _host.VoiceController.Cancel();
            else if (!_writing) Close();
            return;
        }
        if (e.Key == Key.C && Keyboard.Modifiers == ModifierKeys.Control && Copy.IsEnabled &&
            Keyboard.FocusedElement is not TextBox { SelectionLength: > 0 })
        { e.Handled = true; CopyResult(sender, e); return; }
        if (!Choices.IsEnabled || (!Query.IsKeyboardFocused && !Choices.IsKeyboardFocusWithin) || Keyboard.Modifiers != ModifierKeys.None) return;
        if (e.Key is Key.Down or Key.Up && Choices.Items.Count > 0)
        {
            Choices.SelectedIndex = Math.Clamp(Choices.SelectedIndex + (e.Key == Key.Down ? 1 : -1), 0, Choices.Items.Count - 1);
            Choices.ScrollIntoView(Choices.SelectedItem);
            e.Handled = true;
        }
        if (e.Key == Key.Enter && Choices.SelectedItem is UserAction action) { e.Handled = true; _ = RunAsync(action); }
    }

    private void Speak(object sender, RoutedEventArgs e)
    {
        if (_dictating) { _host.VoiceController.FinishDraft(); return; }
        var target = sender == Dictate ? SourceBox : Query;
        _dictating = _host.VoiceController.BeginDraft(text =>
        {
            _dictating = false;
            if (_closed) return;
            if (text != null) target.AppendText(text);
            Controls();
            target.Focus();
            target.CaretIndex = target.Text.Length;
        });
        if (!_dictating) Status.Text = "语音忙碌或不可用，请检查麦克风设置。";
        Controls();
    }

    private void PasteText(object sender, RoutedEventArgs e)
    {
        var text = ClipboardService.TryGetText();
        if (string.IsNullOrWhiteSpace(text)) { Status.Text = "剪贴板中没有可用文字。"; return; }
        _origin = null;
        SourceBox.Text = text;
        Reset();
    }

    private void SaveAction(object sender, RoutedEventArgs e)
    {
        var instruction = Query.Text.Trim();
        var name = Microsoft.VisualBasic.Interaction.InputBox("给新动作取一个名字（最多 32 字）", "存为动作").Trim();
        if (name.Length == 0) return;
        try
        {
            _host.Actions.Save(new UserAction { Name = name, Instruction = instruction });
            Query.Clear();
            Status.Text = "已保存 · " + name;
        }
        catch (Exception ex) { Status.Text = ex.Message; }
    }

    private void ContinueResult(object sender, RoutedEventArgs e)
    {
        var text = Output.Text;
        _origin = null;
        SourceBox.Text = text;
        Reset();
        Query.Clear();
        Query.Focus();
    }

    private async void ReplaceResult(object sender, RoutedEventArgs e)
    {
        if (!Writable || _origin == null || _writing) return;
        var origin = _origin;
        _origin = null;
        _writing = true;
        Controls();
        var replaced = await origin.ReplaceAsync(origin.Text, Output.Text);
        _writing = false;
        if (_closed) return;
        if (replaced) Close();
        else { Status.Text = "无法确认替换，请核对原处后手动复制。"; Controls(); }
    }

    private void StopRun(object sender, RoutedEventArgs e) => _request?.Cancel();
    private void CopyResult(object sender, RoutedEventArgs e) => Status.Text = ClipboardService.TrySetText(Output.Text) ? "已复制" : "剪贴板忙，请再试一次。";
    private void Manage(object sender, RoutedEventArgs e) => _host.ManageActions();
    private void Settings(object sender, RoutedEventArgs e) => _host.OpenSettings();
}
