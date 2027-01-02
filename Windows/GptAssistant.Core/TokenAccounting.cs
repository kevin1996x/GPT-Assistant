using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace GptAssistant.Core;

// An independent, bounded, in-memory accounting view for the two opt-in modules.
// Only numerical usage and ephemeral pseudonymous identities are retained.
public sealed record AccountedUsage(long? Input,long? Output,long? Total,long? CachedInput,long? ReasoningOutput,bool Partial)
{
    public long? UncachedInput => Input is long i&&CachedInput is long c&&c<=i?i-c:null;
    public decimal? CacheRate=>Input is >0&&CachedInput is long c?100m*c/Input.Value:null;
}
public sealed record AccountedTurn(Guid Session,Guid Turn,DateTimeOffset Start,DateTimeOffset? End,
    AccountedUsage Usage,int? Requests,int? Tools,TimeSpan? Wall,TimeSpan? ToolTime,double? Rate,string? Title=null,bool RatePartial=false);
public sealed record TokenDetailView(AccountedUsage Usage,IReadOnlyList<AccountedTurn> Turns,int? Requests,int? Tools,
    TimeSpan? Wall,TimeSpan? ToolTime,double? Rate,bool Partial);
public enum TokenDetailRange { CurrentTask,CurrentConversation,Today,Last7,Last30 }

public sealed class TokenAccounting
{
    private const int MaxFiles=48,MaxTail=1024*1024,MaxLine=65536,MaxBytes=24*1024*1024,MaxEvents=16384,MaxTurns=1024;
    private sealed record Counts(TokenUsage Whole,long? Cached,long? Reasoning)
    {
        static bool Field(JsonElement p,string name,out long? n)
        { n=null;var x=QuotaJson.Get(p,name);if(x.ValueKind==JsonValueKind.Undefined)return true;
          if(x.ValueKind!=JsonValueKind.Number||!x.TryGetInt64(out var v)||v<0)return false;n=v;return true; }
        public static Counts? Read(JsonElement p)
        {
            if(!TokenUsage.TryRead(p,out var basic)||!Field(p,"cached_input_tokens",out var c)||!Field(p,"reasoning_output_tokens",out var r))return null;
            return new(basic,c,r);
        }
        public Counts? Delta(Counts previous)
        {
            if(!Whole.TryDelta(previous.Whole,out var d))return null;
            long? DeltaField(long? cur,long? old,long max)=>cur is long a&&old is long b&&a>=b&&a-b<=max?a-b:null;
            return new(d,DeltaField(Cached,previous.Cached,d.Input),DeltaField(Reasoning,previous.Reasoning,d.Output));
        }
    }
    private sealed record Delta(Guid Session,Guid Turn,DateTimeOffset Stamp,Counts Usage,TokenRate? Rate);
    private sealed class TurnState(Guid session,Guid turn,DateTimeOffset start)
    {
        public Guid Session=session,Turn=turn;
        public DateTimeOffset Start=start;
        public DateTimeOffset Last=start;
        public DateTimeOffset? End;
        public bool Partial=true;
        public bool ReliableStart=true;
        public readonly Dictionary<Guid,DateTimeOffset> Requests=new();
        public readonly Dictionary<Guid,DateTimeOffset> ToolStarts=new();
        public readonly Dictionary<Guid,(DateTimeOffset Start,DateTimeOffset End)> Tools=new();
        public bool ToolUnknown;
        public string? Model;
    }
    private readonly Dictionary<(Guid Session,Guid Turn,TokenUsage Count),Delta> events=new();
    private readonly HashSet<(Guid Session,Guid Turn,TokenUsage Count)> conflicts=new();
    private readonly Dictionary<(Guid,Guid),TurnState> turns=new();
    private bool partial;
    private Dictionary<Guid,string> titles=new();
    private static Guid Key(string kind,string id)=>new(SHA256.HashData(Encoding.UTF8.GetBytes(kind+"\0"+id)).AsSpan(0,16));
    private static string? Id(JsonElement p,string key)=>QuotaJson.Text(p,key,256);
    private static bool Is(JsonElement p,string name,string value)=>Id(p,name)==value;
    private static bool Timestamp(JsonElement root,out DateTimeOffset stamp)=>DateTimeOffset.TryParse(Id(root,"timestamp"),CultureInfo.InvariantCulture,DateTimeStyles.AssumeUniversal,out stamp);
    public static TokenAccounting Read(string root,DateTimeOffset now,CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        if(!Path.IsPathFullyQualified(root))return new();
        root=Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        if(!WindowsSessionFile.SafeAncestors(root,true))return new();
        return ReadStreams(TokenHistory.RecentFiles(root,now,cancellation),now,cancellation);
    }
    // Separate opt-in route; the Plus window scan still calls Read() and
    // never opens a title index. Only a verified opened details window calls
    // this with its explicit session and feature authorization.
    public static TokenAccounting ReadDetails(string root,DateTimeOffset now,bool authorized,CancellationToken cancellation)
    {
        if(!authorized)return new();
        var book=Read(root,now,cancellation);
        if(book.turns.Count>0&&WindowsSessionFile.ReadFixedIndex(root,cancellation) is byte[] bytes)
        {
            using var index=new MemoryStream(bytes,false);book.ApplyTitleIndex(index,true,cancellation);
        }
        return book;
    }
    public void ApplyTitleIndex(Stream index,bool authorized,CancellationToken cancellation)
    {
        titles.Clear();
        if(!authorized)return;
        titles=SessionTitleIndex.Parse(index,turns.Keys.Select(k=>k.Item1).ToHashSet(),id=>Key("session",id),cancellation);
    }
    public void ClearTitles()=>titles.Clear();
    public static TokenAccounting ReadStreams(IEnumerable<Stream> streams,DateTimeOffset now,CancellationToken cancellation)
    {
        var result=new TokenAccounting();int budget=MaxBytes;
        foreach(var stream in streams.Take(MaxFiles))
        {
            cancellation.ThrowIfCancellationRequested();
            try {
                if(!stream.CanRead||!stream.CanSeek)continue;
                long length=stream.Length,estimate=Math.Min(length,MaxLine)+Math.Min(length,MaxTail)+1;
                if(estimate>budget){result.partial=true;break;}budget-=(int)estimate;
                result.Parse(stream,now,cancellation);
            } catch(IOException){result.partial=true;} catch(UnauthorizedAccessException){result.partial=true;}
        }
        cancellation.ThrowIfCancellationRequested();
        return result;
    }
    private void MergeTurn(TurnState turn)
    {
        var key=(turn.Session,turn.Turn);
        if(!turns.TryGetValue(key,out var prior))
        {if(turns.Count<MaxTurns)turns.Add(key,turn);else partial=true;return;}
        if(prior.Start!=turn.Start||prior.End is {} a&&turn.End is {} b&&a!=b){prior.Partial=true;prior.ReliableStart=false;prior.End=null;}
        else if(prior.End is null)prior.End=turn.End;
        prior.Partial|=turn.Partial;prior.ToolUnknown|=turn.ToolUnknown;
        if(turn.Last>prior.Last)prior.Last=turn.Last;
        foreach(var pair in turn.Requests)if(prior.Requests.Count<256)prior.Requests.TryAdd(pair.Key,pair.Value);
        foreach(var pair in turn.Tools)if(prior.Tools.Count<256)prior.Tools.TryAdd(pair.Key,pair.Value);
        foreach(var pair in turn.ToolStarts)if(prior.ToolStarts.Count<256)prior.ToolStarts.TryAdd(pair.Key,pair.Value);
        foreach(var id in prior.Tools.Keys)prior.ToolStarts.Remove(id);
    }
    private void Add(Delta delta,TokenUsage cumulative)
    {
        var key=(delta.Session,delta.Turn,cumulative);
        if(conflicts.Contains(key))return;
        if(events.TryGetValue(key,out var previous))
        {
            if(previous.Stamp!=delta.Stamp||previous.Usage!=delta.Usage){events.Remove(key);if(conflicts.Count<MaxEvents)conflicts.Add(key);partial=true;}
            return;
        }
        if(events.Count>=MaxEvents){partial=true;return;}
        events.Add(key,delta);
    }
    private void Parse(Stream stream,DateTimeOffset now,CancellationToken ct)
    {
        long end=stream.Length;if(end==0)return;
        byte[] header=TokenHistory.ReadAt(stream,0,(int)Math.Min(end,MaxLine),ct);
        int nl=Array.IndexOf(header,(byte)10);if(nl<=0){partial=true;return;}
        var scope=new DesktopTurnScope();var meter=new TokenMeter(TokenDisplayOptions.All);
        Guid session;bool fresh;
        try {
            using var doc=JsonDocument.Parse(header.AsMemory(0,nl),new JsonDocumentOptions{MaxDepth=48});
            var root=doc.RootElement;var p=QuotaJson.Get(root,"payload");
            if(!Is(root,"type","session_meta"))return;
            scope.Classify(p);if(scope.Excluded||Id(p,"source") is not string source||string.IsNullOrWhiteSpace(source)||Id(p,"id") is not string id||string.IsNullOrWhiteSpace(id))return;
            session=Key("session",id);fresh=end<=MaxTail;
            meter.ClassifyMetadata(p,fresh);
        }catch(JsonException){partial=true;return;}
        long offset=Math.Max(0,end-MaxTail);var tail=TokenHistory.ReadAt(stream,offset,(int)(end-offset),ct);
        int pos=offset>0&&TokenHistory.ReadAt(stream,offset-1,1,ct) is [not 10]?Array.IndexOf(tail,(byte)10)+1:0;
        if(offset>0){fresh=false;partial=true;}
        Counts? last=null;DateTimeOffset? lastStamp=null;TurnState? turn=null;string? currentTurn=null;bool seen=false;
        if(offset>0&&pos==0&&tail.Length>0&&TokenHistory.ReadAt(stream,offset-1,1,ct) is [not 10])return;
        while(pos<tail.Length)
        {
            ct.ThrowIfCancellationRequested();int n=tail.AsSpan(pos).IndexOf((byte)10);
            if(n<0){if(turn!=null)turn.Partial=true;break;}
            var line=tail.AsMemory(pos,n);pos+=n+1;if(n==0)continue;
            if(n>=MaxLine){if(turn!=null)turn.Partial=true;fresh=false;continue;}
            try {
                using var doc=JsonDocument.Parse(line,new JsonDocumentOptions{MaxDepth=48});
                var root=doc.RootElement;var p=QuotaJson.Get(root,"payload");var type=Id(root,"type");var kind=Id(p,"type");
                if(type is not ("event_msg" or "turn_context" or "response_item"))continue;
                if(!scope.Accepts(type,p)){if(turn!=null){turn.Partial=true;MergeTurn(turn);turn=null;}fresh=false;last=null;continue;}
                if(!Timestamp(root,out var stamp)||stamp>now||lastStamp is {} prev&&stamp<prev)
                {if(turn!=null)turn.Partial=true;fresh=false;last=null;continue;}
                lastStamp=stamp;
                var id=Id(p,"turn_id");
                var report=meter.Process(type,p,stamp,DateTimeOffset.MinValue).LastOrDefault();
                if(type=="event_msg"&&kind=="task_started")
                {
                    if(id==null||Id(p,"root_turn_id") is not string outer){fresh=false;last=null;continue;}
                    if(turn!=null){turn.Partial=true;MergeTurn(turn);}
                    // Stable local/outer pair is part of identity, never an outer ID alone.
                    currentTurn=id;turn=new(session,Key("turn",id+"\0"+outer),stamp){Partial=!fresh&&last==null};
                    if(!seen&&fresh&&last==null)last=new(TokenUsage.Zero,0,0);
                    seen=true;fresh=false;continue;
                }
                if(turn==null)continue;
                if(id!=null&&id!=currentTurn){turn.Partial=true;last=null;continue;}
                turn.Last=stamp;
                if(type=="turn_context")
                {
                    var model=Id(p,"model");if(model==null||turn.Model!=null&&turn.Model!=model)turn.Partial=true;
                    turn.Model=model;
                }
                if(Id(p,"request_id") is string req&&turn.Requests.Count<256)turn.Requests.TryAdd(Key("req",req),stamp);
                if(type=="response_item")
                {
                    if(kind is "function_call" or "custom_tool_call" or "web_search_call" or "computer_call" or "mcp_tool_call")
                    {
                        if(Id(p,"call_id") is string call&&turn.ToolStarts.Count+turn.Tools.Count<256)
                        {var k=Key("tool",call);if(!turn.Tools.ContainsKey(k))turn.ToolStarts.TryAdd(k,stamp);}
                        else turn.ToolUnknown=true;
                    }
                    else if(kind is "function_call_output" or "custom_tool_call_output" or "computer_call_output" or "mcp_tool_call_output")
                    {
                        if(Id(p,"call_id") is string call&&turn.ToolStarts.Remove(Key("tool",call),out var began)&&stamp>=began)
                            turn.Tools.TryAdd(Key("tool",call),(began,stamp));
                        else turn.ToolUnknown=true;
                    }
                }
                if(type=="event_msg"&&kind=="token_count")
                {
                    var info=QuotaJson.Get(p,"info");var total=QuotaJson.Get(info,"total_token_usage");
                    if(total.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined)continue;
                    var next=Counts.Read(total);var previous=last;last=next;
                    if(next is null||previous is null||next.Delta(previous) is not {} d)
                    {turn.Partial=true;continue;}
                    var supplied=Counts.Read(QuotaJson.Get(info,"last_token_usage"));
                    if(supplied is null||supplied.Whole!=d.Whole){turn.Partial=true;continue;}
                    // Unknown subset fields remain unknown; mismatch does not
                    // invalidate known total but never presents a fake ratio.
                    if(d.Cached!=supplied.Cached)d=d with {Cached=null};
                    if(d.Reasoning!=supplied.Reasoning)d=d with {Reasoning=null};
                    if(d.Cached is null||d.Reasoning is null)turn.Partial=true;
                    if(d.Whole.Total==0&&events.ContainsKey((session,turn.Turn,next.Whole)))continue;
                    Add(new(session,turn.Turn,stamp,d,report?.Rate),next.Whole);
                }
                if(type=="event_msg"&&kind is "task_complete" or "turn_aborted")
                {
                    turn.End=stamp;turn.Partial|=kind=="turn_aborted"||turn.ToolStarts.Count>0;MergeTurn(turn);turn=null;currentTurn=null;
                }
            }catch(JsonException){if(turn!=null)turn.Partial=true;fresh=false;last=null;}
        }
        if(turn!=null){turn.Partial=true;MergeTurn(turn);}
    }
    private static long? Sum(IEnumerable<long?> values)
    {
        long sum=0;bool known=false;
        try {foreach(var v in values){if(v is not long amount)return null;sum=checked(sum+amount);known=true;}}
        catch(OverflowException){return null;}return known?sum:null;
    }
    private AccountedUsage Combine(IEnumerable<Delta> list,bool incomplete)
    {
        var a=list.ToArray();long? input=Sum(a.Select(x=>(long?)x.Usage.Whole.Input)),output=Sum(a.Select(x=>(long?)x.Usage.Whole.Output)),
            total=Sum(a.Select(x=>(long?)x.Usage.Whole.Total)),cached=Sum(a.Select(x=>x.Usage.Cached)),reasoning=Sum(a.Select(x=>x.Usage.Reasoning));
        return new(input,output,total,cached,reasoning,incomplete||partial||input==null||output==null||total==null||cached==null||reasoning==null);
    }
    public AccountedUsage ForRange(DateTimeOffset start,DateTimeOffset end)
    {
        var selected=events.Values.Where(e=>e.Stamp>=start&&e.Stamp<=end).ToArray();
        return Combine(selected,turns.Values.Any(t=>t.Partial&&t.Start<=end&&(t.End??end)>=start));
    }
    private static TimeSpan? Union(IEnumerable<(DateTimeOffset Start,DateTimeOffset End)> source)
    {
        var sorted=source.Where(i=>i.End>=i.Start).OrderBy(i=>i.Start).ToArray();if(sorted.Length==0)return null;
        var start=sorted[0].Start;var end=sorted[0].End;long ticks=0;
        foreach(var i in sorted.Skip(1))
        {if(i.Start>end){ticks+=(end-start).Ticks;start=i.Start;end=i.End;}else if(i.End>end)end=i.End;}
        return TimeSpan.FromTicks(ticks+(end-start).Ticks);
    }
    public static DateTimeOffset LocalRange(DateTimeOffset now,int days,TimeZoneInfo? zone=null)
    {
        zone??=TimeZoneInfo.Local;var local=TimeZoneInfo.ConvertTime(now,zone).Date.AddDays(1-days);
        while(zone.IsInvalidTime(local))local=local.AddMinutes(1);
        return new DateTimeOffset(local,zone.IsAmbiguousTime(local)?zone.GetAmbiguousTimeOffsets(local).Max():zone.GetUtcOffset(local));
    }
    public IReadOnlyList<TokenSessionOption> SelectionOptions(DateTimeOffset now,TimeZoneInfo? zone=null)
    {
        var start=LocalRange(now,30,zone);
        return turns.Values.Where(t=>t.Start<=now&&t.Last>=start).GroupBy(t=>t.Session)
            .Select(g=>new TokenSessionOption(g.Key,titles.GetValueOrDefault(g.Key),g.Max(t=>t.Start),
                g.OrderByDescending(t=>t.Start).ThenBy(t=>t.Turn).Select(t=>new TokenTaskOption(t.Turn,t.Start,t.End)).ToArray()))
            .OrderByDescending(g=>g.Latest).ThenBy(g=>g.Id).ToArray();
    }
    public TokenDetailView SelectedDetails(Guid? session,Guid? turn,DateTimeOffset now,TimeZoneInfo? zone=null)
    {
        var start=LocalRange(now,30,zone);
        var selected=turns.Values.Where(t=>session.HasValue&&t.Session==session.Value&&
            (!turn.HasValue||t.Turn==turn.Value)&&t.Start<=now&&t.Last>=start)
            .OrderBy(t=>t.Start).ToArray();
        return BuildDetails(selected,start,now);
    }
    private static bool Live(TurnState t,DateTimeOffset now)=>t.End is null&&t.Last<=now&&now-t.Last<=TimeSpan.FromMinutes(2);
    public TokenDetailView Details(TokenDetailRange range,DateTimeOffset now,TimeZoneInfo? zone=null)
    {
        var ordered=turns.Values.Where(t=>t.Start<=now).OrderBy(t=>t.Start).ToArray();
        var latest=ordered.Where(t=>Live(t,now)).ToArray();
        if(latest.Length==0)
        {
            var finished=ordered.Where(t=>t.End is {} e&&e<=now&&now-e<=TimeSpan.FromMinutes(10)).ToArray();
            if(finished.Length>0){var last=finished[^1];latest=finished.Where(t=>t.End!.Value>=last.Start).ToArray();}
        }
        var latestKeys=latest.Select(t=>(t.Session,t.Turn)).ToHashSet();
        var sessions=(latest.Length>0?latest:ordered.TakeLast(1)).Select(t=>t.Session).ToHashSet();
        var start=range switch {TokenDetailRange.Today=>LocalRange(now,1,zone),TokenDetailRange.Last7=>LocalRange(now,7,zone),TokenDetailRange.Last30=>LocalRange(now,30,zone),_=>DateTimeOffset.MinValue};
        bool Select(TurnState t)=>range switch {TokenDetailRange.CurrentTask=>latestKeys.Contains((t.Session,t.Turn)),TokenDetailRange.CurrentConversation=>sessions.Contains(t.Session),_=>t.Start<=now&&(t.End??now)>=start};
        return BuildDetails(ordered.Where(Select).ToArray(),start,now);
    }
    private TokenDetailView BuildDetails(TurnState[] chosen,DateTimeOffset start,DateTimeOffset now)
    {
        bool KnownWall(TurnState t)=>t.ReliableStart&&(t.End.HasValue||Live(t,now));
        var keys=chosen.Select(t=>(t.Session,t.Turn)).ToHashSet();
        var usageEvents=events.Values.Where(e=>keys.Contains((e.Session,e.Turn))&&e.Stamp>=start&&e.Stamp<=now).ToArray();
        bool In(DateTimeOffset t)=>t>=start&&t<=now;
        (DateTimeOffset Start,DateTimeOffset End) Clip(DateTimeOffset a,DateTimeOffset b)=>(a<start?start:a,b>now?now:b);
        IEnumerable<(DateTimeOffset Start,DateTimeOffset End)> ToolIntervals(IEnumerable<TurnState> rows)=>rows.SelectMany(t=>t.Tools.Values).Where(i=>i.End>=start&&i.Start<=now).Select(i=>Clip(i.Start,i.End));
        int? Requests(IEnumerable<TurnState> rows){var ids=rows.SelectMany(t=>t.Requests.Where(p=>In(p.Value)).Select(p=>(t.Session,t.Turn,p.Key))).Distinct().Count();return ids>0?ids:null;}
        int? Tools(IEnumerable<TurnState> rows){var a=rows.ToArray();var ids=a.SelectMany(t=>t.Tools.Where(p=>p.Value.End>=start&&p.Value.Start<=now).Select(p=>(t.Session,t.Turn,p.Key)).Concat(t.ToolStarts.Where(p=>In(p.Value)).Select(p=>(t.Session,t.Turn,p.Key)))).Distinct().Count();return ids>0?ids:a.Length>0&&a.All(t=>!t.Partial&&!t.ToolUnknown)?0:null;}
        TimeSpan? ToolTime(IEnumerable<TurnState> rows)=>Union(ToolIntervals(rows))??(Tools(rows)==0?TimeSpan.Zero:null);
        static double? Rate(IEnumerable<Delta> deltas){var a=deltas.Where(x=>x.Rate is not null).ToArray();double seconds=a.Sum(x=>(x.Rate!.End-x.Rate.Start).TotalSeconds);return seconds>0?a.Sum(x=>(double)x.Usage.Whole.Output)/seconds:null;}
        var byTurn=usageEvents.ToLookup(x=>(x.Session,x.Turn));
        var details=chosen.Select(t=>{
            var e=byTurn[(t.Session,t.Turn)].ToArray();
            return new AccountedTurn(t.Session,t.Turn,t.Start,t.End,Combine(e,t.Partial||t.Start<start),Requests(new[]{t}),Tools(new[]{t}),
                KnownWall(t)?Union(new[]{Clip(t.Start,t.End??now)}):null,ToolTime(new[]{t}),Rate(e),titles.GetValueOrDefault(t.Session),
                t.Partial||t.Start<start||partial||e.Any(d=>d.Usage.Whole.Output>0&&d.Rate is null));
        }).ToArray();
        return new(Combine(usageEvents,chosen.Any(t=>t.Partial||t.Start<start)),details,Requests(chosen),Tools(chosen),
            chosen.All(KnownWall)?Union(chosen.Select(t=>Clip(t.Start,t.End??now))):null,ToolTime(chosen),Rate(usageEvents),true);
    }
}
