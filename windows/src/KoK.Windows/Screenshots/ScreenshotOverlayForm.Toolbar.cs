using Drawing = System.Drawing;
using Forms = System.Windows.Forms;

namespace KoK.Windows.Screenshots;

public sealed partial class ScreenshotOverlayForm
{
    private void LayoutBars()
    {
        if (IsDisposed || Disposing) return;
        var s = UiScale;
        EnsureBarFonts(s);
        var margin = MathF.Round(8f * s);
        var gap = MathF.Round(8f * s);
        // A virtual desktop can include unreachable gaps between displays.
        var display = Forms.Screen.FromRectangle(RectangleToScreen(_selection));
        var screen = Drawing.Rectangle.Intersect(ClientRectangle, RectangleToClient(display.Bounds));
        if (screen.IsEmpty) screen = ClientRectangle;
        var available = MathF.Max(160f * s, screen.Width - margin * 2f);
        _toolsLayout = ComposeToolsBar(available, s);
        _actionsLayout = ComposeActionsBar(available, s);

        var totalHeight = _toolsLayout.Height + gap + _actionsLayout.Height;
        var barWidth = MathF.Max(_toolsLayout.Width, _actionsLayout.Width);
        var minTop = screen.Top + margin;
        var maxTop = screen.Bottom - margin - totalHeight;
        float left;
        float top;
        if (_hasSelection)
        {
            var below = _selection.Bottom + gap;
            var above = _selection.Top - gap - totalHeight;
            if (below <= maxTop)
            {
                top = below;
            }
            else if (above >= minTop)
            {
                top = above;
            }
            else
            {
                // Short screen: neither side has room. Overlap the selection on
                // the side that leaves more of it visible and stay on-screen.
                var spaceBelow = screen.Bottom - _selection.Bottom;
                var spaceAbove = _selection.Top - screen.Top;
                top = spaceBelow >= spaceAbove ? maxTop : minTop;
            }
            top = Math.Clamp(top, minTop, MathF.Max(minTop, maxTop));
            var maxLeft = MathF.Max(screen.Left + margin, screen.Right - margin - barWidth);
            left = Math.Clamp(_selection.Left, screen.Left + margin, maxLeft);
        }
        else
        {
            left = margin;
            top = margin;
        }
        left = MathF.Round(left);
        top = MathF.Round(top);
        _toolsLayout.Origin = new Drawing.PointF(left, top);
        _actionsLayout.Origin = new Drawing.PointF(left, top + _toolsLayout.Height + gap);
        _hotItem = null;
        if (_barsVisible && !_draggingSelection && !_draggingAnnotation && ClientRectangle.Contains(_lastMouse))
        {
            RefreshHover();
        }
    }

    private BarLayout ComposeToolsBar(float availableWidth, float s)
    {
        var barPad = MathF.Round(6f * s);
        var groupPad = MathF.Round(4f * s);
        var btnHeight = MathF.Round(ButtonHeight * s);
        var singleRowHeight = btnHeight + groupPad * 2f + barPad * 2f;

        var full = ComposeToolGroups(availableWidth, s, btnHeight, compact: false);
        if (full.Height <= singleRowHeight + 0.5f && full.Width <= availableWidth + 0.5f)
        {
            return full;
        }
        // Icon-only fallback keeps the bar a single compact row before we let
        // groups wrap onto additional rows.
        var compact = ComposeToolGroups(availableWidth, s, btnHeight, compact: true);
        if (compact.Height <= singleRowHeight + 0.5f && compact.Width <= availableWidth + 0.5f)
        {
            return compact;
        }
        return compact.Height <= full.Height ? compact : full;
    }

    private BarLayout ComposeToolGroups(float availableWidth, float s, float btnHeight, bool compact)
    {
        var barPad = MathF.Round(6f * s);
        var groupPad = MathF.Round(4f * s);
        var groupGap = MathF.Round(6f * s);
        var rowGap = MathF.Round(6f * s);
        var itemGap = MathF.Round(2f * s);
        var padH = MathF.Round(8f * s);
        var iconSize = MathF.Round(16f * s);
        var iconGap = MathF.Round(5f * s);
        var font = _barFont!;
        var toolLabels = new (ScreenshotTool Tool, string Label)[]
        {
            (ScreenshotTool.Rectangle, "矩形"),
            (ScreenshotTool.Ellipse, "椭圆"),
            (ScreenshotTool.Arrow, "箭头"),
            (ScreenshotTool.Brush, "画笔"),
            (ScreenshotTool.Mosaic, "马赛克"),
            (ScreenshotTool.Text, "文字")
        };

        var groups = new List<List<BarItem>>();

        var toolItems = new List<BarItem>();
        foreach (var entry in toolLabels)
        {
            var tool = entry.Tool;
            var label = entry.Label;
            var textWidth = compact ? 0f : MathF.Ceiling(MeasureUiText(label, font).Width);
            var width = compact ? btnHeight : MathF.Max(btnHeight, padH * 2f + iconSize + iconGap + textWidth);
            toolItems.Add(new BarItem
            {
                Kind = BarItemKind.Tool,
                Tool = tool,
                Label = label,
                Bounds = new Drawing.RectangleF(0f, 0f, width, btnHeight),
                Invoke = () => SelectTool(tool)
            });
        }
        groups.Add(toolItems);

        var colorItems = new List<BarItem>();
        var swatchWidth = MathF.Round(30f * s);
        foreach (var color in Palette)
        {
            var ink = color;
            colorItems.Add(new BarItem
            {
                Kind = BarItemKind.Color,
                Swatch = ink,
                Label = ColorLabel(ink),
                Bounds = new Drawing.RectangleF(0f, 0f, swatchWidth, btnHeight),
                Invoke = () => SelectInk(ink)
            });
        }
        groups.Add(colorItems);

        var widthItems = new List<BarItem>();
        var widthHit = MathF.Round(34f * s);
        foreach (var width in LineWidths)
        {
            var value = width;
            widthItems.Add(new BarItem
            {
                Kind = BarItemKind.Width,
                WidthValue = value,
                Label = $"{value:0} px",
                Bounds = new Drawing.RectangleF(0f, 0f, widthHit, btnHeight),
                Invoke = () => SelectLineWidth(value)
            });
        }
        groups.Add(widthItems);

        var historyItems = new List<BarItem>
        {
            new()
            {
                Kind = BarItemKind.Undo,
                Label = "撤销",
                Enabled = _undoStack.Count > 0,
                Bounds = new Drawing.RectangleF(0f, 0f, btnHeight, btnHeight),
                Invoke = Undo
            },
            new()
            {
                Kind = BarItemKind.Redo,
                Label = "重做",
                Enabled = _redoStack.Count > 0,
                Bounds = new Drawing.RectangleF(0f, 0f, btnHeight, btnHeight),
                Invoke = Redo
            }
        };
        groups.Add(historyItems);

        var contentMax = MathF.Max(btnHeight, availableWidth - barPad * 2f);
        var maxLine = MathF.Max(btnHeight, contentMax - groupPad * 2f);
        var layout = new BarLayout();
        var cursorX = 0f;
        var rowY = 0f;
        var rowHeight = 0f;
        var maxRowWidth = 0f;

        foreach (var groupItems in groups)
        {
            var positions = new List<Drawing.RectangleF>(groupItems.Count);
            var x = 0f;
            var y = 0f;
            var lineWidth = 0f;
            var groupWidth = 0f;
            foreach (var item in groupItems)
            {
                var width = item.Bounds.Width;
                if (x > 0f && x + width > maxLine)
                {
                    groupWidth = MathF.Max(groupWidth, lineWidth);
                    x = 0f;
                    y += btnHeight + itemGap;
                    lineWidth = 0f;
                }
                positions.Add(new Drawing.RectangleF(x, y, width, btnHeight));
                x += width + itemGap;
                lineWidth = x - itemGap;
            }
            groupWidth = MathF.Max(groupWidth, lineWidth);
            var outerWidth = groupWidth + groupPad * 2f;
            var outerHeight = y + btnHeight + groupPad * 2f;

            if (cursorX > 0f && cursorX + outerWidth > contentMax)
            {
                maxRowWidth = MathF.Max(maxRowWidth, cursorX - groupGap);
                cursorX = 0f;
                rowY += rowHeight + rowGap;
                rowHeight = 0f;
            }
            var groupX = barPad + cursorX;
            var groupY = barPad + rowY;
            layout.Groups.Add(new Drawing.RectangleF(groupX, groupY, outerWidth, outerHeight));
            for (var i = 0; i < groupItems.Count; i++)
            {
                var position = positions[i];
                groupItems[i].Bounds = new Drawing.RectangleF(
                    groupX + groupPad + position.X,
                    groupY + groupPad + position.Y,
                    position.Width,
                    position.Height);
                layout.Items.Add(groupItems[i]);
            }
            cursorX += outerWidth + groupGap;
            rowHeight = MathF.Max(rowHeight, outerHeight);
        }
        maxRowWidth = MathF.Max(maxRowWidth, cursorX - groupGap);
        layout.Width = maxRowWidth + barPad * 2f;
        layout.Height = rowY + rowHeight + barPad * 2f;
        return layout;
    }

    private BarLayout ComposeActionsBar(float availableWidth, float s)
    {
        var barPad = MathF.Round(6f * s);
        var itemGap = MathF.Round(4f * s);
        var rowGap = MathF.Round(4f * s);
        var btnHeight = MathF.Round(ButtonHeight * s);
        var padH = MathF.Round(11f * s);
        var contentMax = MathF.Max(btnHeight, availableWidth - barPad * 2f);
        var font = _barFont!;
        var bold = _confirmFont!;

        BarItem Secondary(string label, Action invoke)
        {
            var width = MathF.Max(btnHeight, MathF.Ceiling(MeasureUiText(label, font).Width + padH * 2f));
            return new BarItem
            {
                Kind = BarItemKind.Action,
                Label = label,
                Bounds = new Drawing.RectangleF(0f, 0f, width, btnHeight),
                Invoke = invoke
            };
        }

        var items = new List<BarItem>
        {
            Secondary("问 AI", () => CompleteAction(ScreenshotAction.Ask)),
            Secondary("翻译整页", () => CompleteAction(ScreenshotAction.OcrTranslate)),
            Secondary("长截图", () => CompleteAction(ScreenshotAction.LongScreenshot)),
            Secondary("保存 PNG", () => CompleteAction(ScreenshotAction.Save)),
            Secondary("取消", CancelOverlay)
        };
        var confirmPad = MathF.Round(14f * s);
        var confirmWidth = MathF.Ceiling(
            confirmPad * 2f + 14f * s + 5f * s + MeasureUiText("复制到剪贴板", bold).Width);
        items.Add(new BarItem
        {
            Kind = BarItemKind.Confirm,
            Label = "复制到剪贴板",
            Bounds = new Drawing.RectangleF(0f, 0f, confirmWidth, btnHeight),
            Invoke = () => CompleteAction(ScreenshotAction.Copy)
        });

        var layout = new BarLayout();
        var rowX = 0f;
        var rowY = 0f;
        var maxRowWidth = 0f;
        var currentRow = new List<BarItem>();

        void FlushRow()
        {
            if (currentRow.Count == 0) return;
            if (currentRow.Count == 1 && currentRow[0].Kind == BarItemKind.Confirm)
            {
                var confirm = currentRow[0];
                confirm.Bounds = new Drawing.RectangleF(
                    confirm.Bounds.X,
                    confirm.Bounds.Y,
                    MathF.Max(confirm.Bounds.Width, contentMax),
                    confirm.Bounds.Height);
            }
            var rowWidth = 0f;
            foreach (var rowItem in currentRow)
            {
                rowWidth = MathF.Max(rowWidth, rowItem.Bounds.X - barPad + rowItem.Bounds.Width);
                layout.Items.Add(rowItem);
            }
            maxRowWidth = MathF.Max(maxRowWidth, rowWidth);
            currentRow.Clear();
            rowY += btnHeight + rowGap;
            rowX = 0f;
        }

        foreach (var item in items)
        {
            var width = item.Bounds.Width;
            if (rowX > 0f && rowX + itemGap + width > contentMax)
            {
                FlushRow();
            }
            if (rowX > 0f) rowX += itemGap;
            item.Bounds = new Drawing.RectangleF(barPad + rowX, barPad + rowY, width, btnHeight);
            rowX += width;
            currentRow.Add(item);
        }
        FlushRow();
        layout.Width = maxRowWidth + barPad * 2f;
        layout.Height = rowY - rowGap + barPad * 2f;
        return layout;
    }

    // ---------------------------------------------------------------- bar input

    private void SelectTool(ScreenshotTool tool)
    {
        _tool = tool;
        Invalidate();
    }

    private void SelectInk(Drawing.Color ink)
    {
        _ink = ink;
        Invalidate();
    }

    private void SelectLineWidth(float width)
    {
        _lineWidth = width;
        Invalidate();
    }

    private BarItem? HitTestBar(Drawing.Point point)
    {
        return HitTestLayout(_actionsLayout, point) ?? HitTestLayout(_toolsLayout, point);
    }

    private static BarItem? HitTestLayout(BarLayout? layout, Drawing.Point point)
    {
        if (layout is null) return null;
        var x = point.X - layout.Origin.X;
        var y = point.Y - layout.Origin.Y;
        foreach (var item in layout.Items)
        {
            if (item.Bounds.Contains(x, y)) return item;
        }
        return null;
    }

    private bool IsPointInBarChrome(Drawing.Point point)
    {
        var padding = BarHitPadding * UiScale;
        return IsPointInInflatedBar(_toolsLayout, point, padding)
            || IsPointInInflatedBar(_actionsLayout, point, padding);
    }

    private static bool IsPointInInflatedBar(BarLayout? layout, Drawing.Point point, float padding)
    {
        if (layout is null) return false;
        var rect = new Drawing.RectangleF(
            layout.Origin.X - padding,
            layout.Origin.Y - padding,
            layout.Width + padding * 2f,
            layout.Height + padding * 2f);
        return rect.Contains(point.X, point.Y);
    }

    private void RefreshHover()
    {
        BarItem? raw = null;
        var overBar = false;
        if (_barsVisible && !_draggingSelection && !_draggingAnnotation)
        {
            raw = HitTestBar(_lastMouse);
            overBar = raw is not null || IsPointInBarChrome(_lastMouse);
        }
        var hot = raw is { Enabled: true } ? raw : null;
        if (!ReferenceEquals(hot, _hotItem))
        {
            _hotItem = hot;
            Invalidate();
        }
        var cursor = overBar
            ? (raw is { Enabled: true } ? Forms.Cursors.Hand : Forms.Cursors.Default)
            : (_tool == ScreenshotTool.Text ? Forms.Cursors.IBeam : Forms.Cursors.Cross);
        if (!ReferenceEquals(Cursor, cursor))
        {
            Cursor = cursor;
        }
    }

    private void Overlay_MouseLeave(object? sender, EventArgs e)
    {
        if (_hotItem is null) return;
        _hotItem = null;
        Invalidate();
    }

}
