using System.ComponentModel;
using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using KoK.Windows.Core;
using Microsoft.Win32;

namespace KoK.Windows.Views;

public partial class ActionManagerWindow : Window
{
    private const int MaxNameLength = 32;
    private const int MaxInstructionLength = 4000;
    private const long MaxImportBytes = 5L * 1024 * 1024;

    private readonly UserActionStore _store;
    private readonly Func<UserAction, string?> _validateShortcut;
    private readonly Action _changed;
    private readonly Action _openExample;

    private ContextMenu? _templateMenu;
    private EditorMode _mode = EditorMode.None;
    private Guid? _editingId;
    private UserAction? _snapshot;
    private string? _templateSourceName;
    private bool _loadingList;
    private bool _loadingEditor;
    private bool _initialized;

    private enum EditorMode
    {
        None,
        New,
        Template,
        Existing
    }

    public ActionManagerWindow(
        UserActionStore store,
        Func<UserAction, string?> validateShortcut,
        Action changed,
        Action openExample)
    {
        _store = store;
        _validateShortcut = validateShortcut;
        _changed = changed;
        _openExample = openExample;

        InitializeComponent();
        ShortcutRecorder.Attach(ShortcutBox);
        BuildTemplateMenu();
        _initialized = true;
        LoadInitialState();
    }

    // MARK: - 列表与编辑区装载

    private List<UserAction> OrderedItems()
    {
        return _store.Items.OrderByDescending(action => action.Pinned).ToList();
    }

    private UserAction? FindAction(Guid id)
    {
        return _store.Items.FirstOrDefault(action => action.Id == id);
    }

    private UserAction? FindListItem(Guid id)
    {
        return (ActionList.ItemsSource as IEnumerable<UserAction>)?
            .FirstOrDefault(action => action.Id == id);
    }

    private void LoadInitialState()
    {
        var first = OrderedItems().FirstOrDefault();
        if (first is not null)
        {
            ReloadList(first.Id);
            LoadEditor(first, EditorMode.Existing);
        }
        else
        {
            ReloadList(null);
            ShowNoSelection();
        }

        StatusText.Text = "更改会保存到本机；列表按置顶优先排列。";
    }

    private void ReloadList(Guid? selectId)
    {
        var items = OrderedItems();
        _loadingList = true;
        try
        {
            ActionList.ItemsSource = items;
            UserAction? selected = null;
            if (selectId.HasValue)
            {
                selected = items.FirstOrDefault(action => action.Id == selectId.Value);
            }

            ActionList.SelectedItem = selected;
            if (selected is not null)
            {
                ActionList.ScrollIntoView(selected);
            }
        }
        finally
        {
            _loadingList = false;
        }

        UpdateListSummary(items);
    }

    private void RefreshKeepEditorSelection()
    {
        ReloadList(_mode == EditorMode.Existing ? _editingId : null);
    }

    private void UpdateListSummary(IReadOnlyList<UserAction> items)
    {
        CountText.Text = $"{items.Count} 个动作 · {items.Count(action => action.Enabled)} 个已启用";
        EmptyListText.Visibility = items.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void SelectListAction(Guid id)
    {
        var item = FindListItem(id);
        if (item is null)
        {
            return;
        }

        _loadingList = true;
        try
        {
            ActionList.SelectedItem = item;
            ActionList.ScrollIntoView(item);
        }
        finally
        {
            _loadingList = false;
        }
    }

    private void RestoreListSelection()
    {
        var id = _mode == EditorMode.Existing ? _editingId : null;
        _loadingList = true;
        try
        {
            ActionList.SelectedItem = id.HasValue ? FindListItem(id.Value) : null;
        }
        finally
        {
            _loadingList = false;
        }
    }

    private void ClearListSelection()
    {
        _loadingList = true;
        try
        {
            ActionList.SelectedItem = null;
        }
        finally
        {
            _loadingList = false;
        }
    }

    private void LoadEditor(UserAction action, EditorMode mode, string? templateSourceName = null)
    {
        _loadingEditor = true;
        try
        {
            _mode = mode;
            _editingId = mode == EditorMode.Existing ? action.Id : null;
            _snapshot = action;
            _templateSourceName = mode == EditorMode.Template ? templateSourceName : null;

            EmptyPanel.Visibility = Visibility.Collapsed;
            EditorPanel.Visibility = Visibility.Visible;

            NameBox.Text = action.Name ?? "";
            InstructionBox.Text = action.Instruction ?? "";
            ShortcutBox.Text = action.Shortcut ?? "";
            EnabledCheck.IsChecked = action.Enabled;
            PinnedCheck.IsChecked = action.Pinned;
            ReplaceCheck.IsChecked = action.AllowReplace;

            EditorTitleText.Text = mode switch
            {
                EditorMode.Existing => "编辑动作",
                EditorMode.New => "新建动作",
                EditorMode.Template => "从模板新增",
                _ => "动作"
            };
            EditorHintText.Text = mode switch
            {
                EditorMode.Existing => "修改后点「保存更改」；更改会保存到本机。",
                EditorMode.New => "填写名称、要求和选项后保存；新动作保存后才会出现在动作菜单中。",
                EditorMode.Template =>
                    $"已预填模板「{templateSourceName}」；请检查名称、要求、快捷键和写回选项后再保存。",
                _ => ""
            };

            DeleteButton.Visibility = mode == EditorMode.Existing
                ? Visibility.Visible
                : Visibility.Collapsed;
            SaveButton.IsEnabled = true;
            SaveButton.Content = mode == EditorMode.Existing ? "保存更改" : "添加动作";
            EditorErrorText.Text = "";

            UpdateCounters();
            EditorScroll.ScrollToTop();
        }
        finally
        {
            _loadingEditor = false;
        }

        UpdateDirtyIndicator();
    }

    private void ShowNoSelection()
    {
        _loadingEditor = true;
        try
        {
            _mode = EditorMode.None;
            _editingId = null;
            _snapshot = null;
            _templateSourceName = null;

            EditorPanel.Visibility = Visibility.Collapsed;
            EmptyPanel.Visibility = Visibility.Visible;
            EditorErrorText.Text = "";

            var empty = _store.Items.Count == 0;
            EmptyTitleText.Text = empty ? "还没有动作" : "选择一个动作";
            EmptyBodyText.Text = empty
                ? "新建动作，或从模板开始。保存后才会出现在动作菜单中。"
                : "从左侧选择要编辑的动作，也可以新建动作或从模板新增。";

            SaveButton.IsEnabled = false;
            DeleteButton.Visibility = Visibility.Collapsed;
            RestoreButton.IsEnabled = false;
            DirtyText.Text = "";
        }
        finally
        {
            _loadingEditor = false;
        }
    }

    // MARK: - 表单状态

    private bool IsEditorDirty()
    {
        if (_snapshot is null || _mode == EditorMode.None)
        {
            return false;
        }

        return !string.Equals(NameBox.Text, _snapshot.Name, StringComparison.Ordinal)
            || !string.Equals(InstructionBox.Text, _snapshot.Instruction, StringComparison.Ordinal)
            || !string.Equals(ShortcutBox.Text, _snapshot.Shortcut ?? "", StringComparison.Ordinal)
            || (EnabledCheck.IsChecked == true) != _snapshot.Enabled
            || (PinnedCheck.IsChecked == true) != _snapshot.Pinned
            || (ReplaceCheck.IsChecked == true) != _snapshot.AllowReplace;
    }

    private void UpdateDirtyIndicator()
    {
        if (!_initialized || _loadingEditor)
        {
            return;
        }

        if (_snapshot is null || _mode == EditorMode.None)
        {
            DirtyText.Text = "";
            return;
        }

        var dirty = IsEditorDirty();
        DirtyText.Text = dirty
            ? "有未保存的修改"
            : _mode switch
            {
                EditorMode.Existing => "已保存到本机",
                EditorMode.New => "新动作尚未保存",
                EditorMode.Template => "模板尚未保存",
                _ => ""
            };
        SaveButton.IsEnabled = true;
        RestoreButton.IsEnabled = dirty;
    }

    private void UpdateCounters()
    {
        NameCountText.Text = $"{new System.Globalization.StringInfo(NameBox.Text).LengthInTextElements} / {MaxNameLength}";
        InstructionCountText.Text = $"{new System.Globalization.StringInfo(InstructionBox.Text).LengthInTextElements} / {MaxInstructionLength}";
    }

    private bool EditorHasUnsavedChangesFor(Guid id)
    {
        return _mode == EditorMode.Existing
            && _editingId == id
            && IsEditorDirty();
    }

    private void Form_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (!_initialized || _loadingEditor)
        {
            return;
        }

        UpdateCounters();
        UpdateDirtyIndicator();
    }

    private void Form_CheckedChanged(object sender, RoutedEventArgs e)
    {
        if (!_initialized || _loadingEditor)
        {
            return;
        }

        UpdateDirtyIndicator();
    }

    private void SetEditorError(string message)
    {
        EditorErrorText.Text = message;
    }

    // MARK: - 切换选择的保护

    /// <summary>离开当前编辑内容前调用。返回 false 表示用户取消，或保存失败。</summary>
    private bool ConfirmLeaveEditor()
    {
        if (_mode == EditorMode.None || !IsEditorDirty())
        {
            return true;
        }

        var result = MessageBox.Show(
            this,
            "当前动作有尚未保存的修改。\n\n是：保存后继续\n否：放弃修改并继续\n取消：继续编辑",
            "KoK · 动作管理",
            MessageBoxButton.YesNoCancel,
            MessageBoxImage.Question,
            MessageBoxResult.Cancel);
        return result switch
        {
            MessageBoxResult.Yes => TrySaveCurrent(),
            MessageBoxResult.No => true,
            _ => false
        };
    }

    // MARK: - 选择与按钮

    private void ActionList_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_loadingList || !_initialized)
        {
            return;
        }

        if (ActionList.SelectedItem is not UserAction target)
        {
            // 列表不允许停在“无选择”而右侧还显示旧动作（Ctrl+点击取消选择时恢复）。
            if (_mode == EditorMode.Existing)
            {
                RestoreListSelection();
            }
            return;
        }

        if (_mode == EditorMode.Existing && _editingId == target.Id)
        {
            return;
        }

        if (!ConfirmLeaveEditor())
        {
            RestoreListSelection();
            return;
        }

        var fresh = FindAction(target.Id);
        if (fresh is null)
        {
            RefreshKeepEditorSelection();
            StatusText.Text = "这个动作已不存在，请重新选择。";
            return;
        }

        LoadEditor(fresh, EditorMode.Existing);
        SelectListAction(fresh.Id);
    }

    private void NewButton_Click(object sender, RoutedEventArgs e)
    {
        if (!ConfirmLeaveEditor())
        {
            return;
        }

        var draft = new UserAction
        {
            Name = "",
            Instruction = "",
            Shortcut = "",
            Enabled = true,
            Pinned = false,
            AllowReplace = false
        };
        ClearListSelection();
        LoadEditor(draft, EditorMode.New);
        StatusText.Text = "正在新建动作；保存后才会生效。";
        NameBox.Focus();
    }

    private void TemplateButton_Click(object sender, RoutedEventArgs e)
    {
        if (_templateMenu is null || _templateMenu.Items.Count == 0)
        {
            return;
        }

        _templateMenu.PlacementTarget = TemplateButton;
        _templateMenu.Placement = PlacementMode.Bottom;
        _templateMenu.IsOpen = true;
    }

    private void BuildTemplateMenu()
    {
        var templates = UserActionStore.Templates;
        TemplateButton.IsEnabled = templates.Count > 0;
        if (templates.Count == 0)
        {
            return;
        }

        var menu = new ContextMenu();
        foreach (var template in templates)
        {
            var chosen = template;
            var item = new MenuItem
            {
                Header = (chosen.Name ?? "").Replace("_", "__")
            };
            item.Click += (_, _) => SelectTemplate(chosen);
            menu.Items.Add(item);
        }

        _templateMenu = menu;
        TemplateButton.ContextMenu = menu;
    }

    private void SelectTemplate(UserAction template)
    {
        if (!ConfirmLeaveEditor())
        {
            return;
        }

        var draft = template with
        {
            Id = Guid.NewGuid(),
            Name = AvailableActionName(template.Name)
        };
        ClearListSelection();
        LoadEditor(draft, EditorMode.Template, template.Name);
        StatusText.Text = $"已选择模板「{template.Name}」；请检查后保存。";
        NameBox.Focus();
        NameBox.CaretIndex = NameBox.Text.Length;
    }

    private string AvailableActionName(string? requested)
    {
        var baseName = (requested ?? "").Trim();
        if (baseName.Length == 0)
        {
            baseName = "新动作";
        }
        if (baseName.Length > MaxNameLength)
        {
            baseName = baseName[..MaxNameLength];
        }

        var taken = new HashSet<string>(
            _store.Items.Select(action => (action.Name ?? "").Trim()),
            StringComparer.OrdinalIgnoreCase);
        if (!taken.Contains(baseName))
        {
            return baseName;
        }

        for (var number = 2; ; number++)
        {
            var suffix = $"（{number}）";
            var prefixLength = Math.Max(0, MaxNameLength - suffix.Length);
            var prefix = baseName[..Math.Min(baseName.Length, prefixLength)];
            var candidate = prefix + suffix;
            if (!taken.Contains(candidate))
            {
                return candidate;
            }
        }
    }

    private void ClearShortcutButton_Click(object sender, RoutedEventArgs e)
    {
        ShortcutBox.Text = "";
        ShortcutBox.Focus();
        StatusText.Text = "已清除快捷键输入；保存后生效，之后只从动作菜单使用。";
    }

    private void RestoreButton_Click(object sender, RoutedEventArgs e)
    {
        if (_mode == EditorMode.None || _snapshot is null || !IsEditorDirty())
        {
            return;
        }

        if (_mode == EditorMode.Existing && _editingId is Guid id)
        {
            var current = FindAction(id) ?? _snapshot;
            LoadEditor(current, EditorMode.Existing);
            SelectListAction(current.Id);
            StatusText.Text = "已还原为上次保存的内容。";
            return;
        }

        var mode = _mode;
        LoadEditor(_snapshot, mode, _templateSourceName);
        StatusText.Text = mode == EditorMode.Template
            ? "已还原为模板内容。"
            : "已清空新建动作。";
    }

    private void SaveButton_Click(object sender, RoutedEventArgs e)
    {
        TrySaveCurrent();
    }

    private string? CheckShortcut(UserAction action)
    {
        var problem = _validateShortcut?.Invoke(action);
        if (problem is null)
        {
            return null;
        }

        return string.IsNullOrWhiteSpace(problem)
            ? "请更换一个可用的快捷键组合。"
            : problem.Trim();
    }

    private bool TrySaveCurrent()
    {
        EditorErrorText.Text = "";
        if (_mode == EditorMode.None || _snapshot is null)
        {
            return false;
        }

        var name = NameBox.Text.Trim();
        var instruction = InstructionBox.Text.Trim();
        var shortcut = ShortcutBox.Text.Trim();

        if (name.Length == 0)
        {
            SetEditorError("请填写动作名称。");
            NameBox.Focus();
            return false;
        }
        if (!ActionPolicy.Fits(name, MaxNameLength))
        {
            SetEditorError($"动作名称不能超过 {MaxNameLength} 个字符。");
            NameBox.Focus();
            return false;
        }
        if (instruction.Length == 0)
        {
            SetEditorError("请填写动作要求。");
            InstructionBox.Focus();
            return false;
        }
        if (!ActionPolicy.Fits(instruction, MaxInstructionLength))
        {
            SetEditorError($"动作要求不能超过 {MaxInstructionLength} 个字符。");
            InstructionBox.Focus();
            return false;
        }

        var candidate = _snapshot with
        {
            Name = name,
            Instruction = instruction,
            Shortcut = shortcut,
            Enabled = EnabledCheck.IsChecked == true,
            Pinned = PinnedCheck.IsChecked == true,
            AllowReplace = ReplaceCheck.IsChecked == true
        };

        try
        {
            if (shortcut.Length > 0)
            {
                var problem = CheckShortcut(candidate);
                if (problem is not null)
                {
                    SetEditorError($"快捷键不可用：{problem}");
                    ShortcutBox.Focus();
                    ShortcutBox.SelectAll();
                    return false;
                }
            }

            _store.Save(candidate);
        }
        catch (Exception ex)
        {
            SetEditorError($"无法保存动作：{ex.Message}");
            return false;
        }

        var wasNew = _mode == EditorMode.New;
        var wasTemplate = _mode == EditorMode.Template;

        _changed?.Invoke();

        var saved = FindAction(candidate.Id) ?? candidate;
        ReloadList(saved.Id);
        LoadEditor(saved, EditorMode.Existing);

        var displayName = string.IsNullOrWhiteSpace(saved.Name) ? name : saved.Name;
        StatusText.Text = wasNew
            ? $"已添加动作「{displayName}」。"
            : wasTemplate
                ? $"已从模板添加动作「{displayName}」。"
                : $"已保存动作「{displayName}」。";
        return true;
    }

    // MARK: - 列表快捷开关

    private void EnabledCheck_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not CheckBox check || check.DataContext is not UserAction row)
        {
            return;
        }

        var current = FindAction(row.Id);
        if (current is null)
        {
            RefreshKeepEditorSelection();
            StatusText.Text = "这个动作已不存在，请重新选择。";
            return;
        }

        if (EditorHasUnsavedChangesFor(current.Id))
        {
            RefreshKeepEditorSelection();
            StatusText.Text = "请先保存或还原右侧的修改，再切换启用状态。";
            return;
        }

        var enabled = check.IsChecked == true;
        if (current.Enabled == enabled)
        {
            return;
        }

        var candidate = current with { Enabled = enabled };
        try
        {
            if (enabled && !string.IsNullOrWhiteSpace(candidate.Shortcut))
            {
                var problem = CheckShortcut(candidate);
                if (problem is not null)
                {
                    RefreshKeepEditorSelection();
                    ShowMessage(
                        $"无法启用「{current.Name}」。\n\n{problem}",
                        "KoK · 无法启用动作",
                        MessageBoxImage.Warning);
                    return;
                }
            }

            _store.Save(candidate);
        }
        catch (Exception ex)
        {
            RefreshKeepEditorSelection();
            ShowMessage(
                $"无法启用或停用「{current.Name}」。\n\n{ex.Message}",
                "KoK · 无法更新动作",
                MessageBoxImage.Warning);
            return;
        }

        _changed?.Invoke();
        RefreshKeepEditorSelection();

        if (_mode == EditorMode.Existing && _editingId == current.Id)
        {
            var fresh = FindAction(current.Id) ?? candidate;
            LoadEditor(fresh, EditorMode.Existing);
        }

        StatusText.Text = enabled
            ? $"已启用「{current.Name}」。"
            : $"已停用「{current.Name}」。";
    }

    private void PinButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button button || button.DataContext is not UserAction row)
        {
            return;
        }

        var current = FindAction(row.Id);
        if (current is null)
        {
            RefreshKeepEditorSelection();
            StatusText.Text = "这个动作已不存在，请重新选择。";
            return;
        }

        if (EditorHasUnsavedChangesFor(current.Id))
        {
            RefreshKeepEditorSelection();
            StatusText.Text = "请先保存或还原右侧的修改，再切换置顶状态。";
            return;
        }

        var pinned = !current.Pinned;
        var candidate = current with { Pinned = pinned };
        try
        {
            _store.Save(candidate);
        }
        catch (Exception ex)
        {
            RefreshKeepEditorSelection();
            ShowMessage(
                $"无法更新「{current.Name}」的置顶状态。\n\n{ex.Message}",
                "KoK · 无法更新动作",
                MessageBoxImage.Warning);
            return;
        }

        _changed?.Invoke();
        RefreshKeepEditorSelection();

        if (_mode == EditorMode.Existing && _editingId == current.Id)
        {
            var fresh = FindAction(current.Id) ?? candidate;
            LoadEditor(fresh, EditorMode.Existing);
        }

        StatusText.Text = pinned
            ? $"已将「{current.Name}」置顶。"
            : $"已取消「{current.Name}」的置顶。";
    }

    // MARK: - 删除

    private void DeleteButton_Click(object sender, RoutedEventArgs e)
    {
        if (_mode != EditorMode.Existing || _editingId is not Guid id)
        {
            return;
        }

        var current = FindAction(id);
        if (current is null)
        {
            ReloadList(null);
            ShowNoSelection();
            StatusText.Text = "这个动作已不存在，请重新选择。";
            return;
        }

        var confirmation = MessageBox.Show(
            this,
            $"删除动作「{current.Name}」？\n\n删除后无法恢复，绑定在这个动作上的快捷键也会被移除。",
            "KoK · 删除动作确认",
            MessageBoxButton.YesNo,
            MessageBoxImage.Warning,
            MessageBoxResult.No);
        if (confirmation != MessageBoxResult.Yes)
        {
            return;
        }

        try
        {
            _store.Remove(id);
        }
        catch (Exception ex)
        {
            ShowMessage(
                $"无法删除动作「{current.Name}」。\n\n{ex.Message}",
                "KoK · 无法删除动作",
                MessageBoxImage.Warning);
            return;
        }

        _changed?.Invoke();

        var remaining = OrderedItems();
        if (remaining.Count > 0)
        {
            ReloadList(remaining[0].Id);
            LoadEditor(remaining[0], EditorMode.Existing);
        }
        else
        {
            ReloadList(null);
            ShowNoSelection();
        }

        StatusText.Text = $"已删除动作「{current.Name}」。";
    }

    // MARK: - JSON 导入、导出

    private void ImportButton_Click(object sender, RoutedEventArgs e)
    {
        var proceed = MessageBox.Show(
            this,
            "导入前请确认：\n\n• 只接受 .json 文件，大小不超过 5 MiB。\n• 导入的动作会设为停用，并移除快捷键；请核对名称、要求和写回选项后再逐项启用。\n• 启用并运行动作后，原文和要求会发送给当前提问服务，可能消耗额度。\n\n继续选择文件？",
            "KoK · 导入动作",
            MessageBoxButton.YesNo,
            MessageBoxImage.Warning,
            MessageBoxResult.No);
        if (proceed != MessageBoxResult.Yes)
        {
            return;
        }

        var dialog = new OpenFileDialog
        {
            Title = "导入动作",
            Filter = "动作 JSON 文件 (*.json)|*.json",
            DefaultExt = ".json",
            CheckFileExists = true,
            Multiselect = false,
            RestoreDirectory = true
        };
        if (dialog.ShowDialog(this) != true)
        {
            return;
        }

        var path = dialog.FileName;
        if (!string.Equals(Path.GetExtension(path), ".json", StringComparison.OrdinalIgnoreCase))
        {
            ShowMessage("请选择扩展名为 .json 的动作文件。", "KoK · 无法导入动作", MessageBoxImage.Warning);
            return;
        }

        try
        {
            var info = new FileInfo(path);
            if (info.Length > MaxImportBytes)
            {
                ShowMessage("导入文件不能超过 5 MiB。", "KoK · 无法导入动作", MessageBoxImage.Warning);
                return;
            }
        }
        catch (Exception ex)
        {
            ShowMessage($"无法检查文件：\n\n{ex.Message}", "KoK · 无法导入动作", MessageBoxImage.Warning);
            return;
        }

        string json;
        try
        {
            json = File.ReadAllText(path, new UTF8Encoding(false, true));
        }
        catch (Exception ex)
        {
            ShowMessage($"无法读取文件：\n\n{ex.Message}", "KoK · 无法导入动作", MessageBoxImage.Warning);
            return;
        }

        if (string.IsNullOrWhiteSpace(json))
        {
            ShowMessage("文件内容为空。", "KoK · 无法导入动作", MessageBoxImage.Warning);
            return;
        }

        int count;
        try
        {
            count = _store.Import(json);
        }
        catch (Exception ex)
        {
            ShowMessage($"无法导入动作：\n\n{ex.Message}", "KoK · 无法导入动作", MessageBoxImage.Warning);
            return;
        }

        _changed?.Invoke();

        if (_mode == EditorMode.None)
        {
            var items = OrderedItems();
            if (items.Count > 0)
            {
                ReloadList(items[0].Id);
                LoadEditor(items[0], EditorMode.Existing);
            }
            else
            {
                ReloadList(null);
            }
        }
        else if (_mode == EditorMode.Existing)
        {
            var editing = _editingId;
            ReloadList(editing);
            if (editing.HasValue && !IsEditorDirty())
            {
                var fresh = FindAction(editing.Value);
                if (fresh is not null)
                {
                    LoadEditor(fresh, EditorMode.Existing);
                }
            }
        }
        else
        {
            // 新建或模板草稿尚未保存时，不因导入而覆盖它。
            ReloadList(null);
        }

        if (count == 0)
        {
            StatusText.Text = "文件中没有可导入的动作。";
            ShowMessage("文件中没有可导入的动作。", "KoK · 导入完成", MessageBoxImage.Information);
            return;
        }

        StatusText.Text = $"已导入 {count} 个动作；已停用并移除快捷键，请核对后逐项启用。";
        ShowMessage(
            $"已导入 {count} 个动作。\n\n导入的动作已停用，快捷键已移除；请核对名称、要求、写回选项后再逐项启用。\n\n启用并运行后会外发原文和要求，可能消耗额度。",
            "KoK · 导入完成",
            MessageBoxImage.Information);
    }

    private void ExportButton_Click(object sender, RoutedEventArgs e)
    {
        string json;
        try
        {
            json = _store.Export();
        }
        catch (Exception ex)
        {
            ShowMessage($"无法导出动作：\n\n{ex.Message}", "KoK · 无法导出动作", MessageBoxImage.Warning);
            return;
        }

        var dialog = new SaveFileDialog
        {
            Title = "导出动作",
            Filter = "动作 JSON 文件 (*.json)|*.json",
            DefaultExt = ".json",
            AddExtension = true,
            OverwritePrompt = true,
            FileName = "KoK-动作.json",
            RestoreDirectory = true
        };
        if (dialog.ShowDialog(this) != true)
        {
            return;
        }

        var path = dialog.FileName;
        if (!string.Equals(Path.GetExtension(path), ".json", StringComparison.OrdinalIgnoreCase))
        {
            ShowMessage("导出文件必须使用 .json 扩展名。", "KoK · 无法导出动作", MessageBoxImage.Warning);
            return;
        }

        try
        {
            File.WriteAllText(path, json, new UTF8Encoding(false));
        }
        catch (Exception ex)
        {
            ShowMessage($"无法写入文件：\n\n{ex.Message}", "KoK · 无法导出动作", MessageBoxImage.Warning);
            return;
        }

        StatusText.Text = $"已导出到「{Path.GetFileName(path)}」。";
        ShowMessage(
            $"已导出到：\n{path}\n\n导出包含动作名称和要求，不含快捷键、使用记录或处理过的原文。分享前请检查内容。",
            "KoK · 导出完成",
            MessageBoxImage.Information);
    }

    // MARK: - 示例与窗口

    private void OpenExampleButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            _openExample?.Invoke();
        }
        catch (Exception ex)
        {
            ShowMessage($"无法打开示例：\n\n{ex.Message}", "KoK · 打开示例", MessageBoxImage.Warning);
            return;
        }

        StatusText.Text = "打开示例不会读取当前选区，也不会发送；只有选择动作后才会外发原文和要求。";
    }

    private void CloseButton_Click(object sender, RoutedEventArgs e)
    {
        Close();
    }

    private void Window_Closing(object? sender, CancelEventArgs e)
    {
        if (!IsEditorDirty())
        {
            return;
        }

        if (!ConfirmLeaveEditor())
        {
            e.Cancel = true;
        }
    }

    private void ShowMessage(string message, string caption, MessageBoxImage image)
    {
        MessageBox.Show(this, message, caption, MessageBoxButton.OK, image);
    }
}
