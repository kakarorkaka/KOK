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
        _host.Dictations.Changed += RefreshRecords;
        Closed += (_, _) => { _host.History.Changed -= RefreshRecords; _host.Dictations.Changed -= RefreshRecords; };
        SearchBox.TextChanged += (_, _) => RefreshRecords();
        Kind.SelectionChanged += (_, _) => RefreshRecords();
        RefreshRecords();
    }

    private ResultHistoryStore Store => Kind.SelectedIndex == 1 ? _host.Dictations : _host.History;
    private string Category => Kind.SelectedIndex == 1 ? "听写" : "翻译";

    public void RefreshRecords()
    {
        var records = Store.Search(SearchBox.Text);
        RecordsList.ItemsSource = records;
        HeaderText.Text = $"{records.Count} 条";
        StatusText.Text = "";
        if (records.Count > 0 && RecordsList.SelectedIndex < 0)
        {
            RecordsList.SelectedIndex = 0;
        }
        if (records.Count == 0)
        {
            StatusText.Text = !string.IsNullOrWhiteSpace(SearchBox.Text) ? "没有匹配记录。" :
                Kind.SelectedIndex == 1 && !_host.Settings.KeepDictationHistory ? "可在设置 → 快捷键开启听写记录。" : $"还没有{Category}记录。";
        }
    }

    private TranslationRecord? Selected => RecordsList.SelectedItem as TranslationRecord;

    private void Actions_Click(object sender, RoutedEventArgs e)
    {
        if (Selected is { } record) _host.OpenActions(record.OutputText);
    }

    private void CopyButton_Click(object sender, RoutedEventArgs e)
    {
        var record = Selected;
        if (record is null)
        {
            return;
        }
        StatusText.Text = ClipboardService.TrySetText(record.OutputText)
            ? "已复制所选文字"
            : "复制失败：剪贴板暂时被占用。";
    }

    private void DeleteButton_Click(object sender, RoutedEventArgs e)
    {
        var record = Selected;
        if (record is null)
        {
            return;
        }
        try { Store.Delete(record.Id); }
        catch (Exception) { StatusText.Text = "删除未保存，请检查文件权限。"; return; }
        StatusText.Text = "已删除所选记录";
    }

    private void ClearButton_Click(object sender, RoutedEventArgs e)
    {
        if (Store.Records.Count == 0)
        {
            return;
        }
        var result = MessageBox.Show(this, $"清空所有{Category}记录（包括搜索结果之外的记录）？此操作不可撤销。", "KoK",
            MessageBoxButton.OKCancel, MessageBoxImage.Question);
        if (result == MessageBoxResult.OK)
        {
            try { Store.Clear(); }
            catch (Exception) { StatusText.Text = "清空未保存，请检查文件权限。"; return; }
            StatusText.Text = $"已清空{Category}记录";
        }
    }

    private void CloseButton_Click(object sender, RoutedEventArgs e) => Close();
}
