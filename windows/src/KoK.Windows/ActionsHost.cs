using KoK.Windows.Core;
using KoK.Windows.Platform;
using KoK.Windows.Views;

namespace KoK.Windows;

public sealed partial class AppHost
{
    internal UserActionStore Actions { get; }
    private ActionPaletteWindow? _palette;
    private ActionManagerWindow? _actionManager;
    private string[] MainKeys => [Settings.TranslateHotkey, Settings.AskHotkey, Settings.VoiceInputHotkey,
        Settings.VoiceAskHotkey, Settings.ScreenshotHotkey];

    private static bool BuildActionKeys(IEnumerable<UserAction> items, string menu, string[] primary,
        out Dictionary<HotkeyGesture, Guid> keys, out string? error)
    {
        keys = new();
        error = null;
        var reserved = primary.Select(s => HotkeyGesture.TryParse(s, out var k) ? k : null).ToHashSet();
        foreach (var (shortcut, id) in items.Where(a => a.Enabled).Select(a => (a.Shortcut, a.Id)).Prepend((menu, Guid.Empty)))
        {
            if (string.IsNullOrWhiteSpace(shortcut)) continue;
            if (!HotkeyGesture.TryParse(shortcut, out var key) || key == null || !ActionPolicy.Allowed(key))
            { error = $"快捷键无效或为常用组合：{shortcut}。请使用 Ctrl+Shift+字母等组合。"; return false; }
            if (reserved.Contains(key) || !keys.TryAdd(key, id))
            { error = $"快捷键重复：{key}"; return false; }
        }
        return true;
    }

    private Dictionary<HotkeyGesture, Guid> CurrentActionKeys()
    {
        if (BuildActionKeys(Actions.Items, Settings.ActionMenuHotkey, MainKeys, out var keys, out var error)) return keys;
        Tray.ShowError("请检查动作快捷键", error!);
        return new();
    }

    private void RefreshActionKeys()
    {
        if (!Hotkeys.SetActions(CurrentActionKeys(), out var error)) Tray.ShowError("请检查动作快捷键", error!);
        _palette?.RefreshActions();
    }

    internal void ManageActions()
    {
        if (_actionManager != null) { _actionManager.Activate(); return; }
        string? Validate(UserAction candidate)
        {
            var list = Actions.Items.Where(a => a.Id != candidate.Id).Append(candidate);
            BuildActionKeys(list, Settings.ActionMenuHotkey, MainKeys, out _, out var error);
            return error;
        }
        _actionManager = new ActionManagerWindow(Actions, Validate, RefreshActionKeys, OpenActionExample);
        _actionManager.Closed += (_, _) => _actionManager = null;
        _actionManager.Show();
    }

    internal void OpenActionExample() => OpenActions("这周的会议能不能改到星期五？如果时间不合适，请告诉我。谢谢！");

    private bool _readingSelection;
    internal async void OpenActionSelection(Guid id)
    {
        if (IsShuttingDown || VoiceController.Busy || Screenshots.Busy || _readingSelection) return;
        var action = Actions.Items.FirstOrDefault(a => a.Id == id && a.Enabled);
        if (id != Guid.Empty && action == null) return;
        _readingSelection = true;
        VerifiedSelection? selection;
        try { selection = await VerifiedSelection.CaptureAsync(); }
        finally { _readingSelection = false; }
        if (IsShuttingDown || VoiceController.Busy || Screenshots.Busy || (action != null && !Actions.Items.Contains(action))) return;
        OpenActions(selection?.Text ?? "", selection, selection == null ? null : action);
    }

    internal void OpenActions(string text, VerifiedSelection? selection = null, UserAction? run = null)
    {
        if (IsShuttingDown) return;
        if (_palette != null)
        {
            _palette.Activate();
            if (_palette.HasWork)
            {
                if (!string.IsNullOrEmpty(text)) Tray.ShowInfo("已有动作草稿或结果", "请先关闭当前动作窗口，再带入新内容。");
                return;
            }
            _palette.Close();
        }
        var window = new ActionPaletteWindow(this, text, selection);
        _palette = window;
        window.Closed += (_, _) => _palette = null;
        window.Show();
        window.Activate();
        if (run != null) _ = window.RunAsync(run);
    }
}
