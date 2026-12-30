using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using KoK.Windows.Core;
using KoK.Windows.Services;
using KoK.Windows.Platform;

namespace KoK.Windows.Views;

public partial class TranslationWindow : Window
{
    private readonly AppHost _host;
    private readonly StringBuilder _stream = new();
    private CancellationTokenSource? _cts;
    private string _sourceText = "";
    private VerifiedSelection? _selection;
    private bool _truncated;
    private bool _busy;
    private bool _incomplete;
    private bool _syncing;

    public TranslationWindow()
    {
        InitializeComponent();
        _host = AppHost.Current ?? throw new InvalidOperationException("AppHost is not initialized");
        DirectionBox.ItemsSource = UiChoices.Directions;
        ReloadEngines();
        Closed += (_, _) => CancelCurrent();
    }

    internal void ShowManual()
    {
        CancelCurrent();
        _selection = null;
        _sourceText = "";
        SourceText.IsReadOnly = false;
        SourceText.Clear();
        ResultText.Clear();
        PasteButton.Visibility = Visibility.Visible;
        SetBusy(false);
        RetryButton.Content = "翻译";
        RetryButton.IsEnabled = true;
        SetStatus("输入原文后回车，或粘贴并翻译。");
        Show();
        WindowState = WindowState.Normal;
        Activate();
        SourceText.Focus();
    }

    private void Manual(string text)
    {
        if (string.IsNullOrWhiteSpace(text)) { SetStatus("请先输入或复制文字。"); return; }
        if (!ActionPolicy.Fits(text, 20000)) { SetStatus("超过 20,000 字，请分段翻译。"); return; }
        ShowForText(text, false, null);
    }

    private void Paste_Click(object sender, RoutedEventArgs e) => Manual(ClipboardService.TryGetText() ?? "");
    private void Source_KeyDown(object sender, KeyEventArgs e)
    {
        if (!SourceText.IsReadOnly && e.Key == Key.Enter && Keyboard.Modifiers == ModifierKeys.None)
        { e.Handled = true; Manual(SourceText.Text); }
    }
    private void Actions_Click(object sender, RoutedEventArgs e) => _host.OpenActions(ResultText.Text);
    private void Ask_Click(object sender, RoutedEventArgs e) => _host.OpenAsk($"原文：{_sourceText}\n译文：{ResultText.Text}");

    internal void ShowForText(string text, bool truncated, VerifiedSelection? selection)
    {
        PasteButton.Visibility = Visibility.Collapsed;
        SourceText.IsReadOnly = true;
        RetryButton.Content = "重译";
        _sourceText = text;
        _truncated = truncated;
        _selection = selection;
        SourceText.Text = text;
        SourceText.ScrollToHome();
        if (!IsVisible)
        {
            Show();
        }
        if (WindowState == WindowState.Minimized)
        {
            WindowState = WindowState.Normal;
        }
        Activate();
        _ = BeginTranslationAsync();
    }

    public void ReloadEngines()
    {
        _syncing = true;
        try
        {
            var engines = UiChoices.BuildEngines(_host.SettingsStore, chatOnly: false);
            EngineBox.ItemsSource = engines;
            EngineBox.SelectedItem = engines.FirstOrDefault(choice => choice.Id == _host.Settings.SelectedEngineId)
                ?? engines.FirstOrDefault();
            DirectionBox.SelectedItem = UiChoices.Directions
                .FirstOrDefault(choice => choice.Value == _host.Settings.Direction);
        }
        finally
        {
            _syncing = false;
        }
        UpdateActionButtons();
    }

    private void CancelCurrent()
    {
        var previous = _cts;
        _cts = null;
        previous?.Cancel();
    }

    private async Task BeginTranslationAsync()
    {
        CancelCurrent();
        if (string.IsNullOrWhiteSpace(_sourceText))
        {
            return;
        }
        var engine = _host.SettingsStore.TranslationEngine;
        if (engine is null)
        {
            ResultText.Text = "";
            SetStatus("没有可用的翻译引擎，请打开设置添加。", error: true);
            SetBusy(false);
            return;
        }

        var cts = new CancellationTokenSource();
        _cts = cts;
        _incomplete = false;
        _stream.Clear();
        ResultText.Text = "";
        SetBusy(true);
        SetStatus("正在翻译…");

        try
        {
            await foreach (var chunk in _host.TranslationService.StreamAsync(
                               _sourceText,
                               _host.Settings.Direction,
                               engine,
                               _host.Settings.GlobalSystemPrompt,
                               cts.Token, requireCompletion: _selection?.CanReplace == true))
            {
                if (!ReferenceEquals(_cts, cts))
                {
                    return;
                }
                _stream.Append(chunk);
                ResultText.Text = _stream.ToString();
                ResultText.ScrollToEnd();
            }

            if (!ReferenceEquals(_cts, cts))
            {
                return;
            }
            var result = _stream.ToString().Trim();
            if (result.Length == 0)
            {
                throw KoKServiceException.EmptyResponse(engine.Name);
            }
            ResultText.Text = result;
            _incomplete = false;
            _host.RecordTranslation(_sourceText, result, engine.Name);
            SetStatus($"已完成 · {engine.Name}" + (_truncated ? " · 原文超过 2 万字，只取前 2 万字" : ""));
        }
        catch (OperationCanceledException)
        {
            // A newer request or window closure cancelled this one.
        }
        catch (KoKServiceException error)
        {
            if (ReferenceEquals(_cts, cts))
            {
                KeepPartialOrClear(error.Message);
            }
        }
        catch (Exception error)
        {
            if (ReferenceEquals(_cts, cts))
            {
                KeepPartialOrClear($"翻译失败：{error.Message}");
                AppLog.Error("translate: unexpected", error);
            }
        }
        finally
        {
            if (ReferenceEquals(_cts, cts))
            {
                _cts = null;
                SetBusy(false);
            }
            cts.Dispose();
        }
    }

    private void SetBusy(bool busy)
    {
        _busy = busy;
        EngineBox.IsEnabled = !busy;
        DirectionBox.IsEnabled = !busy;
        RetryButton.IsEnabled = !busy && !string.IsNullOrWhiteSpace(_sourceText);
        UpdateActionButtons();
    }

    private void UpdateActionButtons()
    {
        var canAct = !_busy && !string.IsNullOrWhiteSpace(ResultText.Text);
        CopyButton.IsEnabled = canAct;
        // 已流出的半截译文可以复制，但绝不能当作完整译文替换回原文。
        ActionsButton.IsEnabled = AskButton.IsEnabled = canAct && !_incomplete;
        ReplaceButton.IsEnabled = canAct && !_incomplete && !_truncated && _selection?.CanReplace == true;
        ReplaceButton.Visibility = ReplaceButton.IsEnabled ? Visibility.Visible : Visibility.Collapsed;
    }

    /// 流式中途失败时，已经显示过的内容不能突然蒸发；标成未完成，保住可复制部分。
    private void KeepPartialOrClear(string message)
    {
        if (_stream.Length > 0)
        {
            ResultText.Text = _stream.ToString();
            _incomplete = true;
            SetStatus($"{message} · 未完成，可复制已生成部分，或点重试。", error: true);
        }
        else
        {
            ResultText.Text = "";
            _incomplete = false;
            SetStatus(message, error: true);
        }
    }

    private void SetStatus(string text, bool error = false)
    {
        StatusText.Text = text;
        if (error)
        {
            StatusText.Foreground = (Brush)FindResource("KoKDangerBrush");
        }
        else
        {
            StatusText.Foreground = (Brush)FindResource("KoKInkSecondaryBrush");
        }
    }

    private void Header_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Left)
        {
            try
            {
                DragMove();
            }
            catch (InvalidOperationException)
            {
                // DragMove can throw if the mouse button was released first.
            }
        }
    }

    private void EngineBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_syncing)
        {
            return;
        }
        if (EngineBox.SelectedItem is EngineChoice choice)
        {
            _host.SettingsStore.SelectTranslationEngine(choice.Id);
        }
    }

    private void DirectionBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_syncing)
        {
            return;
        }
        if (DirectionBox.SelectedItem is DirectionChoice choice && _host.Settings.Direction != choice.Value)
        {
            _host.SettingsStore.SetDirection(choice.Value);
            SetStatus("方向已更改，点击重译后生效。");
        }
    }

    private void HistoryButton_Click(object sender, RoutedEventArgs e) => _host.OpenHistory();

    private void SettingsButton_Click(object sender, RoutedEventArgs e) => _host.OpenSettings();

    private void CloseButton_Click(object sender, RoutedEventArgs e) => Hide();

    private void Window_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            e.Handled = true;
            Hide();
        }
    }

    private async void RetryButton_Click(object sender, RoutedEventArgs e)
    {
        if (!SourceText.IsReadOnly) { Manual(SourceText.Text); return; }
        await BeginTranslationAsync();
    }

    private async void ReplaceButton_Click(object sender, RoutedEventArgs e)
    {
        if (_busy || string.IsNullOrWhiteSpace(ResultText.Text))
        {
            return;
        }
        var result = ResultText.Text;
        var origin = _selection;
        if (origin == null || _incomplete || _truncated) return;
        _selection = null;
        UpdateActionButtons();
        var source = _sourceText;
        var pasted = await origin.ReplaceAsync(source, result);
        if (_sourceText != source || _selection != null) return;
        if (pasted) Hide();
        else SetStatus("无法确认替换，请核对原处后手动复制。");
    }

    private void CopyButton_Click(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(ResultText.Text))
        {
            return;
        }
        if (ClipboardService.TrySetText(ResultText.Text))
        {
            SetStatus("已复制译文");
        }
        else
        {
            SetStatus("复制失败：剪贴板暂时被占用，请再试一次。", error: true);
        }
    }
}
