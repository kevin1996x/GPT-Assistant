using System.Diagnostics;
using System.Runtime.InteropServices;

namespace GptAssistant.Core;

public static class WindowsUpdateTrust
{
    public const string WorkerName="GptAssistant.UpdateWorker.exe";
    public static UpdatePlatform Platform=>RuntimeInformation.ProcessArchitecture switch
    {
        Architecture.X64=>UpdatePlatform.WindowsX64,Architecture.Arm64=>UpdatePlatform.WindowsArm64,
        _=>throw new PlatformNotSupportedException()
    };
    public static string Worker(string app)=>Path.Combine(app,"Updater",WorkerName);
    public static string LocalData=>Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
    public static string Stage(string id)
    {
        if(!Guid.TryParseExact(id,"N",out var parsed)||parsed.ToString("N")!=id)throw new InvalidDataException("Invalid stage ID");
        return Path.Combine(PortableUpdate.UpdatesDirectory(LocalData),id);
    }
    public static bool Authenticode(string file)
    {
        if(!OperatingSystem.IsWindows())return false;
        try
        {
            var info=new FileInfo(file);
            if(!info.Exists||(info.Attributes&FileAttributes.ReparsePoint)!=0)return false;
            PortableUpdate.RequireDirectory(info.DirectoryName!);
            string powershell=Path.Combine(Environment.SystemDirectory,"WindowsPowerShell","v1.0","powershell.exe");
            var start=new ProcessStartInfo(powershell){UseShellExecute=false,CreateNoWindow=true};
            foreach(var arg in new[]{"-NoProfile","-NonInteractive","-Command","if ((Microsoft.PowerShell.Security\\Get-AuthenticodeSignature -LiteralPath $env:GPT_UPDATE_TARGET).Status -eq 'Valid') { exit 0 } else { exit 1 }"})
                start.ArgumentList.Add(arg);
            start.Environment["GPT_UPDATE_TARGET"]=file;
            start.Environment["PSModulePath"]=Path.Combine(Environment.SystemDirectory,"WindowsPowerShell","v1.0","Modules");
            using var process=Process.Start(start);
            if(process is null)return false;
            if(!process.WaitForExit(30000)){process.Kill();return false;}
            return process.ExitCode==0;
        }
        catch{return false;}
    }
    // HttpClient does not guarantee a Windows Attachment/Internet zone ADS.
    // Never remove or downgrade an existing marker; unknown content fails closed.
    private static readonly byte[] InternetMarker=System.Text.Encoding.ASCII.GetBytes("[ZoneTransfer]\r\nZoneId=3\r\n");
    private static bool SafeZipPath(string archive)
    {
        if(!OperatingSystem.IsWindows()||!Path.IsPathFullyQualified(archive)||!archive.EndsWith(".zip",StringComparison.OrdinalIgnoreCase)||
            archive.StartsWith(@"\",StringComparison.Ordinal)||archive.StartsWith("/",StringComparison.Ordinal))return false;
        var file=new FileInfo(archive);
        if(!file.Exists||(file.Attributes&FileAttributes.ReparsePoint)!=0)return false;
        PortableUpdate.RequireDirectory(file.DirectoryName!);return true;
    }
    public static bool HasInternetZone(string archive)
    {
        try
        {
            if(!SafeZipPath(archive))return false;
            using var stream=new FileStream(archive+":Zone.Identifier",FileMode.Open,FileAccess.Read,FileShare.Read);
            if(stream.Length!=InternetMarker.Length)return false;
            byte[] actual=new byte[InternetMarker.Length];stream.ReadExactly(actual);
            return actual.AsSpan().SequenceEqual(InternetMarker);
        }
        catch{return false;}
    }
    public static bool TryMarkInternetZone(string archive)
    {
        try
        {
            if(!SafeZipPath(archive))return false;
            if(HasInternetZone(archive))return true;
            // CreateNew cannot replace a different or more restrictive zone.
            using(var stream=new FileStream(archive+":Zone.Identifier",FileMode.CreateNew,FileAccess.Write,FileShare.None))
            {stream.Write(InternetMarker);stream.Flush(flushToDisk:true);}
            return HasInternetZone(archive);
        }
        catch{return false;}
    }

    public static bool Identity(string file,ReleaseVersion expected,UpdatePlatform platform)
    {
        try
        {
            var info=new FileInfo(file);
            if(!info.Exists||(info.Attributes&FileAttributes.ReparsePoint)!=0)return false;
            PortableUpdate.RequireDirectory(info.DirectoryName!);
            var version=FileVersionInfo.GetVersionInfo(file);
            if(version.FileMajorPart!=expected.Major||version.FileMinorPart!=expected.Minor||version.FileBuildPart!=expected.Patch)return false;
            using var stream=new FileStream(file,FileMode.Open,FileAccess.Read,FileShare.Read);
            using var reader=new BinaryReader(stream);
            if(reader.ReadUInt16()!=0x5a4d||stream.Length<64)return false;
            stream.Position=60;int pe=reader.ReadInt32();
            if(pe<64||pe>stream.Length-6)return false;
            stream.Position=pe;
            return reader.ReadUInt32()==0x4550&&reader.ReadUInt16()==(platform==UpdatePlatform.WindowsX64?0x8664:0xaa64);
        }
        catch{return false;}
    }
    public static bool CanInstall(ReleaseVersion current)
    {
        try
        {
            return OperatingSystem.IsWindows()&&UpdateManifest.PinnedKey.Length==65&&Environment.ProcessPath is string path&&
                PortableUpdate.SamePath(path,PortableUpdate.Executable(PortableUpdate.ManagedDirectory(LocalData)))&&
                Identity(path,current,Platform)&&File.Exists(Worker(PortableUpdate.ManagedDirectory(LocalData)));
        }
        catch{return false;}
    }
    public static string CreateStage()
    {
        if(UpdateManifest.PinnedKey.Length!=65)throw new InvalidDataException("No production key");
        string local=LocalData;PortableUpdate.RequireDirectory(local);
        string parent=Path.Combine(local,"GPT Assistant");
        Directory.CreateDirectory(parent);PortableUpdate.RequireDirectory(parent);
        string updates=PortableUpdate.UpdatesDirectory(local);
        Directory.CreateDirectory(updates);PortableUpdate.RequireDirectory(updates);
        string id=Guid.NewGuid().ToString("N");Directory.CreateDirectory(Stage(id));return id;
    }
    public static Process Launch(string id,ReleaseVersion current,ReleaseVersion target)
    {
        if(!CanInstall(current))throw new InvalidDataException("Unmanaged or unsigned update configuration");
        string stage=Stage(id);PortableUpdate.RequireDirectory(stage);
        string app=PortableUpdate.ManagedDirectory(LocalData),worker=Worker(app),copy=Path.Combine(stage,WorkerName);
        if(!Authenticode(PortableUpdate.Executable(app))||!Identity(worker,current,Platform)||!Authenticode(worker))
            throw new InvalidDataException("Current update worker not trusted by Windows");
        File.Copy(worker,copy);
        if(!Authenticode(copy))throw new InvalidDataException("Copied worker not trusted");
        using var self=Process.GetCurrentProcess();
        var start=new ProcessStartInfo(copy){UseShellExecute=false,CreateNoWindow=true};
        foreach(string arg in new[]{id,self.Id.ToString(System.Globalization.CultureInfo.InvariantCulture),
            self.StartTime.ToUniversalTime().Ticks.ToString(System.Globalization.CultureInfo.InvariantCulture),current.ToString(),target.ToString()})
            start.ArgumentList.Add(arg);
        return Process.Start(start)??throw new IOException("Worker did not start");
    }
}
