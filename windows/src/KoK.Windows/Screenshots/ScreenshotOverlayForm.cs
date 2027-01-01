using Drawing = System.Drawing;
using Drawing2D = System.Drawing.Drawing2D;
using Forms = System.Windows.Forms;

namespace KoK.Windows.Screenshots;

/// <summary>
/// Full-virtual-screen frozen screenshot overlay. It handles the region
/// selection, all six annotation tools, undo/redo and the screenshot actions.
/// The window is intentionally WinForms so mouse coordinates and GDI+ pixels
/// are the same physical pixels as the captured bitmap. The floating toolbars
/// are painted directly by the overlay (not by child controls) so their
/// translucency, rounded corners and DPI scaling stay under our control; the
/// only child control is the inline text editor used by the Text tool.
/// </summary>
public sealed partial class ScreenshotOverlayForm : Forms.Form
{
    private const string UiFontFamily = "Microsoft YaHei UI";
    private const float UiFontSize = 12f;               // device px at 96 dpi
    private const float AnnotationFontSize = 18f;       // must match ScreenshotAnnotationRenderer
    private const float BarCornerRadius = 15f;
    private const float GroupCornerRadius = 10f;
    private const float ButtonHeight = 32f;
    private const float TextEditorMinWidth = 176f;
    private const float BarHitPadding = 4f;

    private const Forms.TextFormatFlags ButtonTextFlags =
        Forms.TextFormatFlags.Left
        | Forms.TextFormatFlags.VerticalCenter
        | Forms.TextFormatFlags.SingleLine
        | Forms.TextFormatFlags.NoPadding
        | Forms.TextFormatFlags.NoPrefix;

    private static readonly Drawing.Color Accent = Drawing.Color.FromArgb(47, 111, 235);
    private static readonly Drawing.Color TextPrimary = Drawing.Color.FromArgb(238, 242, 248);
    private static readonly Drawing.Color TextDisabled = Drawing.Color.FromArgb(92, 102, 116);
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

    private readonly bool _attachOnly;
    private readonly Drawing.Bitmap _screenshot;
    private readonly Drawing.Rectangle _screenBounds;
    private readonly List<ScreenshotAnnotation> _annotations = [];
    private readonly Stack<List<ScreenshotAnnotation>> _undoStack = new();
    private readonly Stack<List<ScreenshotAnnotation>> _redoStack = new();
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

    private BarLayout? _toolsLayout;
    private BarLayout? _actionsLayout;
    private bool _barsVisible;
    private BarItem? _hotItem;
    private Drawing.Point _lastMouse;

    private Drawing.Font? _barFont;
    private Drawing.Font? _confirmFont;
    private float _barFontScale;

    private InlineTextEditor? _editor;
    private Drawing.Point _editorAnchor;
    private bool _endingEditor;
    private bool _closing;

    public ScreenshotOutcome? Outcome { get; private set; }

    public ScreenshotOverlayForm(Drawing.Bitmap screenshot, Drawing.Rectangle screenBounds, bool attachOnly = false)
    {
        _attachOnly = attachOnly;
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
        Text = _attachOnly ? "KoK 框选补图" : "KoK 截图";
        SetStyle(
            Forms.ControlStyles.UserPaint
            | Forms.ControlStyles.AllPaintingInWmPaint
            | Forms.ControlStyles.OptimizedDoubleBuffer
            | Forms.ControlStyles.Opaque,
            true);
        DoubleBuffered = true;

        MouseDown += Overlay_MouseDown;
        MouseMove += Overlay_MouseMove;
        MouseUp += Overlay_MouseUp;
        MouseLeave += Overlay_MouseLeave;
        KeyDown += Overlay_KeyDown;
        Shown += (_, _) =>
        {
            Activate();
            Focus();
        };
    }

    // ---------------------------------------------------------------- DPI / layout

    private float UiScale
    {
        get
        {
            var dpi = IsHandleCreated && DeviceDpi > 0 ? DeviceDpi : 96;
            return Math.Clamp(dpi / 96f, 0.75f, 4f);
        }
    }

    private void EnsureBarFonts(float scale)
    {
        if (_barFont is not null && _confirmFont is not null && MathF.Abs(_barFontScale - scale) < 0.01f)
        {
            return;
        }
        _barFont?.Dispose();
        _confirmFont?.Dispose();
        _barFont = new Drawing.Font(UiFontFamily, UiFontSize * scale, Drawing.FontStyle.Regular, Drawing.GraphicsUnit.Pixel);
        _confirmFont = new Drawing.Font(UiFontFamily, UiFontSize * scale, Drawing.FontStyle.Bold, Drawing.GraphicsUnit.Pixel);
        _barFontScale = scale;
    }

    private static Drawing.SizeF MeasureUiText(string text, Drawing.Font font)
    {
        var measured = Forms.TextRenderer.MeasureText(
            text,
            font,
            new Drawing.Size(8192, 8192),
            Forms.TextFormatFlags.NoPadding | Forms.TextFormatFlags.SingleLine | Forms.TextFormatFlags.NoPrefix);
        return new Drawing.SizeF(measured.Width, measured.Height);
    }

    protected override void OnDpiChanged(Forms.DpiChangedEventArgs e)
    {
        base.OnDpiChanged(e);
        if (IsDisposed || Disposing) return;
        LayoutBars();
        LayoutInlineEditor();
        Invalidate();
    }

    protected override void OnClientSizeChanged(EventArgs e)
    {
        base.OnClientSizeChanged(e);
        if (IsDisposed || Disposing) return;
        if (_barsVisible || _editor is not null)
        {
            LayoutBars();
        }
        LayoutInlineEditor();
        Invalidate();
    }

    private void Overlay_KeyDown(object? sender, Forms.KeyEventArgs e)
    {
        if (_editor is not null)
        {
            // While typing, only the text-editor verbs belong to us. Everything
            // else (Ctrl+Z text undo, arrows, IME keys...) goes to the TextBox.
            if (e.KeyCode == Forms.Keys.Escape)
            {
                e.Handled = true;
                e.SuppressKeyPress = true;
                CancelInlineText();
            }
            else if (e.KeyCode == Forms.Keys.Enter && !e.Shift)
            {
                e.Handled = true;
                e.SuppressKeyPress = true;
                CommitInlineText();
            }
            return;
        }
        if (e.KeyCode == Forms.Keys.Escape)
        {
            e.Handled = true;
            CancelOverlay();
            return;
        }
        if (e.KeyCode == Forms.Keys.Enter && _hasSelection && !_draggingAnnotation)
        {
            e.Handled = true;
            CompleteAction(_attachOnly ? ScreenshotAction.Ask : ScreenshotAction.Copy);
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

    // ---------------------------------------------------------------- mouse

    private void Overlay_MouseDown(object? sender, Forms.MouseEventArgs e)
    {
        if (e.Button != Forms.MouseButtons.Left || _finished)
        {
            return;
        }
        if (_editor is not null)
        {
            CommitInlineText();
            if (_finished) return;
        }
        _lastMouse = e.Location;
        var location = ClampToClient(e.Location);
        if (_barsVisible)
        {
            var hit = HitTestBar(e.Location);
            if (hit is not null)
            {
                if (hit.Enabled)
                {
                    hit.Invoke?.Invoke();
                }
                return;
            }
            if (IsPointInBarChrome(e.Location))
            {
                // Swallow clicks on bar padding/shadow instead of starting a
                // new selection underneath the floating toolbar.
                return;
            }
        }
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
        _lastMouse = e.Location;
        RefreshHover();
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
                if (_attachOnly)
                {
                    CompleteAction(ScreenshotAction.Ask);
                    return;
                }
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

    // Exercises both mouse paths without submitting system input or touching the clipboard.
    internal void ExerciseDraftSelection(bool cancel)
    {
        Overlay_MouseDown(this, new Forms.MouseEventArgs(Forms.MouseButtons.Left, 1, 10, 10, 0));
        if (cancel) Overlay_KeyDown(this, new Forms.KeyEventArgs(Forms.Keys.Escape));
        else Overlay_MouseUp(this, new Forms.MouseEventArgs(Forms.MouseButtons.Left, 1, 76, 48, 0));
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
        _barsVisible = true;
        LayoutBars();
        Invalidate();
    }

    private void HideBars()
    {
        _barsVisible = false;
        _hotItem = null;
        Invalidate();
    }

    private void UpdateToolFeedback()
    {
        if (_toolsLayout is not null)
        {
            foreach (var item in _toolsLayout.Items)
            {
                if (item.Kind == BarItemKind.Undo) item.Enabled = _undoStack.Count > 0;
                else if (item.Kind == BarItemKind.Redo) item.Enabled = _redoStack.Count > 0;
            }
        }
        if (_hotItem is { Enabled: false })
        {
            _hotItem = null;
        }
        Invalidate();
    }

    // ---------------------------------------------------------------- inline text editor

    internal void ExerciseAnnotationUi()
    {
        var origin = PointToClient(Forms.Screen.PrimaryScreen!.Bounds.Location);
        _selection = new Drawing.Rectangle(origin.X + 20, origin.Y + 20, 320, 160);
        _hasSelection = true;
        ShowBars();
        Update();
        AddTextAt(new Drawing.Point(_selection.Left + 16, _selection.Top + 16));
        if (_editor is not { Visible: true })
            throw new InvalidOperationException("Screenshot text editor did not open");
        CancelInlineText();
    }

    private void AddTextAt(Drawing.Point location)
    {
        if (_editor is not null)
        {
            CommitInlineText();
            if (_finished || _editor is not null) return;
        }
        _editorAnchor = location;
        var ink = _ink;
        // Dark inks are unreadable on the dark editor surface; lighten those
        // only for the editing preview. The committed annotation keeps _ink.
        var previewColor = Luminance(ink) < 70f
            ? Drawing.Color.FromArgb(244, 246, 250)
            : ink;
        var s = UiScale;
        var editor = new InlineTextEditor(
            AnnotationFontSize,
            s,
            Drawing.Color.FromArgb(255, 21, 25, 31),
            previewColor,
            Accent,
            (int)MathF.Round(10f * s),
            (int)MathF.Round(6f * s));
        editor.CommitRequested += HandleEditorCommitRequested;
        editor.ContentChanged += LayoutInlineEditor;
        _editor = editor;
        Controls.Add(editor);
        editor.BringToFront();
        LayoutInlineEditor();
        editor.FocusText();
    }

    private void CommitInlineText()
    {
        var editor = _editor;
        if (editor is null || _endingEditor) return;
        if (_closing || _finished)
        {
            DisposeInlineEditor();
            return;
        }
        _endingEditor = true;
        var text = editor.TextContent.Trim();
        DisposeInlineEditor();
        _endingEditor = false;
        if (text.Length > 0)
        {
            AddAnnotation(new ScreenshotAnnotation
            {
                Kind = ScreenshotTool.Text,
                Start = new Drawing.PointF(_editorAnchor.X, _editorAnchor.Y),
                Text = text,
                Ink = _ink,
                FontSize = AnnotationFontSize
            });
        }
        Focus();
    }

    private void CancelInlineText()
    {
        if (_editor is null) return;
        _endingEditor = true;
        DisposeInlineEditor();
        _endingEditor = false;
        if (!_finished && !_closing)
        {
            Focus();
        }
    }

    private void HandleEditorCommitRequested()
    {
        if (_editor is null || _endingEditor || _closing || _finished || IsDisposed) return;
        CommitInlineText();
    }

    private void LayoutInlineEditor()
    {
        var editor = _editor;
        if (editor is null || IsDisposed || Disposing) return;
        var s = UiScale;
        var margin = MathF.Round(8f * s);
        var content = editor.MeasureTextContent();
        var minWidth = MathF.Round(TextEditorMinWidth * s);
        var clientWidthLimit = MathF.Max(minWidth, ClientSize.Width - margin * 2f);
        var selectionWidth = MathF.Max(minWidth, _selection.Width);
        var maxWidth = MathF.Max(minWidth, MathF.Min(clientWidthLimit, selectionWidth));
        var width = Math.Clamp(content.Width + editor.PaddingX * 2f + MathF.Round(16f * s), minWidth, maxWidth);
        var maxHeight = MathF.Max(MathF.Round(ButtonHeight * s), ClientSize.Height - margin * 2f);
        var height = Math.Min(content.Height + editor.PaddingY * 2f, maxHeight);

        var left = ClampAxis(
            _editorAnchor.X,
            _selection.Left,
            _selection.Right - width,
            margin,
            ClientSize.Width - margin - width);
        var top = ClampAxis(
            _editorAnchor.Y,
            _selection.Top,
            _selection.Bottom - height,
            margin,
            ClientSize.Height - margin - height);
        editor.SetBounds(
            (int)MathF.Round(left),
            (int)MathF.Round(top),
            (int)MathF.Round(width),
            (int)MathF.Round(height));
    }

    private static float ClampAxis(float preferred, float selectionMin, float selectionMax, float clientMin, float clientMax)
    {
        if (clientMax < clientMin) clientMax = clientMin;
        float min;
        float max;
        if (selectionMax < selectionMin)
        {
            // The editor is larger than the selection (or grew past it);
            // keep it fully inside the screen instead.
            min = clientMin;
            max = clientMax;
        }
        else
        {
            min = MathF.Max(selectionMin, clientMin);
            max = MathF.Min(selectionMax, clientMax);
            if (max < min)
            {
                min = clientMin;
                max = clientMax;
            }
        }
        return Math.Clamp(preferred, MathF.Min(min, max), MathF.Max(min, max));
    }

    private void DisposeInlineEditor()
    {
        var editor = _editor;
        if (editor is null) return;
        _editor = null;
        editor.CommitRequested -= HandleEditorCommitRequested;
        editor.ContentChanged -= LayoutInlineEditor;
        Controls.Remove(editor);
        editor.Dispose();
    }

    // ---------------------------------------------------------------- annotations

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
    }

    // ---------------------------------------------------------------- painting

    protected override void OnPaintBackground(Forms.PaintEventArgs e)
    {
        // The screenshot is painted in OnPaint; avoid a solid flash underneath it.
    }

    protected override void OnPaint(Forms.PaintEventArgs e)
    {
        var graphics = e.Graphics;
        graphics.InterpolationMode = Drawing2D.InterpolationMode.NearestNeighbor;
        graphics.PixelOffsetMode = Drawing2D.PixelOffsetMode.Half;
        graphics.DrawImageUnscaled(_screenshot, 0, 0);

        var liveRectangle = _hasSelection
            ? _selection
            : _draggingSelection ? Normalize(_dragStart, _dragCurrent) : Drawing.Rectangle.Empty;
        if (liveRectangle.Width > 0 && liveRectangle.Height > 0)
        {
            using var region = new Drawing.Region(ClientRectangle);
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
            DrawHint(graphics, _attachOnly
                ? (_draggingSelection ? "松开添加到草稿 · Esc 取消" : "拖动框选，松开添加到草稿 · Esc 取消")
                : (_draggingSelection ? "松开鼠标完成选区" : "拖动鼠标框选截图区域 · Esc 取消"));
        }

        if (_barsVisible)
        {
            DrawBars(graphics);
        }
    }

    private void DrawHint(Drawing.Graphics graphics, string text)
    {
        var s = UiScale;
        using var font = new Drawing.Font(UiFontFamily, 20f * s, Drawing.FontStyle.Regular, Drawing.GraphicsUnit.Pixel);
        var measured = MeasureUiText(text, font);
        var padX = 20f * s;
        var padY = 12f * s;
        var width = measured.Width + padX * 2f;
        var height = measured.Height + padY * 2f;
        var left = MathF.Max(12f * s, (ClientSize.Width - width) / 2f);
        var top = MathF.Max(24f * s, ClientSize.Height / 6f);
        var rect = new Drawing.RectangleF(left, top, width, height);
        var saved = graphics.Save();
        try
        {
            graphics.SmoothingMode = Drawing2D.SmoothingMode.AntiAlias;
            graphics.PixelOffsetMode = Drawing2D.PixelOffsetMode.Default;
            using var path = RoundedRect(rect, MathF.Min(height / 2f, 22f * s));
            using var background = new Drawing.SolidBrush(Drawing.Color.FromArgb(216, 24, 28, 34));
            using var border = new Drawing.Pen(Drawing.Color.FromArgb(44, 255, 255, 255), MathF.Max(1f, s));
            graphics.FillPath(background, path);
            graphics.DrawPath(border, path);
        }
        finally
        {
            graphics.Restore(saved);
        }
        Forms.TextRenderer.DrawText(
            graphics,
            text,
            font,
            Drawing.Rectangle.Round(rect),
            Drawing.Color.FromArgb(244, 247, 251),
            Forms.TextFormatFlags.HorizontalCenter
            | Forms.TextFormatFlags.VerticalCenter
            | Forms.TextFormatFlags.SingleLine
            | Forms.TextFormatFlags.NoPadding
            | Forms.TextFormatFlags.NoPrefix);
    }

    private void DrawSizeLabel(Drawing.Graphics graphics, Drawing.Rectangle selection)
    {
        var text = $"{selection.Width} × {selection.Height}";
        var s = UiScale;
        using var font = new Drawing.Font(UiFontFamily, 13f * s, Drawing.FontStyle.Regular, Drawing.GraphicsUnit.Pixel);
        var measured = MeasureUiText(text, font);
        var padX = 8f * s;
        var padY = 4f * s;
        var width = measured.Width + padX * 2f;
        var height = measured.Height + padY * 2f;
        var edge = 6f * s;
        var top = Math.Clamp(selection.Top + edge, edge, MathF.Max(edge, ClientSize.Height - height - edge));
        var left = Math.Clamp(selection.Left + edge, edge, MathF.Max(edge, ClientSize.Width - width - edge));
        var rect = new Drawing.RectangleF(left, top, width, height);
        var saved = graphics.Save();
        try
        {
            graphics.SmoothingMode = Drawing2D.SmoothingMode.AntiAlias;
            graphics.PixelOffsetMode = Drawing2D.PixelOffsetMode.Default;
            using var path = RoundedRect(rect, 7f * s);
            using var background = new Drawing.SolidBrush(Drawing.Color.FromArgb(208, 24, 28, 34));
            using var border = new Drawing.Pen(Drawing.Color.FromArgb(42, 255, 255, 255), MathF.Max(1f, s));
            graphics.FillPath(background, path);
            graphics.DrawPath(border, path);
        }
        finally
        {
            graphics.Restore(saved);
        }
        Forms.TextRenderer.DrawText(
            graphics,
            text,
            font,
            Drawing.Rectangle.Round(rect),
            Drawing.Color.FromArgb(240, 244, 250),
            Forms.TextFormatFlags.HorizontalCenter
            | Forms.TextFormatFlags.VerticalCenter
            | Forms.TextFormatFlags.SingleLine
            | Forms.TextFormatFlags.NoPadding
            | Forms.TextFormatFlags.NoPrefix);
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
        if (_editor is not null)
        {
            CommitInlineText();
            if (_finished) return;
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
            if (action is ScreenshotAction.Copy or ScreenshotAction.Save or ScreenshotAction.Ask)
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

    // ---------------------------------------------------------------- lifetime

    protected override void OnFormClosing(Forms.FormClosingEventArgs e)
    {
        _closing = true;
        base.OnFormClosing(e);
    }

    protected override void OnFormClosed(Forms.FormClosedEventArgs e)
    {
        MouseDown -= Overlay_MouseDown;
        MouseMove -= Overlay_MouseMove;
        MouseUp -= Overlay_MouseUp;
        MouseLeave -= Overlay_MouseLeave;
        KeyDown -= Overlay_KeyDown;
        DisposeInlineEditor();
        _barFont?.Dispose();
        _barFont = null;
        _confirmFont?.Dispose();
        _confirmFont = null;
        _screenshot.Dispose();
        base.OnFormClosed(e);
    }

    // ---------------------------------------------------------------- nested types

    private enum BarItemKind
    {
        Tool,
        Color,
        Width,
        Undo,
        Redo,
        Action,
        Confirm
    }

    private sealed class BarItem
    {
        public BarItemKind Kind;
        public Drawing.RectangleF Bounds;
        public ScreenshotTool Tool;
        public Drawing.Color Swatch;
        public float WidthValue;
        public string Label = string.Empty;
        public Action? Invoke;
        public bool Enabled = true;
    }

    private sealed class BarLayout
    {
        public float Width;
        public float Height;
        public Drawing.PointF Origin;
        public readonly List<BarItem> Items = new();
        public readonly List<Drawing.RectangleF> Groups = new();
    }

    /// <summary>
    /// Floating multi-line text box used by the Text tool. It sits on top of
    /// the frozen screenshot exactly where the text will be committed, keeps
    /// IME/paste/selection support of a real TextBox and commits on leave,
    /// Enter or a click outside; Esc cancels only the edit.
    /// </summary>
    private sealed class InlineTextEditor : Forms.Control
    {
        private readonly Forms.TextBox _textBox;
        private readonly Drawing.Font _font;
        private readonly Drawing.Color _background;
        private readonly Drawing.Color _border;
        private readonly float _scale;
        private readonly float _radius;

        public event Action? CommitRequested;
        public event Action? ContentChanged;

        public int PaddingX { get; }
        public int PaddingY { get; }
        public string TextContent => _textBox.Text;

        public InlineTextEditor(
            float fontSizePx,
            float scale,
            Drawing.Color background,
            Drawing.Color foreground,
            Drawing.Color border,
            int paddingX,
            int paddingY)
        {
            _background = background;
            _border = border;
            _scale = scale;
            PaddingX = paddingX;
            PaddingY = paddingY;
            _radius = MathF.Round(10f * scale);
            _font = new Drawing.Font(UiFontFamily, fontSizePx, Drawing.FontStyle.Bold, Drawing.GraphicsUnit.Pixel);
            SetStyle(
                Forms.ControlStyles.UserPaint
                | Forms.ControlStyles.AllPaintingInWmPaint
                | Forms.ControlStyles.OptimizedDoubleBuffer
                | Forms.ControlStyles.ResizeRedraw,
                true);
            SetStyle(Forms.ControlStyles.Selectable, false);
            BackColor = background;
            TabStop = false;
            _textBox = new Forms.TextBox
            {
                BorderStyle = Forms.BorderStyle.None,
                Multiline = true,
                WordWrap = false,
                AcceptsReturn = true,
                AcceptsTab = false,
                ScrollBars = Forms.ScrollBars.None,
                BackColor = background,
                ForeColor = foreground,
                Font = _font,
                Text = string.Empty,
                ShortcutsEnabled = true,
                TabStop = true
            };
            _textBox.TextChanged += (_, _) => ContentChanged?.Invoke();
            _textBox.Leave += (_, _) => CommitRequested?.Invoke();
            Controls.Add(_textBox);
        }

        public void FocusText()
        {
            _textBox.Select();
            _textBox.Focus();
            _textBox.SelectAll();
        }

        public Drawing.SizeF MeasureTextContent()
        {
            var text = _textBox.Text.Replace("\r", string.Empty);
            var lines = text.Split('\n');
            var width = 0f;
            foreach (var line in lines)
            {
                if (line.Length == 0) continue;
                width = MathF.Max(width, MeasureUiText(line, _font).Width);
            }
            var lineHeight = _font.GetHeight() + 2f;
            return new Drawing.SizeF(width, Math.Max(1, lines.Length) * lineHeight + 2f);
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            UpdateShape();
            LayoutChildren();
        }

        private void UpdateShape()
        {
            if (Width <= 0 || Height <= 0) return;
            var radius = MathF.Min(_radius, MathF.Min(Width, Height) / 2f);
            using var path = RoundedRect(new Drawing.RectangleF(0f, 0f, Width, Height), radius);
            Region = new Drawing.Region(path);
        }

        private void LayoutChildren()
        {
            if (_textBox is null) return;
            var width = Math.Max(16, Width - PaddingX * 2);
            var height = Math.Max(16, Height - PaddingY * 2);
            _textBox.SetBounds(PaddingX, PaddingY, width, height);
        }

        protected override void OnPaint(Forms.PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = Drawing2D.SmoothingMode.AntiAlias;
            var radius = MathF.Min(_radius, MathF.Min(Width, Height) / 2f);
            using var path = RoundedRect(new Drawing.RectangleF(0f, 0f, Width, Height), radius);
            using var fill = new Drawing.SolidBrush(_background);
            g.FillPath(fill, path);
            var inset = 1f * _scale;
            var innerRadius = MathF.Max(0f, radius - inset);
            using var inner = RoundedRect(
                new Drawing.RectangleF(inset, inset, MathF.Max(1f, Width - inset * 2f), MathF.Max(1f, Height - inset * 2f)),
                innerRadius);
            using var pen = new Drawing.Pen(_border, MathF.Max(1f, 1.5f * _scale));
            g.DrawPath(pen, inner);
        }

        protected override void Dispose(bool disposing)
        {
            base.Dispose(disposing);
            if (disposing)
            {
                _font.Dispose();
            }
        }
    }
}
