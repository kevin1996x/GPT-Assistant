using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;
using System.Reflection;
using System.Reflection.PortableExecutable;
using GptAssistant.Core;
using Microsoft.Win32.SafeHandles;

namespace GptAssistant.Windows;

// WinVerifyTrust enforces the Windows trust policy. A known filename or window
// title alone is NOT identity. No executable search on PATH, elevation, or injection.
internal static class PublisherTrust
{
    private static readonly string[] Publishers = { "OpenAI, L.L.C.", "OpenAI, LLC", "OpenAI LLC", "OpenAI, Inc.", "OpenAI OpCo, LLC", "OpenAI OpCo, L.L.C." };
    private static readonly Guid Action = new("00AAC56B-CD44-11D0-8CC2-00C04FC295EE");

    public static bool IsLocalRegularFile(string path)
    {
        try
        {
            if (!Path.IsPathFullyQualified(path) || path.StartsWith(@"\\", StringComparison.Ordinal) ||
                !string.Equals(path, Path.GetFullPath(path), StringComparison.OrdinalIgnoreCase)) return false;
            var root = Path.GetPathRoot(path);
            if (root is null || new DriveInfo(root).DriveType != DriveType.Fixed) return false;
            string? current = path;
            bool first = true;
            while (current is not null)
            {
                var attributes = File.GetAttributes(current);
                if ((attributes & FileAttributes.ReparsePoint) != 0) return false;
                if (first && (attributes & FileAttributes.Directory) != 0) return false;
                first = false;
                var parent = Path.GetDirectoryName(current);
                if (string.Equals(parent, current, StringComparison.OrdinalIgnoreCase)) break;
                current = parent;
            }
            return true;
        }
        catch { return false; }
    }

    // Caller holds this file handle while invoking a verified executable. Exclude
    // write/delete sharing; a stale or replaced path cannot be silently trusted.
    public static FileStream? OpenVerified(string? path, bool cli, bool allowNetwork = false)
    {
        if (string.IsNullOrWhiteSpace(path)) return null;
        var name = Path.GetFileName(path);
        if (cli ? !string.Equals(name, "codex.exe", StringComparison.OrdinalIgnoreCase)
                : !new[] { "codex.exe", "chatgpt.exe" }.Contains(name, StringComparer.OrdinalIgnoreCase)) return null;
        if (!IsLocalRegularFile(path)) return null;
        FileStream? handle = null;
        try
        {
            handle = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (!IsLocalRegularFile(path) || !VerifyAuthenticode(path, handle.SafeFileHandle, allowNetwork))
                return null;
            // Version identity is in the signed image. Reject renamed unrelated
            // publisher binaries; an unrecognized official packaging stays unavailable.
            var version = FileVersionInfo.GetVersionInfo(path);
            var product = version.ProductName?.Trim();
            var original = version.OriginalFilename?.Trim();
            if (cli)
            {
                bool versionIdentity = (string.Equals(original, "codex.exe", StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(original, "codex", StringComparison.OrdinalIgnoreCase)) &&
                    new[] { "Codex", "OpenAI Codex", "Codex CLI", "OpenAI Codex CLI" }.Contains(product, StringComparer.OrdinalIgnoreCase);
                // The signed Store MSIX CLI can have no PE version resource at all.
                // Require the authoritative, registered Store package's exact executable
                // path in that case; the held file and publisher signature already passed.
                if (!versionIdentity && !(string.IsNullOrEmpty(original) && string.IsNullOrEmpty(product) &&
                    OfficialStoreCliPaths().Contains(path, StringComparer.OrdinalIgnoreCase))) return null;
            }
            else if (!new[] { "Codex", "OpenAI Codex", "ChatGPT", "OpenAI ChatGPT" }.Contains(product, StringComparer.OrdinalIgnoreCase)) return null;
            var result = handle;
            handle = null;
            return result;
        }
        catch { return null; }
        finally { handle?.Dispose(); }
    }

    public static CodexPackage[] CurrentUserPackages()
    {
        try
        {
            var manager = new global::Windows.Management.Deployment.PackageManager();
            // Empty SID restricts the lookup to the current user's registrations.
            return manager.FindPackagesForUser(string.Empty, CodexPackage.FamilyName)
                .Select(p => new CodexPackage(p.Id.Name, p.Id.FamilyName, p.Id.PublisherId, p.Id.FullName,
                    Path.Combine(p.InstalledLocation.Path, "app", "resources", "codex.exe"),
                    p.SignatureKind == global::Windows.ApplicationModel.PackageSignatureKind.Store && !p.IsDevelopmentMode,
                    p.Status.VerifyIsOK(), p.Id.Architecture == global::Windows.System.ProcessorArchitecture.X64))
                .ToArray();
        }
        catch { return []; }
    }

    private static string[] OfficialStoreCliPaths() =>
        CurrentUserPackages().Where(p => p.Official).Select(p => p.Path).ToArray();

    public static bool Missing(string path)
    {
        try { File.GetAttributes(path); return false; }
        catch (FileNotFoundException) { return true; }
        catch (DirectoryNotFoundException) { return true; }
        catch { return false; } // access denied or indeterminate never redirects
    }

    public static FileStream? OpenQuotaCli(string path, bool replacement)
    {
        var file = OpenVerified(path, cli: true);
        if (file is null || !replacement) return file;
        try
        {
            using var image = new PEReader(file, PEStreamOptions.LeaveOpen);
            if (image.PEHeaders.CoffHeader.Machine == Machine.Amd64 &&
                OfficialStoreCliPaths().Contains(path, StringComparer.OrdinalIgnoreCase)) return file;
        }
        catch { }
        file.Dispose();
        return null;
    }

    // Require a GUI-subsystem image, excluding the console Codex CLI.
    // An exact registered Codex Store path permits its ChatGPT product name;
    // a separately signed standalone Codex GUI must have precise Codex metadata.
    private static string[] OfficialStoreDesktopPaths()
    {
        const string family="OpenAI.Codex_2p2nqsd0c76g0";
        try
        {
            var manager=new global::Windows.Management.Deployment.PackageManager();
            return manager.FindPackagesForUser(string.Empty,family)
                .Where(package=>package.Id.FamilyName==family&&package.Id.Name=="OpenAI.Codex"&&
                    package.SignatureKind==global::Windows.ApplicationModel.PackageSignatureKind.Store&&package.Status.VerifyIsOK())
                .SelectMany(package=>new[]{"Codex.exe","ChatGPT.exe",Path.Combine("app","Codex.exe"),Path.Combine("app","ChatGPT.exe")}
                    .Select(name=>Path.GetFullPath(Path.Combine(package.InstalledLocation.Path,name))))
                .ToArray();
        }
        catch{return Array.Empty<string>();}
    }
    public static FileStream? OpenVerifiedCodexDesktop(string? path,out bool candidate)
    {
        candidate=false;
        if(string.IsNullOrWhiteSpace(path)) {candidate=true;return null;}
        try
        {
            if(!new[]{"codex.exe","chatgpt.exe"}.Contains(Path.GetFileName(path),StringComparer.OrdinalIgnoreCase))return null;
            if(!IsLocalRegularFile(path)){candidate=true;return null;}
            using var image=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read);
            bool? gui=GptAssistant.Core.DesktopImage.IsGui(image);
            if(gui==false)return null;
            if(gui!=true){candidate=true;return null;}
            var version=FileVersionInfo.GetVersionInfo(path);
            bool standalone=new[]{"Codex","OpenAI Codex"}.Contains(version.ProductName?.Trim(),StringComparer.OrdinalIgnoreCase)&&
                string.Equals(version.OriginalFilename?.Trim(),"codex.exe",StringComparison.OrdinalIgnoreCase);
            bool store=OfficialStoreDesktopPaths().Contains(path,StringComparer.OrdinalIgnoreCase);
            candidate=standalone||store||string.Equals(Path.GetFileName(path),"codex.exe",StringComparison.OrdinalIgnoreCase)||
                new[]{"Codex","OpenAI Codex"}.Contains(version.ProductName?.Trim(),StringComparer.OrdinalIgnoreCase);
            if(!standalone&&!store)return null;
            var result=OpenVerified(path,cli:false);
            if(result is not null&&GptAssistant.Core.DesktopImage.IsGui(result)!=true){result.Dispose();return null;}
            return result;
        }
        catch {candidate=true;return null;}
    }

    // Only offer a verified official Store install; never search PATH or launch it.
    public static string? FindVerifiedStoreCli()
    {
        foreach (string candidate in OfficialStoreCliPaths())
        {
            using var verified = OpenVerified(candidate, cli: true);
            if (verified is not null) return candidate;
        }
        return null;
    }

    private static bool VerifyAuthenticode(string path, SafeFileHandle file, bool allowNetwork)
    {
        var info = new WinTrustFileInfo
        {
            Size = (uint)Marshal.SizeOf<WinTrustFileInfo>(),
            FilePath = path,
            FileHandle = file.DangerousGetHandle()
        };
        var memory = Marshal.AllocHGlobal(Marshal.SizeOf<WinTrustFileInfo>());
        Marshal.StructureToPtr(info, memory, false);
        var data = new WinTrustData
        {
            Size = (uint)Marshal.SizeOf<WinTrustData>(), UiChoice = 2, RevocationChecks = 1,
            UnionChoice = 1, FileInfo = memory, StateAction = 1,
            // Whole-chain revocation check, excluding the root; only use cached URL data unless network was explicitly enabled.
            ProviderFlags = 0x80u | (allowNetwork ? 0u : 0x1000u)
        };
        var action = Action;
        try
        {
            if (WinVerifyTrust(new IntPtr(-1), ref action, ref data) != 0) return false;
            return VerifiedPublisher(data.StateData);
        }
        finally
        {
            data.StateAction = 2;
            WinVerifyTrust(new IntPtr(-1), ref action, ref data);
            Marshal.DestroyStructure<WinTrustFileInfo>(memory);
            Marshal.FreeHGlobal(memory);
        }
    }

    // Derive the publisher from the WinVerifyTrust-validated primary signer,
    // not an independently parsed certificate possibly belonging to another signature.
    private static bool VerifiedPublisher(IntPtr state)
    {
        if (state == IntPtr.Zero || !NativeLibrary.TryLoad("wintrust.dll", Assembly.GetExecutingAssembly(),
                DllImportSearchPath.System32, out var library)) return false;
        try
        {
            var providerFn = Marshal.GetDelegateForFunctionPointer<Provider>(NativeLibrary.GetExport(library, "WTHelperProvDataFromStateData"));
            var signerFn = Marshal.GetDelegateForFunctionPointer<Signer>(NativeLibrary.GetExport(library, "WTHelperGetProvSignerFromChain"));
            var certFn = Marshal.GetDelegateForFunctionPointer<ProviderCert>(NativeLibrary.GetExport(library, "WTHelperGetProvCertFromChain"));
            var provider = providerFn(state);
            if (provider == IntPtr.Zero) return false;
            var signer = signerFn(provider, 0, false, 0);
            if (signer == IntPtr.Zero) return false;
            var pointer = certFn(signer, 0);
            if (pointer == IntPtr.Zero) return false;
            var certPointer = Marshal.PtrToStructure<ProviderCertPrefix>(pointer).Certificate;
            if (certPointer == IntPtr.Zero) return false;
            var certificate = Marshal.PtrToStructure<CertContext>(certPointer);
            if (certificate.Encoded == IntPtr.Zero || certificate.EncodedLength is 0 or > 65536) return false;
            byte[] bytes = new byte[certificate.EncodedLength];
            Marshal.Copy(certificate.Encoded, bytes, 0, bytes.Length);
            using var cert = X509CertificateLoader.LoadCertificate(bytes);
            var lines = cert.SubjectName.Decode(X500DistinguishedNameFlags.UseNewLines)
                .Split(new[] { '\r','\n' }, StringSplitOptions.RemoveEmptyEntries);
            var org = lines.Where(s => s.TrimStart().StartsWith("O=", StringComparison.OrdinalIgnoreCase))
                .Select(s => s.TrimStart().Substring(2).Trim().Trim('"')).ToArray();
            return org.Length == 1 && Publishers.Contains(org[0], StringComparer.OrdinalIgnoreCase);
        }
        catch { return false; }
        finally { NativeLibrary.Free(library); }
    }

    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    private delegate IntPtr Provider(IntPtr state);
    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    private delegate IntPtr Signer(IntPtr provider, uint index, [MarshalAs(UnmanagedType.Bool)] bool counter, uint counterIndex);
    [UnmanagedFunctionPointer(CallingConvention.Winapi)]
    private delegate IntPtr ProviderCert(IntPtr signer, uint index);
    [StructLayout(LayoutKind.Sequential)]
    private struct ProviderCertPrefix { public uint Size; public IntPtr Certificate; }
    [StructLayout(LayoutKind.Sequential)]
    private struct CertContext { public uint Encoding; public IntPtr Encoded; public uint EncodedLength; public IntPtr Info, Store; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WinTrustFileInfo
    {
        public uint Size;
        [MarshalAs(UnmanagedType.LPWStr)] public string FilePath;
        public IntPtr FileHandle, KnownSubject;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct WinTrustData
    {
        public uint Size;
        public IntPtr PolicyCallbackData, SipClientData;
        public uint UiChoice, RevocationChecks, UnionChoice;
        public IntPtr FileInfo;
        public uint StateAction;
        public IntPtr StateData, UrlReference;
        public uint ProviderFlags, UiContext;
        public IntPtr SignatureSettings;
    }
    [DllImport("wintrust.dll", ExactSpelling = true)]
    private static extern int WinVerifyTrust(IntPtr owner, ref Guid action, ref WinTrustData data);
}

internal static class Native
{
    internal const int GwlExStyle = -20;
    internal const int WsExNoActivate = 0x08000000, WsExToolWindow = 0x00000080, WsExTransparent = 0x00000020;
    internal const uint SwpNoActivate = 0x0010, SwpNoOwnerZOrder = 0x0200;
    internal static readonly IntPtr Topmost = new(-1);

    [StructLayout(LayoutKind.Sequential)]
    internal struct Point
    {
        public int X, Y;
        public Point(int x, int y) { X = x; Y = y; }
        public readonly PixelPoint Pixel => new(X, Y);
    }
    [StructLayout(LayoutKind.Sequential)]
    internal struct Rect
    {
        public int Left, Top, Right, Bottom;
        public readonly PixelRect Pixel => new(Left, Top, Right, Bottom);
    }
    [StructLayout(LayoutKind.Sequential)]
    internal struct MonitorInfo { public uint Size; public Rect Monitor, Work; public uint Flags; }
    [StructLayout(LayoutKind.Sequential)]
    internal struct MouseInfo { public Point Point; public uint MouseData, Flags, Time; public UIntPtr ExtraInfo; }

    internal delegate IntPtr HookProcedure(int code, IntPtr wparam, IntPtr lparam);
    [DllImport("user32.dll")] internal static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] internal static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] internal static extern IntPtr GetAncestor(IntPtr window, uint flags);
    [DllImport("user32.dll")] internal static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] internal static extern bool IsWindow(IntPtr window);
    [DllImport("user32.dll")] internal static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] internal static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] internal static extern uint GetWindowThreadProcessId(IntPtr window, out uint id);
    [DllImport("user32.dll")] internal static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] internal static extern bool GetClientRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] internal static extern bool ScreenToClient(IntPtr window, ref Point point);
    [DllImport("user32.dll")] internal static extern uint GetDpiForWindow(IntPtr window);
    [DllImport("user32.dll")] internal static extern IntPtr MonitorFromWindow(IntPtr window, uint flags);
    [DllImport("user32.dll")] internal static extern IntPtr MonitorFromPoint(Point point, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] internal static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);
    [DllImport("shcore.dll")] internal static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint x, out uint y);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] internal static extern IntPtr GetWindowLongPtr(IntPtr window, int index);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] internal static extern IntPtr SetWindowLongPtr(IntPtr window, int index, IntPtr value);
    [DllImport("user32.dll")] internal static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] internal static extern bool EnableWindow(IntPtr window, bool enable);
    [DllImport("user32.dll")] internal static extern bool IsWindowEnabled(IntPtr window);
    [DllImport("user32.dll", SetLastError = true)] internal static extern IntPtr SetWindowsHookEx(int id, HookProcedure callback, IntPtr module, uint threadId);
    [DllImport("user32.dll")] internal static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] internal static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr wparam, IntPtr lparam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] internal static extern IntPtr GetModuleHandle(string? name);
    [DllImport("user32.dll")] internal static extern IntPtr GetDC(IntPtr window);
    [DllImport("user32.dll")] internal static extern int ReleaseDC(IntPtr window, IntPtr dc);
    [DllImport("gdi32.dll")] internal static extern uint GetPixel(IntPtr dc, int x, int y);

    internal static IntPtr RootAt(PixelPoint p) => GetAncestor(WindowFromPoint(new Point(p.X, p.Y)), 2);
    internal static PixelRect WorkArea(IntPtr monitor)
    {
        var info = new MonitorInfo { Size = (uint)Marshal.SizeOf<MonitorInfo>() };
        return monitor != IntPtr.Zero && GetMonitorInfo(monitor, ref info) ? info.Work.Pixel : new(0, 0, 1280, 720);
    }
    internal static double Scale(IntPtr monitor)
    {
        try { return GetDpiForMonitor(monitor, 0, out var x, out _) == 0 && x > 0 ? x / 96.0 : 1; }
        catch { return 1; }
    }
}

// User picks the pet's center explicitly after an instruction countdown. Never
// infer the pet from a window title, process name alone or client-private APIs.
internal sealed class CalibratedTarget : IDisposable
{
    private readonly FileStream _verified;
    private readonly int _pid;
    private readonly DateTime _started;
    private readonly double _x, _y;
    private readonly int _dipSize;
    public IntPtr Window { get; }

    private CalibratedTarget(IntPtr window, int pid, DateTime started, FileStream verified, double x, double y, int dipSize)
    { Window = window; _pid = pid; _started = started; _verified = verified; _x = x; _y = y; _dipSize = dipSize; }

    public static CalibratedTarget? Capture(PixelPoint center, int dipSize)
    {
        var window = Native.RootAt(center);
        if (window == IntPtr.Zero || !Native.IsWindowVisible(window) || Native.IsIconic(window) ||
            Native.GetWindowThreadProcessId(window, out var pid) == 0 || pid == 0 ||
            !Native.GetWindowRect(window, out var r) || r.Pixel.Width <= 0 || r.Pixel.Height <= 0 ||
            !r.Pixel.Contains(center)) return null;
        FileStream? verified = null;
        try
        {
            using var process = Process.GetProcessById((int)pid);
            var started = process.StartTime;
            string? executable = process.MainModule?.FileName;
            verified = PublisherTrust.OpenVerified(executable, cli: false);
            if (verified is null || process.HasExited || Native.RootAt(center) != window ||
                Native.GetWindowThreadProcessId(window, out var actualPid) == 0 || actualPid != pid) return null;
            var result = new CalibratedTarget(window, (int)pid, started, verified,
                (center.X - r.Left) / (double)r.Pixel.Width, (center.Y - r.Top) / (double)r.Pixel.Height, Math.Clamp(dipSize, 48, 256));
            verified = null;
            return result;
        }
        catch { return null; }
        finally { verified?.Dispose(); }
    }

    // Validate process identity on each adapter tick. The verified file handle
    // remains open to prevent replacement for the lifetime of this calibration.
    public bool WindowMatches() => Native.IsWindow(Window) &&
        Native.GetWindowThreadProcessId(Window, out var pid) != 0 && pid == _pid;

    public PixelRect? Bounds()
    {
        if (!Native.IsWindow(Window) || !Native.IsWindowVisible(Window) || Native.IsIconic(Window) ||
            Native.GetWindowThreadProcessId(Window, out var pid) == 0 || pid != _pid ||
            !Native.GetWindowRect(Window, out var r) || r.Pixel.Width <= 0 || r.Pixel.Height <= 0) return null;
        try
        {
            using var process = Process.GetProcessById(_pid);
            if (process.StartTime != _started || process.HasExited ||
                !string.Equals(process.MainModule?.FileName, _verified.Name, StringComparison.OrdinalIgnoreCase)) return null;
        }
        catch { return null; }
        var center = new PixelPoint(r.Left + (int)Math.Round(r.Pixel.Width * _x), r.Top + (int)Math.Round(r.Pixel.Height * _y));
        if (!r.Pixel.Contains(center) || Native.RootAt(center) != Window) return null;
        double scale = Native.GetDpiForWindow(Window) / 96.0;
        if (scale <= 0) scale = 1;
        int w = (int)Math.Round(_dipSize * scale), h = (int)Math.Round(w * (208.0 / 192));
        var bounds = new PixelRect(center.X - w / 2, center.Y - h / 2, center.X - w / 2 + w, center.Y - h / 2 + h);
        return bounds;
    }

    // Optional, conservative bounded probe: query only small localized pixels
    // from the verified target's client DC, never a desktop screenshot.
    // Unknown/occluded/unreadable pixels are treated as occupied.
    public bool HeadOccupied(PixelRect pet)
    {
        var dc = Native.GetDC(Window);
        if (dc == IntPtr.Zero) return true;
        try
        {
            if (!Native.GetClientRect(Window, out var client)) return true;
            return PlacementPolicy.SampleHeadOccupied(pet,point=>
            {
                var p=new Native.Point(point.X,point.Y);
                if(Native.RootAt(point)!=Window || !Native.ScreenToClient(Window,ref p) || !client.Pixel.Contains(p.Pixel))
                    return null;
                return Native.GetPixel(dc,p.X,p.Y);
            });
        }
        finally { Native.ReleaseDC(Window, dc); }
    }

    public void Dispose() => _verified.Dispose();
}

internal sealed class MouseMonitor : IDisposable
{
    private readonly Native.HookProcedure _callback;
    private IntPtr _hook;
    private readonly ClickFilter _click = new();
    private readonly Func<(IntPtr Window, PixelRect? Pet)> _target;
    private readonly Action _show;
    private readonly Func<PixelPoint, bool> _pixelHit;
    public bool IsRunning => _hook != IntPtr.Zero;

    public MouseMonitor(Func<(IntPtr Window, PixelRect? Pet)> target, Action show, Func<PixelPoint, bool> pixelHit)
    {
        _target = target; _show = show; _pixelHit = pixelHit; _callback = OnHook;
        _hook = Native.SetWindowsHookEx(14, _callback, Native.GetModuleHandle(null), 0);
    }

    private IntPtr OnHook(int code, IntPtr wparam, IntPtr lparam)
    {
        try
        {
            if (code >= 0 && wparam.ToInt64() is 0x0200 or 0x0201 or 0x0202)
            {
                var info = Marshal.PtrToStructure<Native.MouseInfo>(lparam);
                var target = _target();
                bool hit = target.Pet is PixelRect pet && pet.Contains(info.Point.Pixel) && Native.RootAt(info.Point.Pixel) == target.Window && _pixelHit(info.Point.Pixel);
                // Ignore injected events; no event is ever suppressed or stored.
                if ((info.Flags & 1) == 0 && _click.Handle((int)wparam.ToInt64(), info.Point.Pixel, Environment.TickCount64, hit, 6))
                    _show();
            }
        }
        catch { _click.Reset(); }
        return Native.CallNextHookEx(_hook, code, wparam, lparam);
    }

    public void Dispose()
    {
        var hook = _hook; _hook = IntPtr.Zero;
        if (hook != IntPtr.Zero) Native.UnhookWindowsHookEx(hook);
        _click.Reset();
    }
}
