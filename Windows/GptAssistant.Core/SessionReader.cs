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
    private readonly Dictionary<string,Cursor> cursors=new(StringComparer.OrdinalIgnoreCase);
    // Even values are revoked; odd values are the exact active lease.
    private long permission;
    private bool disposed;

    private sealed class Cursor
    {
        public WindowsSessionFile.Identity Identity;
        public long Offset;
        public int PrefixLength;
        public byte[] PrefixHash=[];
        public DateTimeOffset LastUsed;
        public SessionParser Parser=new();
    }

    public SessionReader(string root,bool enabled=false)
    {
        if(!Path.IsPathFullyQualified(root))throw new ArgumentException("Full sessions directory required.",nameof(root));
        this.root=Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        permission=enabled?1:0;
    }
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
            try {if(!IsEnabled)cursors.Clear();}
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
            cursors.Clear();
            Interlocked.Exchange(ref permission,current+1);
        }
    }
    public void Dispose(){Revoke();lock(sync){disposed=true;Revoke();cursors.Clear();}}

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
                if(stream is null||!Allowed(lease))return SessionUpdate.Empty;
                long end=stream.Length;
                if(!cursors.TryGetValue(actual,out var cursor))
                {
                    if(cursors.Count>=MaxStates)cursors.Remove(cursors.MinBy(p=>p.Value.LastUsed).Key);
                    cursor=new();cursors[actual]=cursor;
                }
                if(cursor.Identity!=identity||end<cursor.Offset||(cursor.PrefixLength>0&&!Prefix(stream,cursor.PrefixLength).AsSpan().SequenceEqual(cursor.PrefixHash)))
                {cursor=new(){Identity=identity};cursors[actual]=cursor;}
                cursor.LastUsed=DateTimeOffset.UtcNow;
                if(cursor.PrefixLength==0&&end>0){cursor.PrefixLength=(int)Math.Min(end,128);cursor.PrefixHash=Prefix(stream,cursor.PrefixLength);}
                if(end<=cursor.Offset)return SessionUpdate.Empty;
                long start=Math.Max(cursor.Offset,end-SessionParser.MaxReadBytes);
                bool midLine=start>0&&ReadRange(stream,start-1,1) is [not 10];
                if(start>cursor.Offset)cursor.Parser.Reset();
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
                return Allowed(lease)?result:SessionUpdate.Empty;
            }
            catch(IOException){return SessionUpdate.Empty;}
            catch(UnauthorizedAccessException){return SessionUpdate.Empty;}
            finally{if(!IsEnabled)cursors.Clear();}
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
                    var result=new SessionParser().ParseCompleteLines(bytes.AsMemory(first),cutoff,now);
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
