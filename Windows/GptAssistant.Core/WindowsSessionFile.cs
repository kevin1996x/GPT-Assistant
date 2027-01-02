using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace GptAssistant.Core;

/// <summary>Windows-only filesystem trust boundary; does not attempt a weaker fallback on other OSes.</summary>
internal static class WindowsSessionFile
{
    private const uint GenericRead=0x80000000, ShareReadWriteDelete=7, OpenExisting=3;
    private const uint OpenReparsePoint=0x00200000, BackupSemantics=0x02000000, ReadAttributes=0x80, FileAttributeDirectory=0x10, FileAttributeReparsePoint=0x400;
    private const uint FileTypeDisk=1, DriveFixed=3;

    internal readonly record struct Identity(uint Volume,ulong FileIndex);
    [StructLayout(LayoutKind.Sequential)]
    private struct NativeFileTime {public uint Low,High;}
    [StructLayout(LayoutKind.Sequential)]
    private struct FileInfo
    {
        public uint Attributes;public NativeFileTime Created,Accessed,Written;
        public uint Volume,SizeHigh,SizeLow,Links,IndexHigh,IndexLow;
    }
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true,ExactSpelling=true)]
    private static extern SafeFileHandle CreateFileW(string name,uint desiredAccess,uint shareMode,IntPtr security,uint disposition,uint flags,IntPtr template);
    [DllImport("kernel32.dll",SetLastError=true)]
    private static extern uint GetFileType(SafeFileHandle file);
    [DllImport("kernel32.dll",SetLastError=true)]
    [return:MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle file,out FileInfo info);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true,ExactSpelling=true)]
    private static extern uint GetFinalPathNameByHandleW(SafeFileHandle file,StringBuilder path,uint size,uint flags);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,ExactSpelling=true)]
    private static extern uint GetDriveTypeW(string path);

    internal static bool ValidName(string path)
    {
        string name=Path.GetFileName(path);
        return name.StartsWith("rollout-",StringComparison.OrdinalIgnoreCase)&&name.EndsWith(".jsonl",StringComparison.OrdinalIgnoreCase)&&name.Length<=255;
    }
    internal static bool TryNormalize(string root,string candidate,out string path)
    {
        path="";
        try
        {
            if(!Path.IsPathFullyQualified(candidate)||candidate.Length>32760)return false;
            var full=Path.GetFullPath(candidate);
            var prefix=Path.TrimEndingDirectorySeparator(root)+Path.DirectorySeparatorChar;
            if(!full.StartsWith(prefix,OperatingSystem.IsWindows()?StringComparison.OrdinalIgnoreCase:StringComparison.Ordinal)||!ValidName(full))return false;
            if(OperatingSystem.IsWindows() && (full.Length<3||!char.IsAsciiLetter(full[0])||full[1]!=':'||full[2]!='\\'||full[2..].Contains(':')||full.Split('\\').Any(c=>c.EndsWith(' ')||c.EndsWith('.'))))return false;
            path=full;return true;
        }
        catch(ArgumentException){return false;}
        catch(NotSupportedException){return false;}
    }
    internal static bool SafeAncestors(string path,bool includeLast)
    {
        // Forbid UNC, device namespaces and redirected/reparse paths, including root itself.
        if(!OperatingSystem.IsWindows())return false;
        try
        {
            string? drive=Path.GetPathRoot(path);
            if(drive is null||drive.Length!=3||drive[1]!=':'||GetDriveTypeW(drive)!=DriveFixed)return false;
            string? current=includeLast?path:Path.GetDirectoryName(path);
            while(current is not null)
            {
                var attrs=File.GetAttributes(current);
                if((attrs&(FileAttributes.ReparsePoint|FileAttributes.Directory))!=FileAttributes.Directory)return false;
                current=Path.GetDirectoryName(current);
            }
            return true;
        }
        catch(IOException){return false;}
        catch(UnauthorizedAccessException){return false;}
        catch(ArgumentException){return false;}
    }

    private static string? FinalPath(SafeFileHandle handle)
    {
        var final=new StringBuilder(32768);
        uint size=GetFinalPathNameByHandleW(handle,final,(uint)final.Capacity,0);
        if(size==0||size>=final.Capacity)return null;
        string actual=final.ToString();
        return actual.StartsWith(@"\\?\",StringComparison.Ordinal)?actual[4..]:null;
    }

    internal static FileStream? Open(string root,string candidate,out Identity identity)
    {
        identity=default;
        if(!OperatingSystem.IsWindows()||!TryNormalize(root,candidate,out var path)||!SafeAncestors(root,true)||!SafeAncestors(path,false))return null;
        SafeFileHandle? handle=null;
        try
        {
            // Keep the verified root directory open during file validation. Its
            // final normalized name anchors case-sensitive as well as normal
            // Windows directories. Do not permit delete sharing on this handle.
            using var anchor=CreateFileW(root,ReadAttributes,3,IntPtr.Zero,OpenExisting,OpenReparsePoint|BackupSemantics,IntPtr.Zero);
            if(anchor.IsInvalid||!GetFileInformationByHandle(anchor,out var directoryInfo)||(directoryInfo.Attributes&(FileAttributeDirectory|FileAttributeReparsePoint))!=FileAttributeDirectory)return null;
            string? canonicalRoot=FinalPath(anchor);
            if(canonicalRoot is null)return null;
            handle=CreateFileW(path,GenericRead,ShareReadWriteDelete,IntPtr.Zero,OpenExisting,OpenReparsePoint,IntPtr.Zero);
            if(handle.IsInvalid||GetFileType(handle)!=FileTypeDisk||!GetFileInformationByHandle(handle,out var info)||info.Links!=1||(info.Attributes&(FileAttributeDirectory|FileAttributeReparsePoint))!=0)return null;
            string? actual=FinalPath(handle);
            if(actual is null||!string.Equals(actual,path,StringComparison.OrdinalIgnoreCase)||!SafeAncestors(path,false))return null;
            if(!actual.StartsWith(Path.TrimEndingDirectorySeparator(canonicalRoot)+Path.DirectorySeparatorChar,StringComparison.Ordinal))return null;
            if(info.Volume!=directoryInfo.Volume)return null;
            identity=new(info.Volume,((ulong)info.IndexHigh<<32)|info.IndexLow);
            var stream=new FileStream(handle,FileAccess.Read,4096,isAsync:false);
            handle=null;return stream;
        }
        catch(IOException){return null;}
        catch(UnauthorizedAccessException){return null;}
        catch(ArgumentException){return null;}
        finally{handle?.Dispose();}
    }
    // Fixed sibling of the already safe sessions root, not an arbitrary
    // caller-controlled filename. Recheck opened and named identity after
    // reading, including size/write stamp, volume, final path and hardlinks.
    internal static byte[]? ReadFixedIndex(string sessionsRoot,CancellationToken cancellation)
    {
        if(!OperatingSystem.IsWindows()||!Path.IsPathFullyQualified(sessionsRoot))return null;
        try
        {
            sessionsRoot=Path.TrimEndingDirectorySeparator(Path.GetFullPath(sessionsRoot));
            var parent=Path.GetDirectoryName(sessionsRoot);
            if(parent is null||!string.Equals(Path.GetFileName(sessionsRoot),"sessions",StringComparison.OrdinalIgnoreCase)||
                !string.Equals(Path.GetFileName(parent),".codex",StringComparison.OrdinalIgnoreCase)||
                !SafeAncestors(sessionsRoot,true)||!SafeAncestors(parent,true))return null;
            var path=Path.Combine(parent,"session_index.jsonl");
            cancellation.ThrowIfCancellationRequested();
            using var anchor=CreateFileW(parent,ReadAttributes,3,IntPtr.Zero,OpenExisting,OpenReparsePoint|BackupSemantics,IntPtr.Zero);
            if(anchor.IsInvalid||!GetFileInformationByHandle(anchor,out var directory)||(directory.Attributes&(FileAttributeDirectory|FileAttributeReparsePoint))!=FileAttributeDirectory)return null;
            var canonical=FinalPath(anchor);if(canonical is null)return null;
            using var handle=CreateFileW(path,GenericRead,ShareReadWriteDelete,IntPtr.Zero,OpenExisting,OpenReparsePoint,IntPtr.Zero);
            if(handle.IsInvalid||GetFileType(handle)!=FileTypeDisk||!GetFileInformationByHandle(handle,out var initial)||initial.Links!=1||
                (initial.Attributes&(FileAttributeDirectory|FileAttributeReparsePoint))!=0||initial.Volume!=directory.Volume||initial.SizeHigh!=0||
                initial.SizeLow>SessionTitleIndex.MaxBytes)return null;
            string expected=Path.Combine(canonical,"session_index.jsonl");
            if(FinalPath(handle)!=expected||!SafeAncestors(path,false))return null;
            using var stream=new FileStream(handle,FileAccess.Read,4096,isAsync:false);
            byte[] bytes=TokenHistory.ReadAt(stream,0,(int)initial.SizeLow,cancellation);
            static bool Same(FileInfo a,FileInfo b)=>a.Volume==b.Volume&&a.IndexLow==b.IndexLow&&a.IndexHigh==b.IndexHigh&&
                a.SizeLow==b.SizeLow&&a.SizeHigh==b.SizeHigh&&a.Written.Low==b.Written.Low&&a.Written.High==b.Written.High&&
                b.Links==1&&(b.Attributes&(FileAttributeDirectory|FileAttributeReparsePoint))==0;
            if(bytes.Length!=initial.SizeLow||!GetFileInformationByHandle(stream.SafeFileHandle,out var final)||!Same(initial,final)||
                FinalPath(stream.SafeFileHandle)!=expected||!SafeAncestors(sessionsRoot,true))return null;
            using var named=CreateFileW(path,ReadAttributes,ShareReadWriteDelete,IntPtr.Zero,OpenExisting,OpenReparsePoint,IntPtr.Zero);
            if(named.IsInvalid||!GetFileInformationByHandle(named,out var namedInfo)||!Same(initial,namedInfo)||FinalPath(named)!=expected)return null;
            cancellation.ThrowIfCancellationRequested();return bytes;
        }
        catch(IOException){return null;}catch(UnauthorizedAccessException){return null;}catch(ArgumentException){return null;}catch(NotSupportedException){return null;}
    }
}
