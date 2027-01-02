using System.Security.Cryptography;
using System.Text.Json;

namespace GptAssistant.Core;

public sealed record PlusWindowCapture(Guid Generation,DateTimeOffset Reset,DateTimeOffset From,DateTimeOffset To,string Fingerprint);
public sealed record PlusWindowSample(DateTimeOffset Reset,DateTimeOffset Completed,long? Tokens);
public sealed record PlusWindowUsageSummary(IReadOnlyList<PlusWindowSample> Windows)
{
    public int Samples=>Windows.Count(w=>w.Tokens.HasValue);
    public decimal? Average=>Samples>0?Windows.Where(w=>w.Tokens.HasValue).Average(w=>(decimal)w.Tokens!.Value):null;
}
/// <summary>Records only a real observed low→full transition in a verified Plus window.
/// A missing interval is never an account-wide Token estimate. No session IDs or text are stored.</summary>
public sealed class PlusWindowUsageStore
{
    private static readonly TimeSpan Period=TimeSpan.FromHours(5),Jitter=TimeSpan.FromSeconds(120);
    private const int MaximumBytes=65536,MaximumWindows=512,RetainedDays=90;
    private sealed class State
    {
        public int Version {get;set;}=1;
        public string Salt {get;set;}="";
        public string Tag {get;set;}="";
        public List<PlusWindowSample> Windows {get;set;}=[];
    }
    private readonly string file;
    private readonly TimeZoneInfo zone;
    private readonly object gate=new();
    private string? account;
    private DateTimeOffset? reset,first,last;
    private PlusWindowCapture? pending;
    public PlusWindowUsageStore(string? filePath=null,TimeZoneInfo? zone=null)
    {
        var path=Path.GetFullPath(filePath??Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"GPT Assistant","plus-window-token-v1.json"));
        file=OperatingSystem.IsMacOS()&&(path.StartsWith("/var/",StringComparison.Ordinal)||path.StartsWith("/tmp/",StringComparison.Ordinal))?"/private"+path:path;
        this.zone=zone??TimeZoneInfo.Local;
    }
    private static bool Hex(string? s,int n)=>s?.Length==n&&s.All(Uri.IsHexDigit);
    private static bool Valid(DateTimeOffset t)=>t.Year is >=1970 and <=2099;
    private static bool Same(DateTimeOffset a,DateTimeOffset b)=>(a-b).Duration()<=Jitter;
    private static string Tag(string salt,string fingerprint)=>Convert.ToHexString(HMACSHA256.HashData(Convert.FromHexString(salt),Convert.FromHexString(fingerprint)));
    private static bool Match(State s,string fingerprint)=>Hex(s.Salt,32)&&Hex(s.Tag,64)&&
        CryptographicOperations.FixedTimeEquals(Convert.FromHexString(s.Tag),Convert.FromHexString(Tag(s.Salt,fingerprint)));
    private static State New(string fingerprint)
    {var salt=Convert.ToHexString(RandomNumberGenerator.GetBytes(16));return new(){Salt=salt,Tag=Tag(salt,fingerprint)};}
    private int FileStatus(bool oversized=false)
    {
        try {var attrs=File.GetAttributes(file);return (attrs&(FileAttributes.Directory|FileAttributes.ReparsePoint))!=0||!oversized&&new FileInfo(file).Length>MaximumBytes?-1:1;}
        catch(Exception e)when(e is FileNotFoundException or DirectoryNotFoundException){return 0;}
        catch{return -1;}
    }
    private State? Load()
    {
        if(!PlusExhaustionStore.SafeDirectories(Path.GetDirectoryName(file)!,false)||FileStatus()!=1)return null;
        try
        {
            using var stream=new FileStream(file,FileMode.Open,FileAccess.Read,FileShare.Read);
            if(stream.Length>MaximumBytes)return null;
            var data=new byte[MaximumBytes+1];int n=0,k;
            while(n<data.Length&&(k=stream.Read(data,n,data.Length-n))>0)n+=k;
            if(n>MaximumBytes)return null;
            var s=JsonSerializer.Deserialize<State>(data.AsSpan(0,n));
            if(s is null||s.Version!=1||!Hex(s.Salt,32)||!Hex(s.Tag,64)||s.Windows is null||s.Windows.Count>MaximumWindows)return null;
            DateTimeOffset? prior=null;
            foreach(var w in s.Windows)
            {
                if(w is null||!Valid(w.Reset)||!Valid(w.Completed)||w.Completed>=w.Reset||w.Reset-w.Completed>Period+Jitter||
                    w.Tokens is <0||prior is {} p&&(w.Reset<=p||Same(w.Reset,p)))return null;
                prior=w.Reset;
            }
            return s;
        }catch{return null;}
    }
    private bool Save(State s)
    {
        string directory=Path.GetDirectoryName(file)!;
        if(!PlusExhaustionStore.SafeDirectories(directory,true)||FileStatus()<0)return false;
        string temp=Path.Combine(directory,".plus-window-"+Guid.NewGuid().ToString("N"));
        try {
            byte[] bytes=JsonSerializer.SerializeToUtf8Bytes(s);if(bytes.Length>MaximumBytes)return false;
            var options=new FileStreamOptions{Mode=FileMode.CreateNew,Access=FileAccess.Write,Share=FileShare.None};
            if(!OperatingSystem.IsWindows())options.UnixCreateMode=UnixFileMode.UserRead|UnixFileMode.UserWrite;
            using(var stream=new FileStream(temp,options)){stream.Write(bytes);stream.Flush(true);}
            if(FileStatus()<0||!PlusExhaustionStore.SafeDirectories(directory,false))return false;
            File.Move(temp,file,true);return true;
        }catch{return false;}
        finally{try{File.Delete(temp);}catch{}}
    }
    private DateOnly Day(DateTimeOffset t)=>DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(t,zone).DateTime);
    private void ResetCandidate(){account=null;reset=null;first=null;last=null;pending=null;}
    public void Cancel(){lock(gate)ResetCandidate();}
    public PlusWindowCapture? Observe(bool authorized,string? plan,string? fingerprint,int? minutes,double? used,DateTimeOffset? resetsAt,DateTimeOffset now)
    {
        lock(gate)
        {
            if(!authorized||!string.Equals(plan?.Trim(),"plus",StringComparison.OrdinalIgnoreCase)||!Hex(fingerprint,64)||minutes!=300||
                used is not double percent||!double.IsFinite(percent)||percent<0||resetsAt is not DateTimeOffset end||
                !Valid(now)||!Valid(end)||end<=now||end-now>Period+Jitter){ResetCandidate();return null;}
            if(account!=fingerprint||last is {} prev&&now<prev||reset is {} old&&!Same(end,old))
                ResetCandidate();
            if(account==null){account=fingerprint;reset=end;}
            last=now;
            if(percent<100)
            {
                if(pending is null)first??=now>end-Period?now:end-Period;
                return null;
            }
            if(first is not {} start||pending!=null)return null;
            first=null;
            if(start>now)return null;
            var status=FileStatus();var state=Load();
            if(status!=0&&state is null)return null; // corrupt or unsafe data fail closed
            if(state!=null&&Match(state,fingerprint!)&&state.Windows.Any(w=>Same(w.Reset,end)))return null;
            pending=new(Guid.NewGuid(),end,start,now,fingerprint!);return pending;
        }
    }
    public bool SaveCompleted(PlusWindowCapture capture,AccountedUsage usage)
    {
        lock(gate)
        {
            if(pending!=capture||account!=capture.Fingerprint)return false;
            pending=null;
            var status=FileStatus();var s=Load();
            if(s is null&&status!=0)return false;
            if(s is null||!Match(s,capture.Fingerprint))s=New(capture.Fingerprint);
            var cutoff=Day(capture.To).AddDays(1-RetainedDays);
            s.Windows.RemoveAll(w=>Day(w.Completed)<cutoff);
            if(s.Windows.Any(w=>Same(w.Reset,capture.Reset))||s.Windows.Count>=MaximumWindows)return false;
            s.Windows.Add(new(capture.Reset,capture.To,usage.Total is >=0?usage.Total:null));
            s.Windows.Sort((a,b)=>a.Reset.CompareTo(b.Reset));
            return Save(s);
        }
    }
    public PlusWindowUsageSummary? Summary(int days,DateTimeOffset now,bool authorized,string? fingerprint)
    {
        if(!authorized||!Hex(fingerprint,64)||days is not (7 or 30 or 60 or 90)||!Valid(now))return null;
        lock(gate)
        {
            var s=Load();if(s is null||!Match(s,fingerprint!))return null;
            var today=Day(now);var cutoff=today.AddDays(1-days);
            if(s.Windows.RemoveAll(w=>Day(w.Completed)<today.AddDays(1-RetainedDays))>0)Save(s);
            return new(s.Windows.Where(w=>Day(w.Completed)>=cutoff&&Day(w.Completed)<=today&&w.Completed<=now).ToArray());
        }
    }
    public bool Clear()
    {
        lock(gate)
        {
            ResetCandidate();if(!PlusExhaustionStore.SafeDirectories(Path.GetDirectoryName(file)!,false))return false;
            var status=FileStatus(true);if(status==0)return true;if(status!=1)return false;
            try{File.Delete(file);return true;}catch{return false;}
        }
    }
}
