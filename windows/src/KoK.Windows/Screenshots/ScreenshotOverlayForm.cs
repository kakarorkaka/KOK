using Drawing = System.Drawing;
using Forms = System.Windows.Forms;

namespace KoK.Windows.Screenshots;

/// <summary>
/// Full-virtual-screen frozen screenshot overlay. It handles the region
/// selection, all six annotation tools, undo/redo and the screenshot actions.
/// The window is intentionally WinForms so mouse coordinates and GDI+ pixels
/// are the same physical pixels as the captured bitmap.
/// </summary>
public sealed class ScreenshotOverlayForm : Forms.Form
{
    private static readonly Drawing.Color BarBackground = Drawing.Color.FromArgb(31, 34, 38);
    private static readonly Drawing.Color BarButton = Drawing.Color.FromArgb(54, 59, 66);
    private static readonly Drawing.Color BarActive = Drawing.Color.FromArgb(47, 111, 235);
    private static readonly Drawing.Color ConfirmGreen = Drawing.Color.FromArgb(43, 148, 86);
    private static readonly Drawing.Color[] Palette =
    {
        Drawing.Color.FromArgb(0xFF, 0x3B, 0x30),
        Drawing.Color.FromArgb(0xFF, 0xD6, 0x0A),
        Drawing.Color.FromArgb(0x30, 0xD1, 0x58),
        Drawing.Color.FromArgb(0x0A, 0x84, 0xFF),
        Drawing.Color.White,
        Drawing.Color.FromArgb(0x11, 0x11, 0x11)
    };
    private static readonly float[] LineWidths = { 2, 4, 6 };

    private readonly Drawing.Bitmap _screenshot;
    private readonly Drawing.Rectangle _screenBounds;
    private readonly List<ScreenshotAnnotation> _annotations = [];
    private readonly Stack<List<ScreenshotAnnotation>> _undoStack = new();
    private readonly Stack<List<ScreenshotAnnotation>> _redoStack = new();
    private readonly Dictionary<ScreenshotTool, Forms.Button> _toolButtons = new();
    private readonly Dictionary<Drawing.Color, Forms.Button> _colorButtons = new();
    private readonly Dictionary<float, Forms.Button> _widthButtons = new();
    private readonly Forms.ToolTip _toolTip = new();
    private readonly Drawing.Font _uiFont = new("Microsoft YaHei UI", 9f);
    private Forms.FlowLayoutPanel? _toolsBar;
    private Forms.FlowLayoutPanel? _actionsBar;
    private Forms.Button? _undoButton;
    private Forms.Button? _redoButton;
    private Drawing.Rectangle _selection;
    private bool _hasSelection;
    private bool _draggingSelection;
    private bool _draggingAnnotation;
    private bool _finished;
    private Drawing.Point _dragStart;
    private Drawing.Point _dragCurrent;
    private List<Drawing.PointF>? _brushPoints;
    private ScreenshotTool _tool = ScreenshotTool.None;
    private Drawing.Color _ink = Palette[0];
    private float _lineWidth = 4;

    public ScreenshotOutcome? Outcome { get; private set; }

    public ScreenshotOverlayForm(Drawing.Bitmap screenshot, Drawing.Rectangle screenBounds)
    {
        _screenshot = screenshot;
        _screenBounds = screenBounds;

        AutoScaleMode = Forms.AutoScaleMode.None;
        FormBorderStyle = Forms.FormBorderStyle.None;
        StartPosition = Forms.FormStartPosition.Manual;
        Bounds = screenBounds;
        BackColor = Drawing.Color.Black;
        TopMost = true;
        ShowInTaskbar = false;
        MinimizeBox = false;
        MaximizeBox = false;
        ControlBox = false;
        KeyPreview = true;
        Cursor = Forms.Cursors.Cross;
        Font = _uiFont;
        Text = "KoK 截图";
        SetStyle(
            Forms.ControlStyles.UserPaint
            | Forms.ControlStyles.AllPaintingInWmPaint
            | Forms.ControlStyles.OptimizedDoubleBuffer
            | Forms.ControlStyles.Opaque,
            true);
        DoubleBuffered = true;

        BuildBars();
        MouseDown += Overlay_MouseDown;
        MouseMove += Overlay_MouseMove;
        MouseUp += Overlay_MouseUp;
        KeyDown += Overlay_KeyDown;
        Shown += (_, _) =>
        {
            Activate();
            Focus();
        };
    }

    private void BuildBars()
    {
        _toolsBar = new Forms.FlowLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = Forms.AutoSizeMode.GrowAndShrink,
            WrapContents = false,
            BackColor = BarBackground,
            Padding = new Forms.Padding(5, 4, 5, 4),
            Margin = Forms.Padding.Empty,
            Visible = false,
            TabStop = false
        };

        AddToolButton("矩形", ScreenshotTool.Rectangle);
        AddToolButton("椭圆", ScreenshotTool.Ellipse);
        AddToolButton("箭头", ScreenshotTool.Arrow);
        AddToolButton("画笔", ScreenshotTool.Brush);
        AddToolButton("马赛克", ScreenshotTool.Mosaic);
        AddToolButton("文字", ScreenshotTool.Text);
        AddSeparator(_toolsBar);

        foreach (var color in Palette)
        {
            var button = new Forms.Button
            {
                Width = 22,
                Height = 22,
                BackColor = color,
                FlatStyle = Forms.FlatStyle.Flat,
                Margin = new Forms.Padding(2, 4, 2, 4),
                TabStop = false,
                UseVisualStyleBackColor = false
            };
            button.FlatAppearance.BorderSize = 0;
            button.FlatAppearance.MouseOverBackColor = color;
            button.Click += (_, _) =>
            {
                _ink = color;
                UpdateToolFeedback();
                Invalidate();
            };
            _colorButtons[color] = button;
            _toolsBar.Controls.Add(button);
        }

        AddSeparator(_toolsBar);
        foreach (var width in LineWidths)
        {
            var value = width;
            var button = MakeBarButton($"{value:0}px", (_, _) =>
            {
                _lineWidth = value;
                UpdateToolFeedback();
                Invalidate();
            });
            button.Width = 42;
            button.AutoSize = false;
            _widthButtons[value] = button;
            _toolsBar.Controls.Add(button);
        }

        AddSeparator(_toolsBar);
        _undoButton = MakeBarButton("撤销", (_, _) => Undo());
        _redoButton = MakeBarButton("重做", (_, _) => Redo());
        _toolsBar.Controls.Add(_undoButton);
        _toolsBar.Controls.Add(_redoButton);

        _actionsBar = new Forms.FlowLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = Forms.AutoSizeMode.GrowAndShrink,
            WrapContents = false,
            BackColor = BarBackground,
            Padding = new Forms.Padding(5, 4, 5, 4),
            Margin = Forms.Padding.Empty,
            Visible = false,
            TabStop = false
        };
        _actionsBar.Controls.Add(MakeBarButton("翻译整页", (_, _) => CompleteAction(ScreenshotAction.OcrTranslate)));
        _actionsBar.Controls.Add(MakeBarButton("长截图", (_, _) => CompleteAction(ScreenshotAction.LongScreenshot)));
        _actionsBar.Controls.Add(MakeBarButton("保存 PNG", (_, _) => CompleteAction(ScreenshotAction.Save)));
        _actionsBar.Controls.Add(MakeBarButton("取消", (_, _) => CancelOverlay()));
        var confirm = MakeBarButton("✓ 复制到剪贴板", (_, _) => CompleteAction(ScreenshotAction.Copy), ConfirmGreen);
        confirm.Font = new Drawing.Font(_uiFont, Drawing.FontStyle.Bold);
        _actionsBar.Controls.Add(confirm);

        Controls.Add(_toolsBar);
        Controls.Add(_actionsBar);
        UpdateToolFeedback();
    }

    private void AddToolButton(string text, ScreenshotTool tool)
    {
        var button = MakeBarButton(text, (_, _) =>
        {
            _tool = tool;
            Cursor = tool == ScreenshotTool.Text ? Forms.Cursors.IBeam : Forms.Cursors.Cross;
            UpdateToolFeedback();
        });
        _toolButtons[tool] = button;
        _toolsBar!.Controls.Add(button);
    }

    private Forms.Button MakeBarButton(
        string text,
        EventHandler click,
        Drawing.Color? background = null)
    {
        var button = new Forms.Button
        {
            Text = text,
            AutoSize = true,
            AutoSizeMode = Forms.AutoSizeMode.GrowAndShrink,
            Height = 28,
            FlatStyle = Forms.FlatStyle.Flat,
            BackColor = background ?? BarButton,
            ForeColor = Drawing.Color.White,
            Margin = new Forms.Padding(2, 1, 2, 1),
            Padding = new Forms.Padding(3, 0, 3, 0),
            Font = _uiFont,
            TabStop = false,
            UseVisualStyleBackColor = false
        };
        button.FlatAppearance.BorderSize = 0;
        button.FlatAppearance.MouseOverBackColor = Drawing.Color.FromArgb(74, 82, 93);
        button.Click += click;
        return button;
    }

    private static void AddSeparator(Forms.FlowLayoutPanel bar)
    {
        bar.Controls.Add(new Forms.Panel
        {
            Width = 1,
            Height = 22,
            BackColor = Drawing.Color.FromArgb(74, 79, 86),
            Margin = new Forms.Padding(5, 4, 5, 4)
        });
    }

    private void UpdateToolFeedback()
    {
        foreach (var pair in _toolButtons)
        {
            pair.Value.BackColor = pair.Key == _tool ? BarActive : BarButton;
        }
        foreach (var pair in _colorButtons)
        {
            pair.Value.FlatAppearance.BorderSize = pair.Key == _ink ? 2 : 0;
            pair.Value.FlatAppearance.BorderColor = Drawing.Color.FromArgb(120, 180, 255);
        }
        foreach (var pair in _widthButtons)
        {
            pair.Value.BackColor = Math.Abs(pair.Key - _lineWidth) < 0.01 ? BarActive : BarButton;
        }
        if (_undoButton is not null) _undoButton.Enabled = _undoStack.Count > 0;
        if (_redoButton is not null) _redoButton.Enabled = _redoStack.Count > 0;
    }

    private void Overlay_KeyDown(object? sender, Forms.KeyEventArgs e)
    {
        if (e.KeyCode == Forms.Keys.Escape)
        {
            e.Handled = true;
            CancelOverlay();
            return;
        }
        if (e.KeyCode == Forms.Keys.Enter && _hasSelection && !_draggingAnnotation)
        {
            e.Handled = true;
            CompleteAction(ScreenshotAction.Copy);
            return;
        }
        if (e.Control && e.KeyCode == Forms.Keys.Z)
        {
            e.Handled = true;
            if (e.Shift) Redo(); else Undo();
        }
        else if (e.Control && e.KeyCode == Forms.Keys.Y)
        {
            e.Handled = true;
            Redo();
        }
    }

    private void Overlay_MouseDown(object? sender, Forms.MouseEventArgs e)
    {
        if (e.Button != Forms.MouseButtons.Left || _finished)
        {
            return;
        }
        var location = ClampToClient(e.Location);
        if (!_hasSelection || !_selection.Contains(location))
        {
            BeginSelection(location);
            return;
        }
        if (_tool == ScreenshotTool.None)
        {
            return;
        }
        if (_tool == ScreenshotTool.Text)
        {
            AddTextAt(location);
            return;
        }

        _draggingAnnotation = true;
        _dragStart = location;
        _dragCurrent = location;
        _brushPoints = _tool == ScreenshotTool.Brush
            ? new List<Drawing.PointF> { location }
            : null;
        Invalidate();
    }

    private void Overlay_MouseMove(object? sender, Forms.MouseEventArgs e)
    {
        if (_draggingSelection)
        {
            _dragCurrent = ClampToClient(e.Location);
            Invalidate();
            return;
        }
        if (!_draggingAnnotation)
        {
            return;
        }
        _dragCurrent = ClampToSelection(e.Location);
        if (_tool == ScreenshotTool.Brush && _brushPoints is not null)
        {
            var last = _brushPoints[^1];
            var point = (Drawing.PointF)_dragCurrent;
            if (MathF.Abs(point.X - last.X) + MathF.Abs(point.Y - last.Y) >= 1.5f)
            {
                _brushPoints.Add(point);
            }
        }
        Invalidate();
    }

    private void Overlay_MouseUp(object? sender, Forms.MouseEventArgs e)
    {
        if (e.Button != Forms.MouseButtons.Left)
        {
            return;
        }
        if (_draggingSelection)
        {
            _draggingSelection = false;
            _dragCurrent = ClampToClient(e.Location);
            var rectangle = Normalize(_dragStart, _dragCurrent);
            _selection = Drawing.Rectangle.Intersect(rectangle, ClientRectangle);
            _hasSelection = _selection.Width >= 8 && _selection.Height >= 8;
            if (_hasSelection)
            {
                ShowBars();
            }
            UpdateToolFeedback();
            Invalidate();
            return;
        }
        if (!_draggingAnnotation)
        {
            return;
        }
        _dragCurrent = ClampToSelection(e.Location);
        var draft = BuildDraft();
        _draggingAnnotation = false;
        FinalizeDraft(draft);
        _brushPoints = null;
        Invalidate();
    }

    private void BeginSelection(Drawing.Point location)
    {
        _hasSelection = false;
        _draggingSelection = true;
        _draggingAnnotation = false;
        _dragStart = location;
        _dragCurrent = location;
        _brushPoints = null;
        _tool = ScreenshotTool.None;
        Cursor = Forms.Cursors.Cross;
        _annotations.Clear();
        _undoStack.Clear();
        _redoStack.Clear();
        HideBars();
        UpdateToolFeedback();
        Invalidate();
    }

    private void ShowBars()
    {
        if (_toolsBar is null || _actionsBar is null)
        {
            return;
        }
        _toolsBar.Visible = true;
        _actionsBar.Visible = true;
        _toolsBar.PerformLayout();
        _actionsBar.PerformLayout();
        var totalHeight = _toolsBar.PreferredSize.Height + 4 + _actionsBar.PreferredSize.Height;
        var top = _selection.Bottom + 8;
        if (top + totalHeight > ClientSize.Height)
        {
            top = _selection.Top - 8 - totalHeight;
        }
        top = Math.Clamp(top, 0, Math.Max(0, ClientSize.Height - totalHeight));
        var width = Math.Max(_toolsBar.PreferredSize.Width, _actionsBar.PreferredSize.Width);
        var left = Math.Clamp(_selection.Left, 0, Math.Max(0, ClientSize.Width - width));
        _toolsBar.Location = new Drawing.Point(left, top);
        _actionsBar.Location = new Drawing.Point(left, top + _toolsBar.PreferredSize.Height + 4);
    }

    private void HideBars()
    {
        if (_toolsBar is not null) _toolsBar.Visible = false;
        if (_actionsBar is not null) _actionsBar.Visible = false;
    }

    private void AddTextAt(Drawing.Point location)
    {
        using var dialog = new ScreenshotTextEntryForm();
        if (dialog.ShowDialog(this) != Forms.DialogResult.OK)
        {
            Focus();
            return;
        }
        var text = dialog.Value.Trim();
        if (text.Length == 0)
        {
            Focus();
            return;
        }
        AddAnnotation(new ScreenshotAnnotation
        {
            Kind = ScreenshotTool.Text,
            Start = new Drawing.PointF(location.X, location.Y),
            Text = text,
            Ink = _ink,
            FontSize = 18
        });
        Focus();
    }

    private ScreenshotAnnotation? BuildDraft()
    {
        if (!_draggingAnnotation)
        {
            return null;
        }
        var rectangle = Normalize(_dragStart, _dragCurrent);
        return _tool switch
        {
            ScreenshotTool.Rectangle => new ScreenshotAnnotation
            {
                Kind = ScreenshotTool.Rectangle,
                Rect = rectangle,
                Ink = _ink,
                LineWidth = _lineWidth
            },
            ScreenshotTool.Ellipse => new ScreenshotAnnotation
            {
                Kind = ScreenshotTool.Ellipse,
                Rect = rectangle,
                Ink = _ink,
                LineWidth = _lineWidth
            },
            ScreenshotTool.Arrow => new ScreenshotAnnotation
            {
                Kind = ScreenshotTool.Arrow,
                Start = _dragStart,
                End = _dragCurrent,
                Ink = _ink,
                LineWidth = _lineWidth
            },
            ScreenshotTool.Brush when _brushPoints is { Count: >= 2 } => new ScreenshotAnnotation
            {
                Kind = ScreenshotTool.Brush,
                Points = _brushPoints.ToList(),
                Ink = _ink,
                LineWidth = _lineWidth
            },
            ScreenshotTool.Mosaic => new ScreenshotAnnotation
            {
                Kind = ScreenshotTool.Mosaic,
                Rect = rectangle
            },
            _ => null
        };
    }

    private void FinalizeDraft(ScreenshotAnnotation? draft)
    {
        if (draft is null)
        {
            return;
        }
        if (draft.Kind == ScreenshotTool.Arrow)
        {
            var dx = draft.End.X - draft.Start.X;
            var dy = draft.End.Y - draft.Start.Y;
            if (dx * dx + dy * dy < 16)
            {
                return;
            }
        }
        else if (draft.Kind == ScreenshotTool.Brush)
        {
            if (draft.Points.Count < 2) return;
        }
        else if (draft.Rect.Width < 3 && draft.Rect.Height < 3)
        {
            return;
        }
        AddAnnotation(draft);
    }

    private void AddAnnotation(ScreenshotAnnotation annotation)
    {
        _undoStack.Push(new List<ScreenshotAnnotation>(_annotations));
        _annotations.Add(annotation);
        _redoStack.Clear();
        UpdateToolFeedback();
        Invalidate();
    }

    private void Undo()
    {
        if (_undoStack.Count == 0)
        {
            return;
        }
        _redoStack.Push(new List<ScreenshotAnnotation>(_annotations));
        _annotations.Clear();
        _annotations.AddRange(_undoStack.Pop());
        UpdateToolFeedback();
        Invalidate();
    }

    private void Redo()
    {
        if (_redoStack.Count == 0)
        {
            return;
        }
        _undoStack.Push(new List<ScreenshotAnnotation>(_annotations));
        _annotations.Clear();
        _annotations.AddRange(_redoStack.Pop());
        UpdateToolFeedback();
        Invalidate();
    }

    protected override void OnPaintBackground(Forms.PaintEventArgs e)
    {
        // The screenshot is painted in OnPaint; avoid a solid flash underneath it.
    }

    protected override void OnPaint(Forms.PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.NearestNeighbor;
        graphics.PixelOffsetMode = System.Drawing.Drawing2D.PixelOffsetMode.Half;
        graphics.DrawImageUnscaled(_screenshot, 0, 0);

        var liveRectangle = _hasSelection
            ? _selection
            : _draggingSelection ? Normalize(_dragStart, _dragCurrent) : Drawing.Rectangle.Empty;
        if (liveRectangle.Width > 0 && liveRectangle.Height > 0)
        {
            using var region = new System.Drawing.Region(ClientRectangle);
            region.Exclude(liveRectangle);
            using var dim = new Drawing.SolidBrush(Drawing.Color.FromArgb(118, 0, 0, 0));
            graphics.FillRegion(dim, region);
        }
        else
        {
            using var dim = new Drawing.SolidBrush(Drawing.Color.FromArgb(118, 0, 0, 0));
            graphics.FillRectangle(dim, ClientRectangle);
        }

        if (_hasSelection)
        {
            graphics.SetClip(_selection);
            ScreenshotAnnotationRenderer.Render(graphics, _selection, _screenshot, _annotations);
            var draft = BuildDraft();
            if (draft is not null)
            {
                ScreenshotAnnotationRenderer.Render(graphics, _selection, _screenshot, new[] { draft });
            }
            graphics.ResetClip();

            using var border = new Drawing.Pen(Drawing.Color.FromArgb(0, 122, 255), 2);
            graphics.DrawRectangle(border, _selection.X, _selection.Y, _selection.Width - 1, _selection.Height - 1);
            DrawSizeLabel(graphics, _selection);
        }
        else
        {
            DrawHint(graphics, _draggingSelection
                ? "松开鼠标完成选区"
                : "拖动鼠标框选截图区域 · Esc 取消");
        }
    }

    private void DrawHint(Drawing.Graphics graphics, string text)
    {
        using var font = new Drawing.Font("Microsoft YaHei UI", 15f, Drawing.FontStyle.Regular);
        var size = graphics.MeasureString(text, font);
        var left = (ClientSize.Width - size.Width) / 2;
        var top = Math.Max(24, ClientSize.Height / 6);
        using var background = new Drawing.SolidBrush(Drawing.Color.FromArgb(200, 25, 28, 32));
        graphics.FillRectangle(background, left - 14, top - 8, size.Width + 28, size.Height + 16);
        graphics.DrawString(text, font, Drawing.Brushes.White, left, top);
    }

    private void DrawSizeLabel(Drawing.Graphics graphics, Drawing.Rectangle selection)
    {
        var text = $"{selection.Width} × {selection.Height}";
        using var font = new Drawing.Font("Microsoft YaHei UI", 10f, Drawing.FontStyle.Regular);
        var size = graphics.MeasureString(text, font);
        var left = Math.Clamp(selection.Left + 6, 0, Math.Max(0, ClientSize.Width - (int)size.Width - 8));
        var top = selection.Top + 6;
        using var background = new Drawing.SolidBrush(Drawing.Color.FromArgb(190, 25, 28, 32));
        graphics.FillRectangle(background, left - 4, top - 2, size.Width + 8, size.Height + 4);
        graphics.DrawString(text, font, Drawing.Brushes.White, left, top);
    }

    private void CancelOverlay()
    {
        if (_finished)
        {
            return;
        }
        _finished = true;
        Outcome = null;
        DialogResult = Forms.DialogResult.Cancel;
        Close();
    }

    private void CompleteAction(ScreenshotAction action)
    {
        if (_finished || !_hasSelection)
        {
            return;
        }
        try
        {
            Outcome = BuildOutcome(action);
            _finished = true;
            DialogResult = Forms.DialogResult.OK;
            Close();
        }
        catch (Exception error)
        {
            Forms.MessageBox.Show(this, error.Message, "KoK 截图", Forms.MessageBoxButtons.OK,
                Forms.MessageBoxIcon.Warning);
        }
    }

    private ScreenshotOutcome BuildOutcome(ScreenshotAction action)
    {
        var screenArea = new Drawing.Rectangle(
            _selection.X + _screenBounds.X,
            _selection.Y + _screenBounds.Y,
            _selection.Width,
            _selection.Height);
        Drawing.Bitmap? image = null;
        Drawing.Bitmap? baseImage = null;
        try
        {
            if (action is ScreenshotAction.Copy or ScreenshotAction.Save)
            {
                image = ScreenshotAnnotationRenderer.RenderCropped(_screenshot, _selection, _annotations);
            }
            else if (action == ScreenshotAction.OcrTranslate)
            {
                baseImage = ScreenshotAnnotationRenderer.RenderCropped(
                    _screenshot, _selection, Array.Empty<ScreenshotAnnotation>());
            }
            return new ScreenshotOutcome
            {
                Action = action,
                ScreenArea = screenArea,
                Image = image,
                BaseImage = baseImage
            };
        }
        catch
        {
            image?.Dispose();
            baseImage?.Dispose();
            throw;
        }
    }

    private Drawing.Point ClampToClient(Drawing.Point point)
    {
        return new Drawing.Point(
            Math.Clamp(point.X, 0, Math.Max(0, ClientSize.Width - 1)),
            Math.Clamp(point.Y, 0, Math.Max(0, ClientSize.Height - 1)));
    }

    private Drawing.Point ClampToSelection(Drawing.Point point)
    {
        return new Drawing.Point(
            Math.Clamp(point.X, _selection.Left, _selection.Right - 1),
            Math.Clamp(point.Y, _selection.Top, _selection.Bottom - 1));
    }

    private static Drawing.Rectangle Normalize(Drawing.Point start, Drawing.Point end)
    {
        return Drawing.Rectangle.FromLTRB(
            Math.Min(start.X, end.X),
            Math.Min(start.Y, end.Y),
            Math.Max(start.X, end.X),
            Math.Max(start.Y, end.Y));
    }

    protected override void OnFormClosed(Forms.FormClosedEventArgs e)
    {
        base.OnFormClosed(e);
        MouseDown -= Overlay_MouseDown;
        MouseMove -= Overlay_MouseMove;
        MouseUp -= Overlay_MouseUp;
        KeyDown -= Overlay_KeyDown;
        _toolTip.Dispose();
        _uiFont.Dispose();
        _screenshot.Dispose();
    }
}

/// <summary>Small one-line prompt used by the Text annotation tool.</summary>
public sealed class ScreenshotTextEntryForm : Forms.Form
{
    private readonly Forms.TextBox _textBox;

    public string Value => _textBox.Text;

    public ScreenshotTextEntryForm()
    {
        Text = "添加文字";
        FormBorderStyle = Forms.FormBorderStyle.FixedDialog;
        StartPosition = Forms.FormStartPosition.CenterScreen;
        MinimizeBox = false;
        MaximizeBox = false;
        ShowInTaskbar = false;
        TopMost = true;
        ClientSize = new Drawing.Size(380, 84);
        Font = new Drawing.Font("Microsoft YaHei UI", 9f);
        _textBox = new Forms.TextBox
        {
            Location = new Drawing.Point(12, 12),
            Width = 356,
            Font = new Drawing.Font("Microsoft YaHei UI", 11f)
        };
        var ok = new Forms.Button
        {
            Text = "确定",
            DialogResult = Forms.DialogResult.OK,
            Location = new Drawing.Point(208, 48),
            Width = 76
        };
        var cancel = new Forms.Button
        {
            Text = "取消",
            DialogResult = Forms.DialogResult.Cancel,
            Location = new Drawing.Point(292, 48),
            Width = 76
        };
        AcceptButton = ok;
        CancelButton = cancel;
        Controls.Add(_textBox);
        Controls.Add(ok);
        Controls.Add(cancel);
        Load += (_, _) =>
        {
            Activate();
            _textBox.Focus();
            _textBox.SelectAll();
        };
    }
}
