using Forms = System.Windows.Forms;
using Drawing = System.Drawing;

namespace KoK.Windows.Services;

/// <summary>System tray entrypoint for the single-instance WPF app.</summary>
public sealed class TrayIconManager : IDisposable
{
    private readonly AppHost _host;
    private Forms.NotifyIcon? _notifyIcon;
    private Drawing.Icon? _ownedIcon;

    public TrayIconManager(AppHost host)
    {
        _host = host;
    }

    public void Install()
    {
        if (_notifyIcon is not null)
        {
            return;
        }

        var menu = new Forms.ContextMenuStrip();
        var help = new Forms.ToolStripMenuItem { Enabled = false };
        menu.Opening += (_, _) =>
        {
            help.Text = _host.Settings.VoiceTriggerConfirmed && _host.Settings.VoiceTrigger != Core.VoiceTrigger.Disabled
                ? $"{Core.VoiceInteraction.KeyName(_host.Settings.VoiceTrigger)}  ·  点按听写，按住说要求" : "KoK 7  ·  AI where you work";
        };
        var actions = new Forms.ToolStripMenuItem("动作菜单…");
        actions.Click += (_, _) => _host.OpenActionSelection(Guid.Empty);
        var manage = new Forms.ToolStripMenuItem("管理动作…");
        manage.Click += (_, _) => _host.ManageActions();
        var translateItem = new Forms.ToolStripMenuItem("翻译选中文字");
        translateItem.Click += (_, _) => _ = _host.TriggerTranslateAsync();
        var askItem = new Forms.ToolStripMenuItem("打开提问");
        askItem.Click += (_, _) => _host.OpenAsk();
        var voiceInputItem = new Forms.ToolStripMenuItem("语音输入（切换）");
        voiceInputItem.Click += (_, _) => _host.VoiceController.ToggleInput();
        var voiceAskItem = new Forms.ToolStripMenuItem("语音提问（切换）");
        voiceAskItem.Click += (_, _) => _host.VoiceController.ToggleAsk();
        var settingsItem = new Forms.ToolStripMenuItem("设置");
        settingsItem.Click += (_, _) => _host.OpenSettings();
        var historyItem = new Forms.ToolStripMenuItem("翻译与听写历史");
        historyItem.Click += (_, _) => _host.OpenHistory();
        var exitItem = new Forms.ToolStripMenuItem("退出");
        exitItem.Click += (_, _) => _host.Shutdown();
        menu.Items.AddRange(new Forms.ToolStripItem[]
        {
            help, new Forms.ToolStripSeparator(), askItem, actions, translateItem,
            new Forms.ToolStripSeparator(), voiceInputItem, voiceAskItem,
            new Forms.ToolStripSeparator(), manage, historyItem, settingsItem,
            new Forms.ToolStripSeparator(), exitItem
        });

        _ownedIcon = Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath ?? "");
        _notifyIcon = new Forms.NotifyIcon
        {
            Icon = _ownedIcon ?? Drawing.SystemIcons.Application,
            Text = "KoK",
            ContextMenuStrip = menu,
            Visible = true
        };
        _notifyIcon.MouseClick += (_, args) =>
        {
            if (args.Button == Forms.MouseButtons.Left)
            {
                _host.OpenAsk();
            }
        };
    }

    public void ShowInfo(string title, string message)
    {
        try
        {
            _notifyIcon?.ShowBalloonTip(3500, title, message, Forms.ToolTipIcon.Info);
        }
        catch
        {
            // The tray could be unavailable in unusual Explorer states.
        }
    }

    public void ShowError(string title, string message)
    {
        try
        {
            _notifyIcon?.ShowBalloonTip(5000, title, message, Forms.ToolTipIcon.Warning);
        }
        catch
        {
            // ignore
        }
    }

    public void Dispose()
    {
        if (_notifyIcon is not null)
        {
            _notifyIcon.Visible = false;
            _notifyIcon.Dispose();
            _notifyIcon = null;
        }
        _ownedIcon?.Dispose();
        _ownedIcon = null;
    }
}
