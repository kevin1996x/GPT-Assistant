using System.IO.Compression;

namespace GptAssistant.Core;

/// An unattended update is allowed only in the dedicated application directory.
/// Files in arbitrary Downloads/shared directories are never renamed or removed.
public static class PortableUpdate
{
    public static string ManagedDirectory(string localAppData)=>Path.Combine(localAppData,"GPT Assistant","Application");
    public static string UpdatesDirectory(string localAppData)=>Path.Combine(localAppData,"GPT Assistant","Updates");
    public static string Executable(string directory)=>Path.Combine(directory,"GptAssistant.Windows.exe");
    public static bool SamePath(string a,string b)=>string.Equals(Path.GetFullPath(a).TrimEnd(Path.DirectorySeparatorChar),
        Path.GetFullPath(b).TrimEnd(Path.DirectorySeparatorChar),OperatingSystem.IsWindows()?StringComparison.OrdinalIgnoreCase:StringComparison.Ordinal);
    public static void RequireDirectory(string path)
    {
        for(DirectoryInfo? d=new(Path.GetFullPath(path));d is not null;d=d.Parent)
            if(!d.Exists||(d.Attributes&FileAttributes.ReparsePoint)!=0)throw new InvalidDataException("Unsafe directory");
    }
    public static byte[] ReadProof(string path,int limit)
    {
        var file=new FileInfo(path);
        if(!file.Exists||file.Length<1||file.Length>limit||(file.Attributes&FileAttributes.ReparsePoint)!=0)throw new InvalidDataException("Invalid proof");
        RequireDirectory(file.DirectoryName!);
        using var input=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read);
        if(input.Length<1||input.Length>limit)throw new InvalidDataException("Invalid proof");
        byte[] bytes=new byte[(int)input.Length];input.ReadExactly(bytes);
        return bytes;
    }
    // ZIP paths are validated before a single file is written. Extraction uses
    // explicit validated central-directory names, never filenames from local headers.
    public static void Extract(string archive,string destination)
    {
        RequireDirectory(destination);
        if(Directory.EnumerateFileSystemEntries(destination).Any())throw new InvalidDataException("Destination not empty");
        using var input=new FileStream(archive,FileMode.Open,FileAccess.Read,FileShare.Read);
        using var zip=new ZipArchive(input,ZipArchiveMode.Read);
        var plan=Plan(zip,requireWorker:true);
        foreach(var item in plan)
        {
            string target=Path.Combine(destination,item.Name.Replace('/',Path.DirectorySeparatorChar));
            if(item.Directory){Directory.CreateDirectory(target);continue;}
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            using var source=item.Entry.Open();
            using var output=new FileStream(target,FileMode.CreateNew,FileAccess.Write,FileShare.None);
            byte[] buffer=new byte[1024*1024];long size=0;int n;
            while((n=source.Read(buffer,0,buffer.Length))!=0)
            {
                size+=n;if(size>item.Entry.Length)throw new InvalidDataException("ZIP entry oversized");
                output.Write(buffer,0,n);
            }
            if(size!=item.Entry.Length)throw new InvalidDataException("ZIP entry truncated");
        }
    }
    // The same central-directory path/type/size safety plan is used for a
    // portable manual release; unlike the unattended path it needs no worker.
    private static List<(ZipArchiveEntry Entry,string Name,bool Directory)> Plan(ZipArchive zip,bool requireWorker)
    {
        if(zip.Entries.Count is <1 or >10000)throw new InvalidDataException("Entry count");
        var names=new Dictionary<string,bool>(StringComparer.OrdinalIgnoreCase);
        var plan=new List<(ZipArchiveEntry Entry,string Name,bool Directory)>();
        long total=0;
        foreach(var entry in zip.Entries)
        {
            string text=entry.FullName;
            bool directory=text.EndsWith('/');
            string name=directory?text[..^1]:text;
            var parts=name.Split('/');
            if(name.Length is <1 or >1024||parts.Any(p=>p.Length is <1 or >255||p is "." or ".."||
                p.EndsWith('.')||p.EndsWith(' ')||p.Any(c=>char.IsControl(c)||"\\:\"<>|?*".Contains(c))||
                DeviceName(p)))throw new InvalidDataException("Unsafe ZIP path");
            name=name.Normalize();
            int mode=(entry.ExternalAttributes>>16)&0xf000;
            if(mode!=0&&mode!=(directory?0x4000:0x8000))throw new InvalidDataException("Unsafe ZIP type");
            if((entry.ExternalAttributes&(int)FileAttributes.ReparsePoint)!=0||
                (directory&&entry.Length!=0)||entry.Length<0||entry.Length>1024L*1024*1024||
                total+entry.Length>3L*1024*1024*1024||!names.TryAdd(name,directory))throw new InvalidDataException("ZIP size, duplicate or type");
            total+=entry.Length;plan.Add((entry,name,directory));
        }
        foreach(string name in names.Keys)
        {
            int slash=name.LastIndexOf('/');
            while(slash>=0)
            {
                if(names.TryGetValue(name[..slash],out bool dir)&&!dir)throw new InvalidDataException("ZIP file ancestor");
                slash=slash>0?name.LastIndexOf('/',slash-1):-1;
            }
        }
        if(!names.TryGetValue("GptAssistant.Windows.exe",out bool appDir)||appDir||
           (requireWorker&&(!names.TryGetValue("Updater/GptAssistant.UpdateWorker.exe",out bool workerDir)||workerDir)))
            throw new InvalidDataException("Required update files absent");
        return plan;
    }

    private static FileStream OpenManualArchive(string archive)
    {
        if(!Path.IsPathFullyQualified(archive)||!archive.EndsWith(".zip",StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Not a portable ZIP path");
        var info=new FileInfo(archive);
        if(!info.Exists||info.Length<1||info.Length>500L*1024*1024||(info.Attributes&FileAttributes.ReparsePoint)!=0)
            throw new InvalidDataException("Unsafe portable ZIP");
        RequireDirectory(info.DirectoryName!);
        return new FileStream(archive,FileMode.Open,FileAccess.Read,FileShare.Read);
    }
    public static bool ManualStructureValid(string archive)
    {
        try
        {
            using var input=OpenManualArchive(archive);
            using var zip=new ZipArchive(input,ZipArchiveMode.Read);
            _=Plan(zip,requireWorker:false);return true;
        }
        catch(Exception e) when(e is IOException or InvalidDataException or UnauthorizedAccessException or ArgumentException or NotSupportedException)
        {return false;}
    }

    /// Manual ZIP preflight never runs a file or extracts the whole archive.
    /// Inspect only the exact root executable, with a bounded read, then read
    /// numeric file/product versions from its PE resources without writing it.
    public static void ValidateManualArchive(string archive,ReleaseVersion target,UpdatePlatform platform,CancellationToken cancellation=default)
    {
        cancellation.ThrowIfCancellationRequested();
        if(platform is not (UpdatePlatform.WindowsX64 or UpdatePlatform.WindowsArm64 or UpdatePlatform.WindowsX64Lite))throw new InvalidDataException("Not a Windows release");
        using var input=OpenManualArchive(archive);
        using var zip=new ZipArchive(input,ZipArchiveMode.Read);
        var plan=Plan(zip,requireWorker:false);
        cancellation.ThrowIfCancellationRequested();
        var app=plan.Single(item=>item.Name.Equals("GptAssistant.Windows.exe",StringComparison.OrdinalIgnoreCase));
        if(app.Directory||app.Entry.Length is <1 or >16*1024*1024)throw new InvalidDataException("Main executable length");
        byte[] bytes=new byte[(int)app.Entry.Length];
        using(var source=app.Entry.Open())
        {
            int read=0;
            while(read<bytes.Length)
            {
                cancellation.ThrowIfCancellationRequested();
                int n=source.Read(bytes,read,Math.Min(65536,bytes.Length-read));
                if(n==0)throw new InvalidDataException("Main executable truncated");
                read+=n;
            }
            if(source.ReadByte()!=-1)throw new InvalidDataException("Main executable oversized");
        }
        try
        {
            using var image=new System.Reflection.PortableExecutable.PEReader(new MemoryStream(bytes,false));
            var headers=image.PEHeaders;
            var machine=platform is UpdatePlatform.WindowsX64 or UpdatePlatform.WindowsX64Lite?
                System.Reflection.PortableExecutable.Machine.Amd64:System.Reflection.PortableExecutable.Machine.Arm64;
            if(headers.CoffHeader.Machine!=machine||
                headers.PEHeader?.Magic!=System.Reflection.PortableExecutable.PEMagic.PE32Plus||
                headers.PEHeader.Subsystem!=System.Reflection.PortableExecutable.Subsystem.WindowsGui||
                (headers.CoffHeader.Characteristics&System.Reflection.PortableExecutable.Characteristics.Dll)!=0)
                throw new InvalidDataException("Main executable architecture/type mismatch");
            ValidateFixedVersions(image,target,cancellation);
        }
        catch(Exception error) when(error is BadImageFormatException or ArgumentOutOfRangeException or OverflowException)
        {throw new InvalidDataException("Main executable is not a valid PE",error);}
        var config=plan.SingleOrDefault(item=>item.Name.Equals("GptAssistant.Windows.runtimeconfig.json",StringComparison.OrdinalIgnoreCase));
        if(config.Entry is null||config.Directory||config.Entry.Length is <1 or >65536)
            throw new InvalidDataException("Missing runtime configuration");
        byte[] metadata=new byte[(int)config.Entry.Length];
        using(var source=config.Entry.Open()){source.ReadExactly(metadata);if(source.ReadByte()!=-1)throw new InvalidDataException("Runtime configuration length");}
        RuntimeEdition.Validate(platform,metadata,plan.Where(item=>!item.Directory&&item.Entry.Length>0).Select(item=>item.Name));
        cancellation.ThrowIfCancellationRequested();
    }

    // The native Win32 fixed version resource contains the exact four-part
    // numeric file and product versions. PEReader exposes only bounded section
    // data, so this check is independent of Windows FileVersionInfo and cannot
    // load or execute a candidate. Require every RT_VERSION resource to agree.
    private static void ValidateFixedVersions(System.Reflection.PortableExecutable.PEReader image,ReleaseVersion target,CancellationToken cancellation)
    {
        if(target.Major is <0 or >65535||target.Minor is <0 or >65535||target.Patch is <0 or >65535)
            throw new InvalidDataException("Target outside PE version range");
        var directory=image.PEHeaders.PEHeader!.ResourceTableDirectory;
        if(directory.RelativeVirtualAddress<=0||directory.Size is <16 or >4*1024*1024)
            throw new InvalidDataException("Invalid PE version resource directory");
        var table=image.GetSectionData(directory.RelativeVirtualAddress).GetContent(0,directory.Size).AsSpan();
        var roots=ResourceEntries(table,0,512).Where(e=>e.Name==16).ToArray(); // RT_VERSION
        if(roots.Length!=1)throw new InvalidDataException("Missing or ambiguous RT_VERSION");
        var names=ResourceEntries(table,ResourceDirectoryOffset(roots[0].Target),64);
        int found=0;
        uint expectedMS=((uint)target.Major<<16)|(uint)target.Minor,expectedLS=(uint)target.Patch<<16;
        var expectedKey=System.Text.Encoding.Unicode.GetBytes("VS_VERSION_INFO\0");
        foreach(var name in names)
        foreach(var lang in ResourceEntries(table,ResourceDirectoryOffset(name.Target),64))
        {
            cancellation.ThrowIfCancellationRequested();
            if(++found>64||(lang.Target&0x80000000u)!=0)throw new InvalidDataException("Invalid version resource language");
            int offset=checked((int)lang.Target);
            uint rva=ReadU32(table,offset),size=ReadU32(table,offset+4);
            if(offset>table.Length-16||rva==0||rva>int.MaxValue||size is <52 or >131072)
                throw new InvalidDataException("Invalid version resource data");
            var data=image.GetSectionData((int)rva).GetContent(0,(int)size).AsSpan();
            int length=ReadU16(data,0),valueLength=ReadU16(data,2),type=ReadU16(data,4);
            int start=(6+expectedKey.Length+3)&~3;
            if(length>data.Length||length<start+52||valueLength!=52||type!=0||
                !data.Slice(6,expectedKey.Length).SequenceEqual(expectedKey))
                throw new InvalidDataException("Invalid fixed version record");
            var fixedInfo=data.Slice(start,52);
            if(ReadU32(fixedInfo,0)!=0xFEEF04BD||ReadU32(fixedInfo,4)!=0x00010000||
               ReadU32(fixedInfo,8)!=expectedMS||ReadU32(fixedInfo,12)!=expectedLS||
               ReadU32(fixedInfo,16)!=expectedMS||ReadU32(fixedInfo,20)!=expectedLS)
                throw new InvalidDataException("Main executable version mismatch");
        }
        if(found==0)throw new InvalidDataException("No fixed version record");
    }
    private static int ResourceDirectoryOffset(uint offset)
    {
        if((offset&0x80000000u)==0)throw new InvalidDataException("Resource directory expected");
        return checked((int)(offset&0x7fffffffu));
    }
    private static List<(uint Name,uint Target)> ResourceEntries(ReadOnlySpan<byte> data,int offset,int maximum)
    {
        if(offset<0||offset>data.Length-16)throw new InvalidDataException("Resource directory outside image");
        int count=ReadU16(data,offset+12)+ReadU16(data,offset+14);
        if(count<1||count>maximum||count>(data.Length-offset-16)/8)
            throw new InvalidDataException("Resource entry count");
        var entries=new List<(uint,uint)>(count);
        for(int i=0;i<count;i++)
        {int at=offset+16+i*8;entries.Add((ReadU32(data,at),ReadU32(data,at+4)));}
        return entries;
    }
    private static ushort ReadU16(ReadOnlySpan<byte> data,int offset)
    {
        if(offset<0||offset>data.Length-2)throw new InvalidDataException("Resource bounds");
        return System.Buffers.Binary.BinaryPrimitives.ReadUInt16LittleEndian(data.Slice(offset,2));
    }
    private static uint ReadU32(ReadOnlySpan<byte> data,int offset)
    {
        if(offset<0||offset>data.Length-4)throw new InvalidDataException("Resource bounds");
        return System.Buffers.Binary.BinaryPrimitives.ReadUInt32LittleEndian(data.Slice(offset,4));
    }

    private static bool DeviceName(string component)
    {
        string stem=component.Split('.')[0].TrimEnd(' ').ToUpperInvariant();
        return stem is "CON" or "PRN" or "AUX" or "NUL" or "CONIN$" or "CONOUT$"||
            (stem.Length==4&&(stem.StartsWith("COM")||stem.StartsWith("LPT"))&&"123456789¹²³".Contains(stem[3]));
    }
    public static string Prepare(string stage,ReleaseVersion current,ReleaseVersion target,byte[] key,UpdatePlatform platform)
    {
        RequireDirectory(stage);
        string verified=Path.Combine(stage,"verified");RequireDirectory(verified);
        var asset=UpdateManifest.Verify(ReadProof(Path.Combine(verified,"update-manifest.json"),65536),
            ReadProof(Path.Combine(verified,"update-manifest.sig"),144),key,target,current,0,platform)
            ??throw new InvalidDataException("Signed manifest verification failed");
        string work=Path.Combine(stage,"validated"),candidate=Path.Combine(stage,"candidate");
        if(Directory.Exists(work)||Directory.Exists(candidate))throw new InvalidDataException("Existing transaction preserved");
        Directory.CreateDirectory(work);Directory.CreateDirectory(candidate);
        try {Extract(asset.VerifiedCopy(Path.Combine(verified,asset.Filename),work),candidate);return candidate;}
        catch {Directory.Delete(candidate,true);throw;}
        finally {Directory.Delete(work,true);}
    }
    // Two same-volume atomic renames, retaining the entire original rather
    // than deleting unknown portable contents. No user settings/registry edits.
    public static void Swap(string application,string candidate,string backup,string failed,
        Func<string,bool> startAndConfirm,Action restoreOld)
    {
        RequireDirectory(application);RequireDirectory(candidate);RequireDirectory(Path.GetDirectoryName(backup)!);
        if(Directory.Exists(backup)||File.Exists(backup)||Directory.Exists(failed)||File.Exists(failed))throw new InvalidDataException("Backup path occupied");
        bool moved=false,replaced=false;
        try
        {
            Directory.Move(application,backup);moved=true;
            Directory.Move(candidate,application);replaced=true;
            if(!startAndConfirm(Executable(application)))throw new IOException("New application startup failed");
        }
        catch
        {
            // The caller must terminate only the new process it owns before
            // returning failure. If sharing prevents restoration, retain all
            // recovery directories and throw the exact failure.
            if(replaced)Directory.Move(application,failed);
            if(moved){Directory.Move(backup,application);restoreOld();}
            throw;
        }
    }
}
