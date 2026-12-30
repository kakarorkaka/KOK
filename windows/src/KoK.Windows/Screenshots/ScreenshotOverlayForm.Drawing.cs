using Drawing = System.Drawing;
using Drawing2D = System.Drawing.Drawing2D;
using Forms = System.Windows.Forms;

namespace KoK.Windows.Screenshots;

public sealed partial class ScreenshotOverlayForm
{
    private void DrawBars(Drawing.Graphics graphics)
    {
        if (_toolsLayout is null || _actionsLayout is null) return;
        var s = UiScale;
        var saved = graphics.Save();
        try
        {
            graphics.SmoothingMode = Drawing2D.SmoothingMode.AntiAlias;
            graphics.PixelOffsetMode = Drawing2D.PixelOffsetMode.HighQuality;
            graphics.CompositingQuality = Drawing2D.CompositingQuality.HighQuality;
            var toolsRect = new Drawing.RectangleF(
                _toolsLayout.Origin.X, _toolsLayout.Origin.Y, _toolsLayout.Width, _toolsLayout.Height);
            var actionsRect = new Drawing.RectangleF(
                _actionsLayout.Origin.X, _actionsLayout.Origin.Y, _actionsLayout.Width, _actionsLayout.Height);
            DrawBarSurface(graphics, toolsRect, MathF.Min(BarCornerRadius * s, toolsRect.Height / 2f), s);
            DrawBarSurface(graphics, actionsRect, MathF.Min(BarCornerRadius * s, actionsRect.Height / 2f), s);
            foreach (var group in _toolsLayout.Groups)
            {
                var groupRect = Offset(group, _toolsLayout.Origin);
                DrawGroupCapsule(graphics, groupRect, MathF.Min(GroupCornerRadius * s, groupRect.Height / 2f));
            }
            foreach (var item in _toolsLayout.Items)
            {
                DrawToolItem(graphics, item, _toolsLayout.Origin, s);
            }
            foreach (var item in _actionsLayout.Items)
            {
                DrawActionItem(graphics, item, _actionsLayout.Origin, s);
            }
            if (_hotItem is not null)
            {
                var hint = HoverHint(_hotItem);
                if (hint is not null)
                {
                    DrawHoverHint(graphics, hint, _hotItem, s);
                }
            }
        }
        finally
        {
            graphics.Restore(saved);
        }
    }

    private string? HoverHint(BarItem item)
    {
        return item.Kind switch
        {
            BarItemKind.Tool => item.Bounds.Width <= item.Bounds.Height + 1f ? item.Label : null,
            BarItemKind.Color => item.Label,
            BarItemKind.Width => $"线宽 {item.Label}",
            BarItemKind.Undo => item.Enabled ? "撤销 (Ctrl+Z)" : "撤销",
            BarItemKind.Redo => item.Enabled ? "重做 (Ctrl+Y)" : "重做",
            _ => null
        };
    }

    private void DrawHoverHint(Drawing.Graphics g, string text, BarItem item, float s)
    {
        if (_toolsLayout is null || _actionsLayout is null) return;
        var font = _barFont!;
        var measured = MeasureUiText(text, font);
        var padX = MathF.Round(10f * s);
        var padY = MathF.Round(5f * s);
        var chipWidth = measured.Width + padX * 2f;
        var chipHeight = measured.Height + padY * 2f;
        var itemRect = Offset(item.Bounds, _toolsLayout.Origin);
        var margin = MathF.Round(8f * s);
        var gap = MathF.Round(6f * s);
        var stackTop = _toolsLayout.Origin.Y;
        var stackBottom = _actionsLayout.Origin.Y + _actionsLayout.Height;
        var top = stackTop - gap - chipHeight;
        if (top < margin) top = stackBottom + gap;
        if (top + chipHeight > ClientSize.Height - margin) top = stackTop - gap - chipHeight;
        top = Math.Clamp(top, margin, MathF.Max(margin, ClientSize.Height - margin - chipHeight));
        var left = itemRect.X + (itemRect.Width - chipWidth) / 2f;
        left = Math.Clamp(left, margin, MathF.Max(margin, ClientSize.Width - margin - chipWidth));
        var chip = new Drawing.RectangleF(left, top, chipWidth, chipHeight);
        using var path = RoundedRect(chip, MathF.Min(chipHeight / 2f, 8f * s));
        using var fill = new Drawing.SolidBrush(Drawing.Color.FromArgb(244, 12, 15, 20));
        using var border = new Drawing.Pen(Drawing.Color.FromArgb(74, 255, 255, 255), MathF.Max(1f, s));
        g.FillPath(fill, path);
        g.DrawPath(border, path);
        Forms.TextRenderer.DrawText(
            g,
            text,
            font,
            Drawing.Rectangle.Round(chip),
            Drawing.Color.FromArgb(243, 246, 251),
            Forms.TextFormatFlags.HorizontalCenter
            | Forms.TextFormatFlags.VerticalCenter
            | Forms.TextFormatFlags.SingleLine
            | Forms.TextFormatFlags.NoPadding
            | Forms.TextFormatFlags.NoPrefix);
    }

    private static void DrawBarSurface(Drawing.Graphics g, Drawing.RectangleF rect, float radius, float s)
    {
        var shadowOffset = 3f * s;
        for (var i = 4; i >= 0; i--)
        {
            var grow = (1.5f + i * 1.8f) * s;
            var shadowRect = Drawing.RectangleF.Inflate(rect, grow, grow);
            shadowRect.Offset(0f, shadowOffset);
            using var shadowPath = RoundedRect(shadowRect, radius + grow);
            using var shadow = new Drawing.SolidBrush(Drawing.Color.FromArgb(15, 0, 0, 0));
            g.FillPath(shadow, shadowPath);
        }
        using (var bodyPath = RoundedRect(rect, radius))
        {
            using var body = new Drawing2D.LinearGradientBrush(
                rect,
                Drawing.Color.FromArgb(249, 43, 50, 60),
                Drawing.Color.FromArgb(250, 23, 27, 33),
                90f);
            g.FillPath(body, bodyPath);
            var inset = 0.75f * s;
            using var innerPath = RoundedRect(
                new Drawing.RectangleF(rect.X + inset, rect.Y + inset, rect.Width - inset * 2f, rect.Height - inset * 2f),
                MathF.Max(0f, radius - inset));
            using var highlight = new Drawing.Pen(Drawing.Color.FromArgb(34, 255, 255, 255), MathF.Max(1f, s));
            g.DrawPath(highlight, innerPath);
        }
        using var borderPath = RoundedRect(rect, radius);
        using var border = new Drawing.Pen(Drawing.Color.FromArgb(52, 255, 255, 255), MathF.Max(1f, s));
        g.DrawPath(border, borderPath);
    }

    private static void DrawGroupCapsule(Drawing.Graphics g, Drawing.RectangleF rect, float radius)
    {
        using var path = RoundedRect(rect, radius);
        using var fill = new Drawing.SolidBrush(Drawing.Color.FromArgb(18, 255, 255, 255));
        g.FillPath(fill, path);
        using var border = new Drawing.Pen(Drawing.Color.FromArgb(14, 255, 255, 255), 1f);
        g.DrawPath(border, path);
    }

    private void DrawToolItem(Drawing.Graphics g, BarItem item, Drawing.PointF origin, float s)
    {
        var rect = Offset(item.Bounds, origin);
        var hovered = ReferenceEquals(item, _hotItem);
        var radius = MathF.Min(rect.Height / 2f, 9f * s);
        switch (item.Kind)
        {
            case BarItemKind.Tool:
            {
                var selected = item.Tool == _tool;
                if (selected) FillAccentPill(g, rect, radius, hovered, s);
                else if (hovered) FillNeutralPill(g, rect, radius);
                var color = selected || hovered ? Drawing.Color.White : TextPrimary;
                var iconSize = 16f * s;
                var showLabel = rect.Width > rect.Height + 1f;
                var labelWidth = showLabel ? MeasureUiText(item.Label, _barFont!).Width : 0f;
                var gap = showLabel ? 5f * s : 0f;
                var startX = rect.X + (rect.Width - (iconSize + gap + labelWidth)) / 2f;
                DrawToolGlyph(
                    g,
                    new Drawing.RectangleF(startX, rect.Y + (rect.Height - iconSize) / 2f, iconSize, iconSize),
                    item.Tool,
                    color);
                if (showLabel)
                {
                    var textRect = new Drawing.RectangleF(startX + iconSize + gap - 1f, rect.Y, labelWidth + 4f, rect.Height);
                    Forms.TextRenderer.DrawText(
                        g,
                        item.Label,
                        _barFont!,
                        Drawing.Rectangle.Round(textRect),
                        color,
                        ButtonTextFlags);
                }
                break;
            }
            case BarItemKind.Color:
            {
                var selected = item.Swatch.ToArgb() == _ink.ToArgb();
                DrawSwatch(g, rect, item.Swatch, selected, hovered, s);
                break;
            }
            case BarItemKind.Width:
            {
                var selected = MathF.Abs(item.WidthValue - _lineWidth) < 0.01f;
                if (selected) FillAccentPill(g, rect, radius, hovered, s);
                else if (hovered) FillNeutralPill(g, rect, radius);
                DrawWidthDot(g, rect, item.WidthValue, selected || hovered ? Drawing.Color.White : TextPrimary, s);
                break;
            }
            case BarItemKind.Undo:
            case BarItemKind.Redo:
            {
                if (hovered && item.Enabled) FillNeutralPill(g, rect, radius);
                var color = item.Enabled ? (hovered ? Drawing.Color.White : TextPrimary) : TextDisabled;
                DrawHistoryIcon(g, rect, item.Kind == BarItemKind.Redo, color, s);
                break;
            }
        }
    }

    private void DrawActionItem(Drawing.Graphics g, BarItem item, Drawing.PointF origin, float s)
    {
        var rect = Offset(item.Bounds, origin);
        var radius = MathF.Min(rect.Height / 2f, 9f * s);
        var hovered = ReferenceEquals(item, _hotItem);
        if (item.Kind == BarItemKind.Confirm)
        {
            using var path = RoundedRect(rect, radius);
            using var body = new Drawing2D.LinearGradientBrush(
                rect,
                hovered ? Drawing.Color.FromArgb(62, 193, 124) : Drawing.Color.FromArgb(52, 177, 110),
                hovered ? Drawing.Color.FromArgb(39, 158, 100) : Drawing.Color.FromArgb(32, 142, 89),
                90f);
            g.FillPath(body, path);
            using var highlight = new Drawing.Pen(Drawing.Color.FromArgb(64, 255, 255, 255), MathF.Max(1f, s));
            g.DrawPath(highlight, path);

            var iconSize = 14f * s;
            var gap = 5f * s;
            var textWidth = MeasureUiText(item.Label, _confirmFont!).Width;
            var startX = rect.X + (rect.Width - (iconSize + gap + textWidth)) / 2f;
            DrawCheckGlyph(
                g,
                new Drawing.RectangleF(startX, rect.Y + (rect.Height - iconSize) / 2f, iconSize, iconSize),
                Drawing.Color.White,
                s);
            var textRect = new Drawing.RectangleF(startX + iconSize + gap - 1f, rect.Y, textWidth + 4f, rect.Height);
            Forms.TextRenderer.DrawText(
                g,
                item.Label,
                _confirmFont!,
                Drawing.Rectangle.Round(textRect),
                Drawing.Color.White,
                ButtonTextFlags);
            return;
        }
        if (hovered) FillNeutralPill(g, rect, radius);
        var width = MeasureUiText(item.Label, _barFont!).Width;
        var centered = new Drawing.RectangleF(rect.X + (rect.Width - width) / 2f - 1f, rect.Y, width + 4f, rect.Height);
        Forms.TextRenderer.DrawText(
            g,
            item.Label,
            _barFont!,
            Drawing.Rectangle.Round(centered),
            hovered ? Drawing.Color.White : TextPrimary,
            ButtonTextFlags);
    }

    private static void FillNeutralPill(Drawing.Graphics g, Drawing.RectangleF rect, float radius)
    {
        using var path = RoundedRect(rect, radius);
        using var fill = new Drawing.SolidBrush(Drawing.Color.FromArgb(30, 255, 255, 255));
        g.FillPath(fill, path);
    }

    private static void FillAccentPill(Drawing.Graphics g, Drawing.RectangleF rect, float radius, bool hovered, float s)
    {
        using var path = RoundedRect(rect, radius);
        using var fill = new Drawing2D.LinearGradientBrush(
            rect,
            hovered ? Drawing.Color.FromArgb(84, 147, 255) : Drawing.Color.FromArgb(74, 136, 250),
            hovered ? Drawing.Color.FromArgb(45, 113, 238) : Drawing.Color.FromArgb(41, 101, 224),
            90f);
        g.FillPath(fill, path);
        using var highlight = new Drawing.Pen(Drawing.Color.FromArgb(58, 255, 255, 255), MathF.Max(1f, s));
        g.DrawPath(highlight, path);
    }

    private static void DrawToolGlyph(Drawing.Graphics g, Drawing.RectangleF iconRect, ScreenshotTool tool, Drawing.Color color)
    {
        var u = iconRect.Width / 16f;
        Drawing.PointF P(float x, float y) => new(iconRect.X + x * u, iconRect.Y + y * u);
        var penWidth = MathF.Max(1.2f, 1.6f * u);
        switch (tool)
        {
            case ScreenshotTool.Rectangle:
            {
                using var pen = new Drawing.Pen(color, penWidth)
                {
                    LineJoin = Drawing2D.LineJoin.Round
                };
                using var path = RoundedRect(
                    new Drawing.RectangleF(iconRect.X + 2.8f * u, iconRect.Y + 3.4f * u, 10.4f * u, 9.2f * u),
                    2.4f * u);
                g.DrawPath(pen, path);
                break;
            }
            case ScreenshotTool.Ellipse:
            {
                using var pen = new Drawing.Pen(color, penWidth);
                g.DrawEllipse(pen, iconRect.X + 2.6f * u, iconRect.Y + 3.2f * u, 10.8f * u, 9.6f * u);
                break;
            }
            case ScreenshotTool.Arrow:
            {
                using var pen = new Drawing.Pen(color, penWidth)
                {
                    StartCap = Drawing2D.LineCap.Round,
                    EndCap = Drawing2D.LineCap.Round
                };
                g.DrawLine(pen, P(3.0f, 13.0f), P(11.6f, 4.4f));
                using var head = new Drawing.SolidBrush(color);
                g.FillPolygon(head, new[]
                {
                    P(13.6f, 2.4f),
                    P(6.6f, 3.4f),
                    P(12.6f, 9.4f)
                });
                break;
            }
            case ScreenshotTool.Brush:
            {
                using var brush = new Drawing.SolidBrush(color);
                g.FillPolygon(brush, new[]
                {
                    P(10.2f, 2.5f),
                    P(13.5f, 5.8f),
                    P(8.4f, 10.9f),
                    P(2.8f, 13.2f),
                    P(5.1f, 7.6f)
                });
                break;
            }
            case ScreenshotTool.Mosaic:
            {
                for (var row = 0; row < 3; row++)
                {
                    for (var column = 0; column < 3; column++)
                    {
                        var cell = new Drawing.RectangleF(
                            iconRect.X + (2.5f + column * 4f) * u,
                            iconRect.Y + (2.5f + row * 4f) * u,
                            3.4f * u,
                            3.4f * u);
                        if (((row + column) & 1) == 0)
                        {
                            using var cellBrush = new Drawing.SolidBrush(color);
                            g.FillRectangle(cellBrush, cell);
                        }
                        else
                        {
                            using var cellPen = new Drawing.Pen(color, MathF.Max(1f, u));
                            g.DrawRectangle(cellPen, cell.X, cell.Y, cell.Width, cell.Height);
                        }
                    }
                }
                break;
            }
            case ScreenshotTool.Text:
            {
                using var brush = new Drawing.SolidBrush(color);
                var top = P(3f, 3f);
                g.FillRectangle(brush, top.X, top.Y, 10f * u, 2.2f * u);
                var stem = P(6.9f, 3f);
                g.FillRectangle(brush, stem.X, stem.Y, 2.2f * u, 10f * u);
                var baseBar = P(5f, 12f);
                g.FillRectangle(brush, baseBar.X, baseBar.Y, 6f * u, 1.7f * u);
                break;
            }
        }
    }

    private static void DrawSwatch(
        Drawing.Graphics g,
        Drawing.RectangleF rect,
        Drawing.Color swatch,
        bool selected,
        bool hovered,
        float s)
    {
        var cx = rect.X + rect.Width / 2f;
        var cy = rect.Y + rect.Height / 2f;
        var diameter = MathF.Round(17f * s);
        if (!selected)
        {
            var halo = diameter + 7f * s;
            var haloAlpha = hovered ? 32 : 0;
            if (haloAlpha > 0)
            {
                using var haloBrush = new Drawing.SolidBrush(Drawing.Color.FromArgb(haloAlpha, 255, 255, 255));
                g.FillEllipse(haloBrush, cx - halo / 2f, cy - halo / 2f, halo, halo);
            }
        }
        using var swatchPath = new Drawing2D.GraphicsPath();
        swatchPath.AddEllipse(cx - diameter / 2f, cy - diameter / 2f, diameter, diameter);
        using var swatchBrush = new Drawing.SolidBrush(swatch);
        g.FillPath(swatchBrush, swatchPath);
        var edgeColor = Luminance(swatch) > 165f
            ? Drawing.Color.FromArgb(70, 0, 0, 0)
            : Drawing.Color.FromArgb(84, 255, 255, 255);
        using var edge = new Drawing.Pen(edgeColor, MathF.Max(1f, s));
        g.DrawPath(edge, swatchPath);
        if (selected)
        {
            var ring = diameter + 7f * s;
            using var ringPen = new Drawing.Pen(
                Drawing.Color.FromArgb(255, 150, 190, 255),
                MathF.Max(1.5f, 1.8f * s));
            g.DrawEllipse(ringPen, cx - ring / 2f, cy - ring / 2f, ring, ring);
            var tickColor = Luminance(swatch) > 150f
                ? Drawing.Color.FromArgb(16, 20, 26)
                : Drawing.Color.White;
            var tick = diameter * 0.56f;
            DrawCheckGlyph(
                g,
                new Drawing.RectangleF(cx - tick / 2f, cy - tick / 2f, tick, tick),
                tickColor,
                s * 0.8f);
        }
    }

    private static void DrawWidthDot(
        Drawing.Graphics g,
        Drawing.RectangleF rect,
        float widthValue,
        Drawing.Color color,
        float s)
    {
        var cx = rect.X + rect.Width / 2f;
        var cy = rect.Y + rect.Height / 2f;
        var diameter = MathF.Max(4f * s, MathF.Round((3.2f + widthValue) * s));
        using var brush = new Drawing.SolidBrush(color);
        g.FillEllipse(brush, cx - diameter / 2f, cy - diameter / 2f, diameter, diameter);
    }

    private static void DrawHistoryIcon(Drawing.Graphics g, Drawing.RectangleF rect, bool redo, Drawing.Color color, float s)
    {
        var size = 16f * s;
        var left = rect.X + (rect.Width - size) / 2f;
        var top = rect.Y + (rect.Height - size) / 2f;
        Drawing.PointF P(float x, float y) => new(left + (redo ? 16f - x : x) * s, top + y * s);
        using var pen = new Drawing.Pen(color, MathF.Max(1.4f, 1.6f * s))
        {
            StartCap = Drawing2D.LineCap.Round,
            EndCap = Drawing2D.LineCap.Round,
            LineJoin = Drawing2D.LineJoin.Round
        };
        using var path = new Drawing2D.GraphicsPath();
        path.AddLine(P(6.4f, 6.4f), P(9.2f, 6.4f));
        path.AddBezier(P(9.2f, 6.4f), P(12.2f, 6.4f), P(13.8f, 8.6f), P(13.8f, 10.2f));
        path.AddBezier(P(13.8f, 10.2f), P(13.8f, 12.2f), P(12.4f, 13.0f), P(10.2f, 13.0f));
        path.AddLine(P(10.2f, 13.0f), P(4.8f, 13.0f));
        g.DrawPath(pen, path);
        using var head = new Drawing.SolidBrush(color);
        g.FillPolygon(head, new[] { P(2.6f, 6.4f), P(6.4f, 2.9f), P(6.4f, 9.9f) });
    }

    private static void DrawCheckGlyph(Drawing.Graphics g, Drawing.RectangleF rect, Drawing.Color color, float s)
    {
        using var pen = new Drawing.Pen(color, MathF.Max(1.5f, 2f * s))
        {
            StartCap = Drawing2D.LineCap.Round,
            EndCap = Drawing2D.LineCap.Round,
            LineJoin = Drawing2D.LineJoin.Round
        };
        using var path = new Drawing2D.GraphicsPath();
        path.AddLines(new[]
        {
            new Drawing.PointF(rect.X + rect.Width * 0.14f, rect.Y + rect.Height * 0.54f),
            new Drawing.PointF(rect.X + rect.Width * 0.42f, rect.Y + rect.Height * 0.82f),
            new Drawing.PointF(rect.X + rect.Width * 0.88f, rect.Y + rect.Height * 0.22f)
        });
        g.DrawPath(pen, path);
    }

    private static Drawing2D.GraphicsPath RoundedRect(Drawing.RectangleF rect, float radius)
    {
        var path = new Drawing2D.GraphicsPath();
        var diameter = MathF.Min(radius * 2f, MathF.Min(rect.Width, rect.Height));
        if (diameter <= 0.01f)
        {
            path.AddRectangle(rect);
            return path;
        }
        path.AddArc(rect.X, rect.Y, diameter, diameter, 180f, 90f);
        path.AddArc(rect.Right - diameter, rect.Y, diameter, diameter, 270f, 90f);
        path.AddArc(rect.Right - diameter, rect.Bottom - diameter, diameter, diameter, 0f, 90f);
        path.AddArc(rect.X, rect.Bottom - diameter, diameter, diameter, 90f, 90f);
        path.CloseFigure();
        return path;
    }

    private static Drawing.RectangleF Offset(Drawing.RectangleF rect, Drawing.PointF origin)
    {
        return new Drawing.RectangleF(rect.X + origin.X, rect.Y + origin.Y, rect.Width, rect.Height);
    }

    private static float Luminance(Drawing.Color color)
    {
        return 0.299f * color.R + 0.587f * color.G + 0.114f * color.B;
    }

    private static string ColorLabel(Drawing.Color color)
    {
        if (color.B > 200 && color.R < 80) return "蓝色";
        if (color.G > 180 && color.R < 120 && color.B < 120) return "绿色";
        if (color.R > 200 && color.G > 190 && color.B < 100) return "黄色";
        if (color.R > 200 && color.G < 110 && color.B < 110) return "红色";
        if (color.R > 200 && color.G > 200 && color.B > 200) return "白色";
        return "黑色";
    }

    // ---------------------------------------------------------------- screenshot actions
}
