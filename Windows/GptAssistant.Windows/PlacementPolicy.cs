using System;

namespace GptAssistant.Windows;

internal readonly record struct PixelPoint(int X, int Y);
internal readonly record struct PixelRect(int Left, int Top, int Right, int Bottom)
{
    public int Width => Right - Left;
    public int Height => Bottom - Top;
    public bool Contains(PixelPoint point) => point.X >= Left && point.X < Right && point.Y >= Top && point.Y < Bottom;
    public bool Contains(PixelRect rect) => rect.Left >= Left && rect.Top >= Top && rect.Right <= Right && rect.Bottom <= Bottom;
    public bool Intersects(PixelRect rect) => Left < rect.Right && Right > rect.Left && Top < rect.Bottom && Bottom > rect.Top;
}

internal static class PlacementPolicy
{
    public static PixelRect Place(PixelRect work, PixelRect? pet, int width, int height, bool headOccupied, int margin)
    {
        margin = Math.Max(0, Math.Min(margin, Math.Min(work.Width, work.Height) / 4));
        width = Math.Clamp(width, 1, Math.Max(1, work.Width - 2 * margin));
        height = Math.Clamp(height, 1, Math.Max(1, work.Height - 2 * margin));
        PixelRect Fit(int x, int y)
        {
            x = Math.Clamp(x, work.Left + margin, work.Right - margin - width);
            y = Math.Clamp(y, work.Top + margin, work.Bottom - margin - height);
            return new PixelRect(x, y, x + width, y + height);
        }
        if (pet is not PixelRect p) return Fit(work.Right - width - margin, work.Bottom - height - margin);
        var centerX = p.Left + p.Width / 2;
        var centerY = p.Top + p.Height / 2;
        var above = Fit(centerX - width / 2, p.Top - margin - height);
        var left = Fit(p.Left - margin - width, centerY - height / 2);
        var right = Fit(p.Right + margin, centerY - height / 2);
        var below = Fit(centerX - width / 2, p.Bottom + margin);
        var sideFirst = centerX - work.Left > work.Right - centerX ? left : right;
        var sideSecond = sideFirst == left ? right : left;
        var choices = headOccupied ? new[] { sideFirst, sideSecond, below, above } : new[] { above, sideFirst, sideSecond, below };
        foreach (var choice in choices)
            if (!choice.Intersects(p) && (!headOccupied || choice.Top >= p.Top || choice.Right <= p.Left || choice.Left >= p.Right))
                return choice;
        // Tiny work area: manual corner is safer than covering a calibrated pet.
        return Fit(work.Right - width - margin, work.Bottom - height - margin);
    }
}

internal sealed class ClickFilter
{
    private PixelPoint? _down;
    private long _started;
    private bool _dragged;
    public void Reset() { _down = null; _started = 0; _dragged = false; }
    public bool Handle(int message, PixelPoint point, long milliseconds, bool hit, int dragThreshold)
    {
        if (message == 0x0201) // WM_LBUTTONDOWN
        {
            Reset();
            if (hit) { _down = point; _started = milliseconds; }
            return false;
        }
        if (_down is not PixelPoint origin) return false;
        if (Math.Abs(point.X - origin.X) > dragThreshold || Math.Abs(point.Y - origin.Y) > dragThreshold) _dragged = true;
        if (message != 0x0202) return false;
        bool click = !_dragged && hit && milliseconds >= _started && milliseconds - _started <= 600;
        Reset();
        return click;
    }
}
