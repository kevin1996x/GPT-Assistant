namespace GptAssistant.Core;

public enum DesktopObservation { Verified, Absent, Unknown }
public static class RunMode
{
    public const string FollowCodex="followCodex",Independent="independent";
    // Old Windows versions were independent; invalid or missing choices keep that behavior.
    public static string Normalize(string? value)=>value==FollowCodex?FollowCodex:Independent;
}
public sealed class HostLifecycle
{
    private bool seen;
    private TimeSpan? absentSince;
    public void Reset(){seen=false;absentSince=null;}
    public bool ShouldExit(string mode,DesktopObservation observation,TimeSpan now)
    {
        if(RunMode.Normalize(mode)!=RunMode.FollowCodex){Reset();return false;}
        switch(observation)
        {
            case DesktopObservation.Verified:seen=true;absentSince=null;break;
            case DesktopObservation.Unknown:absentSince=null;break;
            case DesktopObservation.Absent:
                if(!seen)return false;
                if(absentSince is TimeSpan since&&now>=since&&now-since>=TimeSpan.FromSeconds(2))return true;
                if(absentSince is null||now<absentSince)absentSince=now;
                break;
        }
        return false;
    }
}


// Inspect the signed image's PE optional-header subsystem. The running CLI
// typically has IMAGE_SUBSYSTEM_WINDOWS_CUI (3); only GUI (2) qualifies.
public static class DesktopImage
{
    public static bool? IsGui(Stream stream)
    {
        try
        {
            using var reader=new BinaryReader(stream,System.Text.Encoding.UTF8,leaveOpen:true);
            stream.Position=0;
            if(reader.ReadUInt16()!=0x5A4D||stream.Length<64)return null;
            stream.Position=60;int pe=reader.ReadInt32();
            if(pe<64||pe>stream.Length-94)return null;
            stream.Position=pe;
            if(reader.ReadUInt32()!=0x4550)return null;
            stream.Position=pe+24;
            if(reader.ReadUInt16() is not (0x10b or 0x20b))return null;
            stream.Position=pe+24+68;return reader.ReadUInt16()==2;
        }
        catch{return null;}
    }
}
