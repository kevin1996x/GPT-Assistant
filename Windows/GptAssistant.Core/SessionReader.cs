using System.Security.Cryptography;

namespace GptAssistant.Core;

/// <summary>
/// Explicitly opted-in Windows session reader. At most 1 MiB per changed file,
/// 128 cursor states, 12 history files, 20,000 enumeration entries and 8 levels.
/// Raw text is transient and never reported, persisted, logged or transmitted.
/// </summary>
public sealed class SessionReader : IDisposable
{
    private const int MaxStates=128,MaxEntries=20_000,MaxDirectories=512,MaxDepth=8,MaxHistoryFiles=12;
    private readonly object sync=new();
    private readonly string root;
    private readonly bool measureTokens;
    private readonly TokenDisplayOptions? tokenDisplay;
    private readonly Dictionary<string,Cursor> cursors=new(StringComparer.OrdinalIgnoreCase);
    // Even values are revoked; odd values are the exact active lease.
    private readonly TokenBatchBook tokenBook=new();
    private long permission;
    private bool disposed;

    private sealed class Cursor
    {
        public WindowsSessionFile.Identity Identity;
        public long Offset,ObservedLength;
        public int PrefixLength;
        public byte[] PrefixHash=[];
        public DateTimeOffset LastUsed;
        public SessionParser Parser;
        public Cursor(bool measureTokens,TokenDisplayOptions? tokenDisplay) => Parser=new SessionParser(measureTokens,tokenDisplay);
    }

    public SessionReader(string root,bool enabled=false,bool measureTokens=true,TokenDisplayOptions? tokenDisplay=null)
    {
        if(!Path.IsPathFullyQualified(root))throw new ArgumentException("Full sessions directory required.",nameof(root));
        this.root=Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        permission=enabled?1:0;
        this.measureTokens=measureTokens;this.tokenDisplay=tokenDisplay;
    }
    public bool HasActiveTokens { get { lock(sync)return IsEnabled&&!disposed&&measureTokens&&cursors.Values.Any(c=>c.Parser.HasActiveTokens); } }
    public bool IsEnabled=>(Volatile.Read(ref permission)&1L)!=0;
    private bool Allowed(long lease)=>(lease&1L)!=0 && Volatile.Read(ref permission)==lease;

    /// <summary>Revoke instantly without waiting on a background disk operation.</summary>
    public void Revoke()
    {
        while(true)
        {
            long current=Volatile.Read(ref permission);
            if((current&1L)==0)break;
            if(Interlocked.CompareExchange(ref permission,current+1,current)==current)break;
        }
        // If idle, clear retained cursor metadata immediately. Otherwise the
        // background operation clears it on completion; no synchronous wait.
        if(Monitor.TryEnter(sync))
        {
            try {if(!IsEnabled){cursors.Clear();tokenBook.Clear();}}
            finally {Monitor.Exit(sync);}
        }
    }
    public void SetEnabled(bool value)
    {
        if(!value){Revoke();return;}
        lock(sync)
        {
            ObjectDisposedException.ThrowIf(disposed,this);
            long current=Volatile.Read(ref permission);
            if((current&1L)!=0)return;
            cursors.Clear();tokenBook.Clear();
            Interlocked.Exchange(ref permission,current+1);
        }
    }
    public void Dispose(){Revoke();lock(sync){disposed=true;Revoke();cursors.Clear();tokenBook.Clear();}}

    private static byte[] ReadRange(FileStream stream,long start,int length)
    {
        stream.Position=start;
        var data=new byte[length];int read=0;
        while(read<length){int n=stream.Read(data,read,length-read);if(n==0)break;read+=n;}
        return read==length?data:data[..read];
    }
    private static byte[] Prefix(FileStream stream,int count)=>SHA256.HashData(ReadRange(stream,0,count));

    public SessionUpdate ReadChanged(string path,DateTimeOffset since)
    {
        long lease=Volatile.Read(ref permission);
        if(!Allowed(lease)||!WindowsSessionFile.TryNormalize(root,path,out var actual))return SessionUpdate.Empty;
        lock(sync)
        {
            if(!Allowed(lease)||disposed)return SessionUpdate.Empty;
            try
            {
                using var stream=WindowsSessionFile.Open(root,actual,out var identity);
                if(!Allowed(lease))return SessionUpdate.Empty;
                if(stream is null)
                {
                    if(cursors.Remove(actual,out var old))
                    {
                        tokenBook.Apply(old.Parser.RetireTokens(DateTimeOffset.UtcNow));
                        return SessionUpdate.Empty with {TokenBatch=measureTokens?tokenBook.View(DateTimeOffset.UtcNow):null};
                    }
                    return SessionUpdate.Empty;
                }
                long end=stream.Length;
                if(!cursors.TryGetValue(actual,out var cursor))
                {
                    if(cursors.Count>=MaxStates){var oldest=cursors.MinBy(p=>p.Value.LastUsed);tokenBook.Apply(oldest.Value.Parser.RetireTokens(DateTimeOffset.UtcNow));cursors.Remove(oldest.Key);}
                    cursor=new(measureTokens,tokenDisplay);cursors[actual]=cursor;
                }
                if(cursor.Identity!=identity||end<cursor.Offset||(cursor.PrefixLength>0&&!Prefix(stream,cursor.PrefixLength).AsSpan().SequenceEqual(cursor.PrefixHash)))
                {tokenBook.Apply(cursor.Parser.RetireTokens(DateTimeOffset.UtcNow));cursor=new(measureTokens,tokenDisplay){Identity=identity};cursors[actual]=cursor;}
                cursor.LastUsed=DateTimeOffset.UtcNow;
                cursor.ObservedLength=end;
                if(cursor.PrefixLength==0&&end>0){cursor.PrefixLength=(int)Math.Min(end,128);cursor.PrefixHash=Prefix(stream,cursor.PrefixLength);}
                if(end<=cursor.Offset)return SessionUpdate.Empty;
                long start=Math.Max(cursor.Offset,end-SessionParser.MaxReadBytes);
                bool midLine=start>0&&ReadRange(stream,start-1,1) is [not 10];
                if(start>cursor.Offset)
                {
                    tokenBook.Apply(cursor.Parser.RetireTokens(DateTimeOffset.UtcNow));cursor.Parser.Reset();
                    // Only inspect first complete session metadata line to exclude subagents;
                    // missing earlier records cannot establish a fresh zero baseline.
                    var header=ReadRange(stream,0,(int)Math.Min(end,SessionParser.MaxLineBytes));
                    int newline=Array.IndexOf(header,(byte)10);
                    if(newline>0)try
                    {
                        using var doc=System.Text.Json.JsonDocument.Parse(header.AsMemory(0,newline));
                        if(QuotaJson.Text(doc.RootElement,"type")=="session_meta")
                            cursor.Parser.ClassifyMetadata(QuotaJson.Get(doc.RootElement,"payload"));
                    }
                    catch(System.Text.Json.JsonException){}
                }
                byte[] bytes=ReadRange(stream,start,(int)(end-start));
                if(!Allowed(lease))return SessionUpdate.Empty;
                int last=Array.LastIndexOf(bytes,(byte)10);
                if(last<0)
                {
                    // Don't grow an unbounded partial line. Once it exceeds the cap,
                    // skip that record until the next newline.
                    if(bytes.Length>=SessionParser.MaxLineBytes)cursor.Offset=start+bytes.Length;
                    return SessionUpdate.Empty;
                }
                int first=midLine?Array.IndexOf(bytes,(byte)10)+1:0;
                cursor.Offset=start+last+1;
                if(first>last)return SessionUpdate.Empty;
                var result=cursor.Parser.ParseCompleteLines(bytes.AsMemory(first,last-first+1),since,DateTimeOffset.UtcNow);
                if(!Allowed(lease))return SessionUpdate.Empty;
                if(result.TokenReports is {} reports)tokenBook.Apply(reports);
                return result with {TokenReports=null,TokenBatch=measureTokens?tokenBook.View(DateTimeOffset.UtcNow):null};
            }
            catch(IOException){return SessionUpdate.Empty;}
            catch(UnauthorizedAccessException){return SessionUpdate.Empty;}
            finally{if(!IsEnabled){cursors.Clear();tokenBook.Clear();}}
        }
    }

    // Called under sync, with the current permission lease. This enumerates
    // metadata only; each candidate still passes the verified handle boundary.
    private List<(string Path,DateTimeOffset Stamp)> FindRecentPaths(long lease,DateTimeOffset cutoff)
    {
        var newest=new List<(string Path,DateTimeOffset Stamp)>();
        var directories=new Queue<(string Path,int Depth)>();directories.Enqueue((root,0));
        int count=0,dirCount=0;
        while(Allowed(lease)&&directories.TryDequeue(out var item)&&dirCount++<MaxDirectories&&count<MaxEntries)
        {
            if(!WindowsSessionFile.SafeAncestors(item.Path,true))continue;
            try
            {
                foreach(var path in Directory.EnumerateFileSystemEntries(item.Path))
                {
                    if(!Allowed(lease)||++count>MaxEntries)break;
                    try
                    {
                        var attrs=File.GetAttributes(path);
                        if((attrs&FileAttributes.ReparsePoint)!=0)continue;
                        if((attrs&FileAttributes.Directory)!=0)
                        {if(item.Depth<MaxDepth&&directories.Count<MaxDirectories)directories.Enqueue((path,item.Depth+1));continue;}
                        if(!WindowsSessionFile.TryNormalize(root,path,out var actual))continue;
                        DateTimeOffset stamp=File.GetLastWriteTimeUtc(actual);
                        if(stamp<cutoff)continue;
                        newest.Add((actual,stamp));
                        newest.Sort((a,b)=>b.Stamp.CompareTo(a.Stamp));
                        if(newest.Count>MaxHistoryFiles)newest.RemoveAt(newest.Count-1);
                    }
                    catch(IOException){}
                    catch(UnauthorizedAccessException){}
                }
            }
            catch(IOException){}
            catch(UnauthorizedAccessException){}
        }
        return newest;
    }

    // Watcher notifications can be absent (startup), coalesced or lost. Retry
    // only when live token display is enabled, bounding discovery to 12 recent
    // files plus already-tracked active cursors. No historical action replay.
    public IReadOnlyList<SessionUpdate> ReconcileRecent(DateTimeOffset since,DateTimeOffset now)
    {
        long lease=Volatile.Read(ref permission);
        if(!measureTokens||!Allowed(lease))return Array.Empty<SessionUpdate>();
        lock(sync)
        {
            if(!Allowed(lease)||disposed||!WindowsSessionFile.SafeAncestors(root,true))
                return Array.Empty<SessionUpdate>();
            var paths=FindRecentPaths(lease,now-TimeSpan.FromMinutes(2)).Select(x=>x.Path)
                .Concat(cursors.Where(x=>x.Value.Parser.HasActiveTokens).Select(x=>x.Key))
                .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
            var updates=new List<SessionUpdate>();
            foreach(var path in paths)
            {
                if(!Allowed(lease))return Array.Empty<SessionUpdate>();
                var update=ReadChanged(path,since);
                if(update.Signals.Count>0||update.Quota is not null||update.Completed||update.TokenBatch is not null)
                    updates.Add(update);
            }
            return Allowed(lease)?updates:Array.Empty<SessionUpdate>();
        }
    }

    // Faster recovery for already-known active tasks. Do not reopen or parse
    // unchanged files, including incomplete JSONL suffixes. Discovery remains
    // on the slower bounded schedule. All changed data still uses ReadChanged.
    public IReadOnlyList<SessionUpdate> ReconcileActive(DateTimeOffset since)
    {
        long lease=Volatile.Read(ref permission);
        if(!measureTokens||!Allowed(lease))return Array.Empty<SessionUpdate>();
        lock(sync)
        {
            if(!Allowed(lease)||disposed)return Array.Empty<SessionUpdate>();
            var paths=cursors.Where(x=>x.Value.Parser.HasActiveTokens)
                .Select(x=>(Path:x.Key,Length:x.Value.ObservedLength)).ToArray();
            var updates=new List<SessionUpdate>();
            foreach(var (path,length) in paths)
            {
                if(!Allowed(lease))return Array.Empty<SessionUpdate>();
                // Metadata is only a hint; do not follow redirected paths.
                try
                {
                    if(WindowsSessionFile.SafeAncestors(path,false))
                    {
                        var info=new FileInfo(path);
                        if(info.Exists&&(info.Attributes&FileAttributes.ReparsePoint)==0&&info.Length==length)continue;
                    }
                }
                catch(IOException){}
                catch(UnauthorizedAccessException){}
                var update=ReadChanged(path,since);
                if(update.Signals.Count>0||update.Quota is not null||update.Completed||update.TokenBatch is not null)
                    updates.Add(update);
            }
            return Allowed(lease)?updates:Array.Empty<SessionUpdate>();
        }
    }

    public QuotaSnapshot? RecentQuota(DateTimeOffset now)
    {
        long lease=Volatile.Read(ref permission);
        if(!Allowed(lease))return null;
        lock(sync)
        {
            if(!Allowed(lease)||disposed||!WindowsSessionFile.SafeAncestors(root,true))return null;
            var cutoff=now-TimeSpan.FromDays(7);
            var newest=FindRecentPaths(lease,cutoff);
            QuotaSnapshot? best=null;
            foreach(var (path,_) in newest)
            {
                if(!Allowed(lease))return null;
                try
                {
                    using var stream=WindowsSessionFile.Open(root,path,out _);
                    if(stream is null)continue;
                    long end=stream.Length,start=Math.Max(0,end-SessionParser.MaxReadBytes);
                    var bytes=ReadRange(stream,start,(int)(end-start));
                    int first=start>0&&ReadRange(stream,start-1,1) is [not 10]?Array.IndexOf(bytes,(byte)10)+1:0;
                    if(start>0&&first==0)continue;
                    var result=new SessionParser(measureTokens:false).ParseCompleteLines(bytes.AsMemory(first),cutoff,now);
                    var q=result.Quota;
                    if(q is not null&&(best is null||q.Timestamp>best.Timestamp))best=q;
                }
                catch(IOException){}
                catch(UnauthorizedAccessException){}
            }
            return Allowed(lease)?best:null;
        }
    }
}
