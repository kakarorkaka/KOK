using Drawing = System.Drawing;
using Forms = System.Windows.Forms;
using KoK.Windows.Platform;

namespace KoK.Windows.Screenshots;

/// <summary>
/// Small no-activate instruction window for long screenshots. It prefers to
/// sit outside the captured region; WDA_EXCLUDEFROMCAPTURE is used as a second
/// line of defence when the region covers the screen.
/// </summary>
public sealed class LongScreenshotHudForm : Forms.Form
{
    private const uint WdaExcludeFromCapture = 0x00000011;
    private const int WsExNoActivate = 0x08000000;

    private readonly Drawing.Rectangle _selection;
    private readonly Forms.Label _progressLabel;
    private readonly Forms.Label _titleLabel;

    public event Action? FinishRequested;
    public event Action? CancelRequested;

    protected override bool ShowWithoutActivation => true;

    protected override Forms.CreateParams CreateParams
    {
        get
        {
            var values = base.CreateParams;
            values.ExStyle |= WsExNoActivate;
            return values;
        }
    }

    public LongScreenshotHudForm(Drawing.Rectangle selection)
    {
        _selection = selection;
        FormBorderStyle = Forms.FormBorderStyle.None;
        StartPosition = Forms.FormStartPosition.Manual;
        Size = new Drawing.Size(430, 92);
        BackColor = Drawing.Color.FromArgb(37, 40, 44);
        TopMost = true;
        ShowInTaskbar = false;
        MinimizeBox = false;
        MaximizeBox = false;
        ControlBox = false;
        Text = "KoK 长截图";
        Font = new Drawing.Font("Microsoft YaHei UI", 9f);
        SetStyle(Forms.ControlStyles.OptimizedDoubleBuffer, true);

        _titleLabel = new Forms.Label
        {
            Text = "长截图进行中",
            ForeColor = Drawing.Color.White,
            BackColor = Drawing.Color.Transparent,
            Font = new Drawing.Font("Microsoft YaHei UI", 10.5f, Drawing.FontStyle.Bold),
            Location = new Drawing.Point(14, 10),
            AutoSize = true
        };
        _progressLabel = new Forms.Label
        {
            Text = "已捕获首屏，向下滚动页面…",
            ForeColor = Drawing.Color.FromArgb(201, 208, 216),
            BackColor = Drawing.Color.Transparent,
            Font = new Drawing.Font("Microsoft YaHei UI", 8.5f),
            Location = new Drawing.Point(14, 36),
            Size = new Drawing.Size(402, 46)
        };
        var finish = new Forms.Button
        {
            Text = "完成",
            Location = new Drawing.Point(250, 9),
            Size = new Drawing.Size(76, 27),
            FlatStyle = Forms.FlatStyle.Flat,
            BackColor = Drawing.Color.FromArgb(43, 148, 86),
            ForeColor = Drawing.Color.White,
            UseVisualStyleBackColor = false,
            TabStop = false
        };
        finish.FlatAppearance.BorderSize = 0;
        finish.Click += (_, _) => FinishRequested?.Invoke();
        var cancel = new Forms.Button
        {
            Text = "取消",
            Location = new Drawing.Point(334, 9),
            Size = new Drawing.Size(76, 27),
            FlatStyle = Forms.FlatStyle.Flat,
            BackColor = Drawing.Color.FromArgb(66, 72, 80),
            ForeColor = Drawing.Color.White,
            UseVisualStyleBackColor = false,
            TabStop = false
        };
        cancel.FlatAppearance.BorderSize = 0;
        cancel.Click += (_, _) => CancelRequested?.Invoke();
        Controls.Add(_titleLabel);
        Controls.Add(_progressLabel);
        Controls.Add(finish);
        Controls.Add(cancel);
        PositionAdjacentToSelection();
    }

    public void UpdateProgress(int frames, int height, string? detail = null)
    {
        if (IsDisposed)
        {
            return;
        }
        var state = detail ?? "向下滚动页面，KoK 会自动拼接。";
        _progressLabel.Text =
            $"已拼接 {frames} 帧 · 高度 {height} px\n{state} Enter 完成 · Esc 取消";
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        NativeMethods.SetWindowDisplayAffinity(Handle, WdaExcludeFromCapture);
    }

    private void PositionAdjacentToSelection()
    {
        var workArea = Forms.Screen.FromRectangle(_selection).WorkingArea;
        var width = Width;
        var height = Height;
        const int gap = 12;
        var candidates = new[]
        {
            new Drawing.Point(_selection.Right + gap, _selection.Top),
            new Drawing.Point(_selection.Left - width - gap, _selection.Top),
            new Drawing.Point(_selection.Left, _selection.Bottom + gap),
            new Drawing.Point(_selection.Left, _selection.Top - height - gap)
        };
        foreach (var candidate in candidates)
        {
            var rectangle = new Drawing.Rectangle(candidate.X, candidate.Y, width, height);
            if (workArea.Contains(rectangle))
            {
                Location = candidate;
                return;
            }
        }
        Location = new Drawing.Point(
            Math.Max(workArea.Left, workArea.Right - width - 16),
            Math.Max(workArea.Top, workArea.Bottom - height - 16));
    }
}
