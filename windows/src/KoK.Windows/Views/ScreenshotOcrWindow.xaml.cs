using System.Text;
using System.Windows;
using System.Windows.Media;
using Drawing = System.Drawing;
using KoK.Windows.Core;
using KoK.Windows.Screenshots;
using KoK.Windows.Services;

namespace KoK.Windows.Views;

public partial class ScreenshotOcrWindow : Window
{
    private readonly AppHost _host;
    private readonly bool _autoRun;
    private Drawing.Bitmap? _image;
    private CancellationTokenSource? _cts;
    private int _runId;
    private bool _closed;

    public ScreenshotOcrWindow(Drawing.Bitmap image, bool autoRun = true)
    {
        InitializeComponent();
        _host = AppHost.Current ?? throw new InvalidOperationException("AppHost is not initialized");
        _image = image;
        _autoRun = autoRun;
        Closed += (_, _) =>
        {
            _closed = true;
            _cts?.Cancel();
            _image?.Dispose();
            _image = null;
        };
        Loaded += (_, _) =>
        {
            if (_autoRun)
            {
                BeginRun();
            }
        };
    }

    public void ReplaceImage(Drawing.Bitmap image)
    {
        _image?.Dispose();
        _image = image;
        if (WindowState == WindowState.Minimized)
        {
            WindowState = WindowState.Normal;
        }
        Activate();
        BeginRun();
    }

    private void BeginRun()
    {
        _cts?.Cancel();
        _cts?.Dispose();
        _cts = new CancellationTokenSource();
        var token = _cts.Token;
        var runId = ++_runId;
        SourceBox.Text = "";
        TranslationBox.Text = "";
        InfoText.Text = "";
        _ = RunAsync(token, runId);
    }

    private async Task RunAsync(CancellationToken token, int runId)
    {
        try
        {
            var engine = _host.SettingsStore.TranslationEngine;
            if (engine is null)
            {
                SetStatus("没有可用的翻译引擎，请先在设置里添加或选择一个引擎。", error: true);
                return;
            }
            if (_image is null)
            {
                return;
            }

            SetStatus("正在识别图片中的文字…");
            var source = (await WindowsOcrService.RecognizeAsync(_image, token)).Trim();
            if (token.IsCancellationRequested || runId != _runId || _closed)
            {
                return;
            }
            if (source.Length == 0)
            {
                throw new InvalidOperationException("没有识别到可翻译的文字，请重新选择更清晰、包含文字的区域。");
            }

            SourceBox.Text = source;
            var chunks = TextChunker.Chunks(source);
            SetStatus($"识别完成，正在翻译（共 {chunks.Count} 段）…");
            var translated = new List<string>();
            for (var index = 0; index < chunks.Count; index++)
            {
                token.ThrowIfCancellationRequested();
                if (runId != _runId || _closed)
                {
                    return;
                }
                SetStatus($"正在翻译 {index + 1}/{chunks.Count} · {engine.Name}");
                var buffer = new StringBuilder();
                await foreach (var piece in _host.TranslationService.StreamAsync(
                                   chunks[index],
                                   _host.Settings.Direction,
                                   engine,
                                   _host.Settings.GlobalSystemPrompt,
                                   token))
                {
                    if (token.IsCancellationRequested || runId != _runId || _closed)
                    {
                        return;
                    }
                    buffer.Append(piece);
                    TranslationBox.Text = string.Join("\n", translated.Append(buffer.ToString()));
                    TranslationBox.ScrollToEnd();
                }

                var result = buffer.ToString().Trim();
                if (result.Length == 0)
                {
                    throw KoKServiceException.EmptyResponse(engine.Name);
                }
                translated.Add(result);
                TranslationBox.Text = string.Join("\n", translated);
                TranslationBox.ScrollToEnd();
            }
            SetStatus($"翻译完成 · {engine.Name} · {chunks.Count} 段");
        }
        catch (OperationCanceledException)
        {
            // A replacement image or closing the window cancelled this run.
        }
        catch (KoKServiceException error)
        {
            if (!token.IsCancellationRequested && runId == _runId)
            {
                SetStatus(error.Message, error: true);
            }
        }
        catch (Exception error)
        {
            if (!token.IsCancellationRequested && runId == _runId && !_closed)
            {
                SetStatus($"图片文字翻译失败：{error.Message}", error: true);
            }
        }
    }

    private void SetStatus(string text, bool error = false)
    {
        StatusText.Text = text;
        StatusText.Foreground = error
            ? (Brush)FindResource("KoKDangerBrush")
            : (Brush)FindResource("KoKInkSecondaryBrush");
    }

    private void Actions_Click(object sender, RoutedEventArgs e)
    {
        if (!string.IsNullOrWhiteSpace(SourceBox.Text)) AppHost.Current?.OpenActions(SourceBox.Text);
    }

    private void CopySourceButton_Click(object sender, RoutedEventArgs e)
    {
        InfoText.Text = ClipboardService.TrySetText(SourceBox.Text)
            ? "已复制原文"
            : "复制原文失败：剪贴板暂时被占用。";
    }

    private void CopyTranslationButton_Click(object sender, RoutedEventArgs e)
    {
        InfoText.Text = ClipboardService.TrySetText(TranslationBox.Text)
            ? "已复制译文"
            : "复制译文失败：剪贴板暂时被占用。";
    }

    private void RetryButton_Click(object sender, RoutedEventArgs e) => BeginRun();

    private void CloseButton_Click(object sender, RoutedEventArgs e) => Close();
}
