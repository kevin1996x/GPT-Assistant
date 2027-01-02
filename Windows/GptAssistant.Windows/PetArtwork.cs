using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using GptAssistant.Core;

namespace GptAssistant.Windows;

internal sealed class PetArtwork
{
    private readonly BitmapSource _atlas, _mask;
    private readonly AtlasGeometry _geometry;
    private readonly BitmapSource? _wave;
    private readonly int[]? _smooth;
    private readonly Dictionary<(int Row,int Column), BitmapSource> _frames = new();
    private byte[]? _pixels;
    private BitmapSource? _pixelSource;
    public AtlasTiming Timing { get; }

    private PetArtwork(BitmapSource atlas, BitmapSource mask, AtlasTiming timing, BitmapSource? wave, int[]? smooth, AtlasGeometry geometry)
    { _atlas = atlas; _mask = mask; Timing = timing; _wave = wave; _smooth = smooth; _geometry=geometry; }

    private static BitmapSource? Read(string file)
    {
        if (!File.Exists(file) || new FileInfo(file).Length > 32 * 1024 * 1024) return null;
        using var stream = File.OpenRead(file);
        var decoder = new PngBitmapDecoder(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        if (decoder.Frames.Count != 1) return null;
        BitmapSource source = decoder.Frames[0];
        if (source.PixelWidth > 3072 || source.PixelHeight > 4576) return null;
        var converted = new FormatConvertedBitmap(source, PixelFormats.Bgra32, null, 0);
        converted.Freeze();
        return converted;
    }

    public static PetArtwork? Load(string profile, string? root = null)
    {
        if (!Profiles.Valid(profile)) return null;
        try
        {
            var folder = Path.Combine(root ?? Path.Combine(AppContext.BaseDirectory, "Assets", "assistant"), profile);
            var atlas = Read(Path.Combine(folder, "atlas.png"));
            var mask = Read(Path.Combine(folder, "mask.png"));
            if (atlas is null || mask is null || AtlasGeometry.FromAtlas(atlas.PixelWidth,atlas.PixelHeight) is not {} geometry ||
                mask.PixelWidth != 192 || mask.PixelHeight != 208) return null;
            var file = Path.Combine(folder, "timing.json");
            if (!File.Exists(file) || new FileInfo(file).Length > 65536) return null;
            var timing = AtlasTiming.Load(file);
            BitmapSource? wave = null; int[]? smooth = null;
            try
            {
                wave = Read(Path.Combine(folder, "wave.png"));
                using var json = JsonDocument.Parse(File.ReadAllText(file));
                var candidate = json.RootElement.GetProperty("states")[3].GetProperty("smooth").EnumerateArray().Select(item => item.GetInt32()).ToArray();
                if (wave is not null && geometry.MatchesWave(wave.PixelWidth,wave.PixelHeight) &&
                    candidate.Length == 24 && candidate.All(ms => ms is > 0 and <= 2000) &&
                    candidate.Sum() == (int)timing.Duration(MotionKind.Waving).TotalMilliseconds) smooth = candidate;
            }
            catch { wave = null; smooth = null; } // the ordinary 8-frame atlas remains valid
            return new PetArtwork(atlas, mask, timing, wave, smooth,geometry);
        }
        catch { return null; }
    }

    public BitmapSource? Frame(MotionPose pose, TimeSpan? waveElapsed = null)
    {
        if (pose.Row == 3 && waveElapsed is TimeSpan elapsed && _wave is not null && _smooth is not null)
        {
            double remaining = Math.Max(0, elapsed.TotalMilliseconds) % _smooth.Sum();
            int index = 0;
            while (index < 23 && remaining >= _smooth[index]) remaining -= _smooth[index++];
            if (!_frames.TryGetValue((100,index), out var smoothFrame))
            {
                var cell=_geometry.Crop(index/8,index%8,true);
                var crop = new CroppedBitmap(_wave, new Int32Rect(cell.X,cell.Y,cell.Width,cell.Height));
                crop.Freeze(); _frames[(100,index)] = smoothFrame = crop;
            }
            return smoothFrame;
        }
        if (pose.Row < 0 || pose.Row > 10 || pose.Column < 0 || pose.Column > 7) return null;
        if (!_frames.TryGetValue((pose.Row, pose.Column), out var frame))
        {
            var cell=_geometry.Crop(pose.Row,pose.Column);
            var crop = new CroppedBitmap(_atlas, new Int32Rect(cell.X,cell.Y,cell.Width,cell.Height));
            crop.Freeze();
            _frames[(pose.Row, pose.Column)] = frame = crop;
        }
        return frame;
    }

    internal (int Frames,string PixelDigest) VerifyAllFrames()
    {
        using var digest=System.Security.Cryptography.IncrementalHash.CreateHash(System.Security.Cryptography.HashAlgorithmName.SHA256);
        int count=0;
        void Check(BitmapSource? frame)
        {
            if(frame is null||frame.PixelWidth!=_geometry.Width||frame.PixelHeight!=_geometry.Height)
                throw new InvalidDataException("atlas crop dimensions");
            SetHitFrame(frame);
            var pixels=_pixels!;
            bool opaque=false,transparent=false;
            var bounds=new PixelRect(0,0,frame.PixelWidth,frame.PixelHeight);
            for(int i=0;i<pixels.Length;i+=4)
            {
                byte alpha=pixels[i+3];
                if(alpha>=96&&!opaque)
                {
                    int x=i/4%frame.PixelWidth,y=i/4/frame.PixelWidth;
                    if(!Hit(bounds,new PixelPoint(x,y)))throw new InvalidDataException("opaque pixel hit");
                    opaque=true;
                }
                if(alpha<96&&!transparent)
                {
                    int x=i/4%frame.PixelWidth,y=i/4/frame.PixelWidth;
                    if(Hit(bounds,new PixelPoint(x,y)))throw new InvalidDataException("transparent pixel hit");
                    transparent=true;
                }
                // RGB under alpha zero is visually irrelevant and may be
                // normalized by native PNG decoders. Keep all visible BGRA bytes.
                if(alpha==0)pixels[i]=pixels[i+1]=pixels[i+2]=0;
            }
            if(!opaque||!transparent||Hit(bounds,new PixelPoint(-1,-1)))
                throw new InvalidDataException("alpha coverage");
            digest.AppendData(pixels);count++;
        }
        for(int row=0;row<11;row++)
        for(int col=0;col<8;col++)Check(Frame(new MotionPose(row,col)));
        if(_wave!=null&&_smooth!=null)
        {
            int elapsed=0;
            for(int i=0;i<_smooth.Length;i++){Check(Frame(new MotionPose(3,0),TimeSpan.FromMilliseconds(elapsed)));elapsed+=_smooth[i];}
            if(elapsed!=(int)Timing.Duration(MotionKind.Waving).TotalMilliseconds)throw new InvalidDataException("wave timing");
        }
        SetHitFrame(null);
        return(count,Convert.ToHexString(digest.GetHashAndReset()).ToLowerInvariant());
    }

    public void SetHitFrame(BitmapSource? visibleFrame)
    {
        var source = visibleFrame ?? _mask;
        if (ReferenceEquals(source, _pixelSource)) return;
        var bytes = new byte[checked(source.PixelWidth * source.PixelHeight * 4)];
        source.CopyPixels(bytes, source.PixelWidth * 4, 0);
        _pixelSource = source; _pixels = bytes;
    }

    public bool Hit(PixelRect bounds, PixelPoint point)
    {
        if (!bounds.Contains(point) || bounds.Width <= 0 || bounds.Height <= 0) return false;
        if (_pixels is null || _pixelSource is null) return false;
        int w = _pixelSource.PixelWidth, h = _pixelSource.PixelHeight;
        int x = Math.Clamp((point.X - bounds.Left) * w / bounds.Width, 0, w - 1);
        int y = Math.Clamp((point.Y - bounds.Top) * h / bounds.Height, 0, h - 1);
        return _pixels[(y * w + x) * 4 + 3] >= 96;
    }
}

internal abstract class PassiveWindow : Window
{
    protected IntPtr Handle { get; private set; }
    private readonly bool _clickThrough;
    protected PassiveWindow(bool clickThrough)
    {
        _clickThrough = clickThrough;
        WindowStyle = WindowStyle.None; ResizeMode = ResizeMode.NoResize;
        AllowsTransparency = true; Background = Brushes.Transparent; ShowActivated = false;
        ShowInTaskbar = false; Topmost = true; SizeToContent = SizeToContent.Manual;
        SourceInitialized += (_, _) =>
        {
            Handle = new WindowInteropHelper(this).Handle;
            var style = Native.GetWindowLongPtr(Handle, Native.GwlExStyle).ToInt64();
            long extra = Native.WsExNoActivate | Native.WsExToolWindow;
            if (_clickThrough) extra |= Native.WsExTransparent;
            Native.SetWindowLongPtr(Handle, Native.GwlExStyle, new IntPtr(style | extra));
            if (_clickThrough) Native.EnableWindow(Handle, false);
            var source = HwndSource.FromHwnd(Handle);
            source?.AddHook((IntPtr hwnd, int msg, IntPtr wp, IntPtr lp, ref bool handled) =>
            {
                if (msg == 0x0021) { handled = true; return new IntPtr(3); } // MA_NOACTIVATE
                return IntPtr.Zero;
            });
        };
    }

    public void Place(PixelRect r)
    {
        // Windows positions in physical coordinates, WPF lays out in per-monitor DIPs.
        if (Handle != IntPtr.Zero)
            Native.SetWindowPos(Handle, Native.Topmost, r.Left, r.Top, r.Width, r.Height, Native.SwpNoActivate | Native.SwpNoOwnerZOrder);
    }
}

internal sealed class PetOverlay : PassiveWindow
{
    private readonly Image _image = new() { Stretch = Stretch.Uniform, IsHitTestVisible = false };
    public PetOverlay() : base(clickThrough: true)
    {
        Width = 96; Height = 104;
        Content = _image; IsHitTestVisible = false;
    }
    public void Present(BitmapSource frame, PixelRect bounds)
    {
        _image.Source = frame;
        if (!IsVisible) Show();
        Place(bounds);
    }
}

internal sealed class FloatingPet : PassiveWindow
{
    private readonly Image _image = new() { Stretch = Stretch.Uniform };
    private PixelRect? _bounds;
    private PixelPoint? _down;
    private PixelRect _start;
    private bool _dragged;
    private long _downAt;
    private readonly Action _showCard;
    private Func<PixelRect, PixelPoint, bool>? _hit;
    public PixelRect? Bounds => IsVisible ? _bounds : null;
    public int? HoverDirection { get; private set; }
    public MotionKind? DragMotion { get; private set; }

    public FloatingPet(Action showCard) : base(clickThrough: false)
    {
        _showCard = showCard;
        Width = 112; Height = 122;
        Content = _image;
        MouseLeftButtonDown += (_, e) =>
        {
            if (Bounds is not PixelRect b || !Native.GetCursorPos(out var p) ||
                _hit?.Invoke(b, p.Pixel) != true) return;
            _down = p.Pixel; _start = b; _downAt = Environment.TickCount64; _dragged = false; DragMotion = null;
            CaptureMouse(); e.Handled = true;
        };
        MouseMove += (_, e) =>
        {
            var local = e.GetPosition(_image);
            double dxLocal = local.X - _image.ActualWidth / 2, dyLocal = local.Y - _image.ActualHeight / 2;
            if (Math.Abs(dxLocal) + Math.Abs(dyLocal) > 3)
                HoverDirection = ((int)Math.Round(Math.Atan2(dxLocal, -dyLocal) / (Math.PI*2) * 16) + 16) % 16;
            if (_down is not PixelPoint down || !Native.GetCursorPos(out var p)) return;
            if (!IsMouseCaptured) { _down = null; return; }
            int dx = p.X - down.X, dy = p.Y - down.Y;
            if (Math.Abs(dx) > 5 || Math.Abs(dy) > 5) _dragged = true;
            if (!_dragged) return;
            DragMotion = dx < 0 ? MotionKind.RunningLeft : MotionKind.RunningRight;
            var monitor = Native.MonitorFromPoint(p, 2);
            var work = Native.WorkArea(monitor);
            var scale = Native.Scale(monitor);
            int w = (int)Math.Round(112 * scale), h = (int)Math.Round(122 * scale);
            double fx = (down.X - _start.Left) / (double)Math.Max(1, _start.Width);
            double fy = (down.Y - _start.Top) / (double)Math.Max(1, _start.Height);
            int x = Math.Clamp(p.X - (int)Math.Round(fx*w), work.Left, Math.Max(work.Left, work.Right - w));
            int y = Math.Clamp(p.Y - (int)Math.Round(fy*h), work.Top, Math.Max(work.Top, work.Bottom - h));
            _bounds = new PixelRect(x, y, x + w, y + h);
            Place(_bounds.Value); e.Handled = true;
        };
        MouseLeftButtonUp += (_, e) =>
        {
            if (_down is null) return;
            var down = Environment.TickCount64 - _downAt;
            bool click = !_dragged && down <= 600;
            _down = null; DragMotion = null;
            ReleaseMouseCapture();
            if (click) _showCard();
            e.Handled = true;
        };
        LostMouseCapture += (_, _) => { _down = null; DragMotion = null; };
        MouseLeave += (_, _) => HoverDirection = null;
    }

    public void Present(BitmapSource frame, Func<PixelRect, PixelPoint, bool> hit)
    {
        _hit = hit; _image.Source = frame;
        if (_bounds is null)
        {
            var point = Native.GetCursorPos(out var cursor) ? cursor : new Native.Point(0,0);
            var monitor = Native.MonitorFromPoint(point, 2);
            var work = Native.WorkArea(monitor);
            var scale = Native.Scale(monitor);
            int w = (int)Math.Round(112 * scale), h = (int)Math.Round(122 * scale);
            int x = work.Right - w - 16, y = work.Bottom - h - 16;
            _bounds = new PixelRect(x, y, x + w, y + h);
        }
        if (_down is null && _bounds is PixelRect prior)
        {
            var monitor = Native.MonitorFromPoint(new Native.Point(prior.Left+prior.Width/2,prior.Top+prior.Height/2),2);
            var work = Native.WorkArea(monitor);
            var scale = Native.Scale(monitor);
            int w = Math.Min(work.Width, (int)Math.Round(112*scale)), h = Math.Min(work.Height, (int)Math.Round(122*scale));
            int x = Math.Clamp(prior.Left, work.Left, Math.Max(work.Left, work.Right-w));
            int y = Math.Clamp(prior.Top, work.Top, Math.Max(work.Top, work.Bottom-h));
            _bounds = new PixelRect(x,y,x+w,y+h);
        }
        if (!IsVisible) Show();
        Place(_bounds.Value);
    }
}
