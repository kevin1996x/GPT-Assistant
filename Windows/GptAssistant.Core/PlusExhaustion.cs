using System.Text.Json;
using System.Security.Cryptography;

namespace GptAssistant.Core;

/// <summary>Observed locally; null means that no valid sample was observed that day.</summary>
public sealed record PlusExhaustionDay(DateOnly Date,int? Count);
public sealed record PlusExhaustionSummary(IReadOnlyList<PlusExhaustionDay> Days)
{
    public int RequestedDays=>Days.Count;
    public int ObservedDays=>Days.Count(day=>day.Count.HasValue);
    public int? KnownTotal=>ObservedDays==0?null:Days.Sum(day=>day.Count??0);
    public decimal? ObservedDailyAverage=>ObservedDays==0?null:(decimal)KnownTotal!.Value/ObservedDays;
    public string ObservedDailyAverageLabel=>ObservedDailyAverage is decimal a?
        Math.Round(a,1,MidpointRounding.AwayFromZero).ToString("0.#",System.Globalization.CultureInfo.InvariantCulture):"—";
}

/// <summary>Only pre-authorized live Plus 5-hour observations. No account identifiers,
/// no additional polling, no claim to know account-wide or unobserved exhaustion.</summary>
public sealed class PlusExhaustionStore
{
    private const long Period=5*3600*1000L,Jitter=120*1000L;
    private const int RetainedDays=90,MaximumBytes=65536,MaximumWindows=512;
    private sealed class State
    {
        public int Version {get;set;}=2;
        public string? Salt {get;set;}
        public string? AccountTag {get;set;}
        public long? LastObserved {get;set;}
        public List<int> ObservedDays {get;set;}=[];
        public List<Window> Windows {get;set;}=[];
    }
    private sealed record Window(long Reset,int Day);
    private readonly string _file;
    private readonly TimeZoneInfo? _zone;
    private readonly object _gate=new();
    public PlusExhaustionStore(string? filePath=null,TimeZoneInfo? zone=null)
    {
        var path=Path.GetFullPath(filePath??Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"GPT Assistant","plus-exhaustion-v1.json"));
        // macOS test host has OS-managed /var and /tmp aliases; avoid traversing symlinks.
        _file=OperatingSystem.IsMacOS()&&(path.StartsWith("/var/",StringComparison.Ordinal)||path.StartsWith("/tmp/",StringComparison.Ordinal))?"/private"+path:path;
        _zone=zone;
    }
    private static bool Valid(long time)=>time>=0&&time<4_102_444_800_000L;
    private TimeZoneInfo Zone=>_zone??TimeZoneInfo.Local;
    private static int DayKey(DateOnly date)=>date.Year*10000+date.Month*100+date.Day;
    private static bool ValidDay(int day)
    {
        if(day<19700101||day>20991231)return false;
        try{return DayKey(new DateOnly(day/10000,day/100%100,day%100))==day;}catch(ArgumentOutOfRangeException){return false;}
    }
    private static DateOnly LocalDay(DateTimeOffset timestamp,TimeZoneInfo zone)=>DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(timestamp,zone).DateTime);
    internal static bool SafeDirectories(string directory,bool create)
    {
        var parent=Path.GetDirectoryName(directory);
        if(parent is not null&&!SafeDirectories(parent,create))return false;
        try
        {
            var attributes=File.GetAttributes(directory);
            return (attributes&FileAttributes.Directory)!=0&&(attributes&FileAttributes.ReparsePoint)==0;
        }
        catch(Exception ex)when(ex is FileNotFoundException or DirectoryNotFoundException)
        {
            if(!create)return true;
            try
            {
                if(OperatingSystem.IsWindows())Directory.CreateDirectory(directory);
                else Directory.CreateDirectory(directory,UnixFileMode.UserRead|UnixFileMode.UserWrite|UnixFileMode.UserExecute);
                return (File.GetAttributes(directory)&FileAttributes.ReparsePoint)==0;
            }
            catch{return false;}
        }
        catch{return false;}
    }
    private int FileStatus(bool allowOversized=false)
    {
        try
        {
            var attributes=File.GetAttributes(_file);
            if((attributes&(FileAttributes.Directory|FileAttributes.ReparsePoint))!=0||!allowOversized&&new FileInfo(_file).Length>MaximumBytes)return -1;
            return 1;
        }
        catch(Exception ex)when(ex is FileNotFoundException or DirectoryNotFoundException){return 0;}
        catch{return -1;}
    }
    private State? Load()
    {
        if(!SafeDirectories(Path.GetDirectoryName(_file)!,false))return null;
        var status=FileStatus();if(status==0)return new();if(status!=1)return null;
        try
        {
            using var stream=new FileStream(_file,FileMode.Open,FileAccess.Read,FileShare.Read);
            if(stream.Length>MaximumBytes)return null;
            var bytes=new byte[MaximumBytes+1];int length=0,n;
            while(length<bytes.Length&&(n=stream.Read(bytes,length,bytes.Length-length))>0)length+=n;
            if(length>MaximumBytes)return null;
            var state=JsonSerializer.Deserialize<State>(bytes.AsSpan(0,length));
            if(state is null||state.Version is not (1 or 2)||state.ObservedDays is null||state.Windows is null||
                (state.LastObserved is long observed?!Valid(observed):state.ObservedDays.Count!=0||state.Windows.Count!=0)||
                state.ObservedDays.Count>RetainedDays+1||state.ObservedDays.Distinct().Count()!=state.ObservedDays.Count||state.ObservedDays.Any(day=>!ValidDay(day))||state.Windows.Count>MaximumWindows)return null;
            if(state.Version==2&&((state.Salt is null)!=(state.AccountTag is null)||
                state.Salt!=null&&(!Hex(state.Salt,32)||!Hex(state.AccountTag,64))))return null;
            long? previous=null;
            foreach(var window in state.Windows)
            {
                if(window is null||!Valid(window.Reset)||!state.ObservedDays.Contains(window.Day)||previous is long prior&&window.Reset-prior<Period-Jitter)return null;
                previous=window.Reset;
            }
            return state;
        }
        catch{return null;}
    }
    private bool Save(State state)
    {
        var directory=Path.GetDirectoryName(_file)!;
        if(!SafeDirectories(directory,true)||FileStatus()<0)return false;
        string temp=Path.Combine(directory,".plus-"+Guid.NewGuid().ToString("N"));
        try
        {
            var bytes=JsonSerializer.SerializeToUtf8Bytes(state);
            if(bytes.Length>MaximumBytes)return false;
            var options=new FileStreamOptions{Mode=FileMode.CreateNew,Access=FileAccess.Write,Share=FileShare.None};
            if(!OperatingSystem.IsWindows())options.UnixCreateMode=UnixFileMode.UserRead|UnixFileMode.UserWrite;
            using(var stream=new FileStream(temp,options)){stream.Write(bytes);stream.Flush(true);}
            if(FileStatus()<0||!SafeDirectories(directory,false))return false;
            File.Move(temp,_file,true);
            return true;
        }
        catch{return false;}
        finally{try{File.Delete(temp);}catch{}}
    }
    private static bool Hex(string? value,int length)=>value?.Length==length&&value.All(Uri.IsHexDigit);
    private static string Tag(string salt,string fingerprint)=>
        Convert.ToHexString(HMACSHA256.HashData(Convert.FromHexString(salt),Convert.FromHexString(fingerprint)));
    private static bool SameAccount(State state,string fingerprint)=>state.Version==2&&Hex(state.Salt,32)&&Hex(state.AccountTag,64)&&
        CryptographicOperations.FixedTimeEquals(Convert.FromHexString(state.AccountTag!),Convert.FromHexString(Tag(state.Salt!,fingerprint)));
    private static State NewAccount(string fingerprint)
    {
        string salt=Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
        return new State{Salt=salt,AccountTag=Tag(salt,fingerprint)};
    }
    // Called only after a newly verified account was returned by the official
    // live request with the feature enabled. Never assign anonymous v1 data.
    public bool PrepareAccount(string? fingerprint,bool authorized)
    {
        if(!authorized||!Hex(fingerprint,64))return false;
        lock(_gate)
        {
            var state=Load();if(state is null)return false;
            if(FileStatus()==0||SameAccount(state,fingerprint!))return true;
            return Save(NewAccount(fingerprint!));
        }
    }
    /// <returns>True only when a new genuine exhaustion window is durably recorded.</returns>
    public bool Observe(string? plan,int? windowMinutes,double? usedPercent,DateTimeOffset? resetAt,DateTimeOffset now,bool live,bool authorized,string? fingerprint=null)
    {
        if(!authorized||!live||!Hex(fingerprint,64)||!string.Equals(plan?.Trim(),"plus",StringComparison.OrdinalIgnoreCase)||windowMinutes!=300||
           usedPercent is not double used||!double.IsFinite(used)||used<0||resetAt is not DateTimeOffset reset)return false;
        long time=now.ToUnixTimeMilliseconds(),end=reset.ToUnixTimeMilliseconds();
        if(!Valid(time)||!Valid(end)||end<=time||end-time>Period+Jitter)return false;
        lock(_gate)
        {
            var state=Load();if(state is null)return false;
            if(!SameAccount(state,fingerprint!))state=NewAccount(fingerprint!);
            if(state.LastObserved is long observed&&time<observed)return false;
            var today=LocalDay(now,Zone);int day=DayKey(today),cut=DayKey(today.AddDays(1-RetainedDays));
            state.ObservedDays.RemoveAll(value=>value<cut);state.Windows.RemoveAll(window=>window.Day<cut);
            state.LastObserved=time;
            if(!state.ObservedDays.Contains(day))state.ObservedDays.Add(day);
            // Without verified account identity, overlapping windows are treated
            // conservatively as the same local observation; a new non-overlap
            // 5h reset must truly advance. Small reset-time corrections never count twice.
            var last=state.Windows.LastOrDefault();
            bool exhausted=used>=100&&(last is null||time>=last.Reset&&end-last.Reset>=Period-Jitter);
            if(exhausted)state.Windows.Add(new Window(end,day));
            return state.ObservedDays.Count<=RetainedDays+1&&state.Windows.Count<=MaximumWindows&&Save(state)&&exhausted;
        }
    }
    public PlusExhaustionSummary? Summary(int days,DateTimeOffset now,bool authorized,string? fingerprint=null)
    {
        if(!authorized||!Hex(fingerprint,64)||days is <1 or >90||!Valid(now.ToUnixTimeMilliseconds()))return null;
        lock(_gate)
        {
            var state=Load();if(state is null||!SameAccount(state,fingerprint!)||state.LastObserved is long observed&&now.ToUnixTimeMilliseconds()<observed)return null;
            var today=LocalDay(now,Zone);int cutoff=DayKey(today.AddDays(1-RetainedDays));
            int previousCount=state.ObservedDays.Count+state.Windows.Count;
            state.ObservedDays.RemoveAll(value=>value<cutoff);state.Windows.RemoveAll(window=>window.Day<cutoff);
            if(previousCount!=state.ObservedDays.Count+state.Windows.Count)Save(state);
            var entries=new List<PlusExhaustionDay>(days);
            for(int offset=days-1;offset>=0;offset--)
            {
                var date=today.AddDays(-offset);int key=DayKey(date);
                entries.Add(new PlusExhaustionDay(date,state.ObservedDays.Contains(key)?state.Windows.Count(window=>window.Day==key):null));
            }
            return new PlusExhaustionSummary(entries);
        }
    }
    /// <summary>Explicit user-confirmed deletion of the bounded private store.</summary>
    public bool Clear()
    {
        lock(_gate)
        {
            if(!SafeDirectories(Path.GetDirectoryName(_file)!,false))return false;
            var status=FileStatus(allowOversized:true);if(status==0)return true;if(status!=1)return false;
            try{File.Delete(_file);return true;}catch{return false;}
        }
    }
}


public static class PlusObservationAccess
{
    public static string? Fingerprint(string? officialAccountId)
    {
        if(string.IsNullOrWhiteSpace(officialAccountId)||officialAccountId.Length>256||officialAccountId.Any(char.IsControl))return null;
        return Convert.ToHexString(SHA256.HashData(System.Text.Encoding.UTF8.GetBytes("RemiMate local Plus account\0"+officialAccountId)));
    }
    public static bool Visible(bool enabled,string? plan,string? fingerprint,DateTimeOffset? checkedAt,DateTimeOffset now)=>
        enabled&&string.Equals(plan?.Trim(),"plus",StringComparison.OrdinalIgnoreCase)&&fingerprint?.Length==64&&fingerprint.All(Uri.IsHexDigit)&&
        checkedAt is DateTimeOffset stamp&&now>=stamp&&now-stamp<=TimeSpan.FromSeconds(60);
}
