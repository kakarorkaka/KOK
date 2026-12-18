using System.Windows;
using KoK.Windows.Core;
using KoK.Windows.Services;

namespace KoK.Windows.Views;

public partial class HistoryWindow : Window
{
    private readonly AppHost _host;

    public HistoryWindow()
    {
        InitializeComponent();
        _host = AppHost.Current ?? throw new InvalidOperationException("AppHost is not initialized");
        _host.History.Changed += RefreshRecords;
        Closed += (_, _) => _host.History.Changed -= RefreshRecords;
        RefreshRecords();
    }

    public void RefreshRecords()
    {
        var records = _host.History.Records;
        RecordsList.ItemsSource = records;
        HeaderText.Text = records.Count == 0
            ? "最近翻译"
            : $"最近翻译 · {records.Count} 条";
        if (records.Count > 0 && RecordsList.SelectedIndex < 0)
        {
            RecordsList.SelectedIndex = 0;
        }
        if (records.Count == 0)
        {
            StatusText.Text = "还没有翻译记录。";
        }
    }

    private TranslationRecord? Selected => RecordsList.SelectedItem as TranslationRecord;

    private void CopyButton_Click(object sender, RoutedEventArgs e)
    {
        var record = Selected;
        if (record is null)
        {
            return;
        }
        StatusText.Text = ClipboardService.TrySetText(record.OutputText)
            ? "已复制所选译文"
            : "复制失败：剪贴板暂时被占用。";
    }

    private void DeleteButton_Click(object sender, RoutedEventArgs e)
    {
        var record = Selected;
        if (record is null)
        {
            return;
        }
        _host.History.Delete(record.Id);
        StatusText.Text = "已删除所选记录";
    }

    private void ClearButton_Click(object sender, RoutedEventArgs e)
    {
        if (_host.History.Records.Count == 0)
        {
            return;
        }
        var result = MessageBox.Show(this, "清空所有翻译记录？此操作不可撤销。", "KoK",
            MessageBoxButton.OKCancel, MessageBoxImage.Question);
        if (result == MessageBoxResult.OK)
        {
            _host.History.Clear();
            StatusText.Text = "已清空翻译记录";
        }
    }

    private void CloseButton_Click(object sender, RoutedEventArgs e) => Close();
}
