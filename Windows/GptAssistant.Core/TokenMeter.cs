using System.Globalization;
using System.Text.Json;
namespace GptAssistant.Core;

/// <summary>Verified counters; cached input and reasoning output are subsets.</summary>
public readonly record struct TokenUsage(long Input,long Output,long Total)
{
    public static TokenUsage Zero=>new(0,0,0);
    private const long Limit=1_000_000_000_000;
    private static bool Read(JsonElement value,string name,out long result)
    {
        result=0;return value.ValueKind==JsonValueKind.Object&&value.TryGetProperty(name,out var field)
            &&field.ValueKind==JsonValueKind.Number&&field.TryGetInt64(out result)&&result>=0&&result<=Limit;
    }
    private static bool Optional(JsonElement value,string name,long maximum) =>
        !value.TryGetProperty(name,out var field)||(field.ValueKind==JsonValueKind.Number&&field.TryGetInt64(out long n)&&n>=0&&n<=maximum);
    public static bool TryRead(JsonElement usage,out TokenUsage result)
    {
        result=default;
        if(!Read(usage,"input_tokens",out long input)||!Read(usage,"output_tokens",out long output))return false;
        long total=input+output;
        if(total>Limit||(usage.TryGetProperty("total_tokens",out _)&&(!Read(usage,"total_tokens",out long supplied)||supplied!=total))
          ||!Optional(usage,"cached_input_tokens",input)||!Optional(usage,"reasoning_output_tokens",output))return false;
        result=new(input,output,total);return true;
    }
    public bool TryDelta(TokenUsage old,out TokenUsage delta)
    {
        delta=default;if(Input<old.Input||Output<old.Output||Total<old.Total)return false;
        delta=new(Input-old.Input,Output-old.Output,Total-old.Total);
        return delta.Input+delta.Output==delta.Total;
    }
}
public sealed record TokenDisplayOptions(bool Speed=false,bool Current=false,bool Conversation=false,bool Duration=false)
{
    [System.Text.Json.Serialization.JsonIgnore] public bool Any=>Speed||Current||Conversation||Duration;
    [System.Text.Json.Serialization.JsonIgnore] public bool Counters=>Speed||Current||Conversation;
    public static TokenDisplayOptions All {get;}=new(true,true,true,true);
    // Current amount and speed share the same bounded input/output events.
    // Duration is already needed internally for grouping; no token_count read
    // when neither amount/speed nor conversation is selected.
    public TokenDisplayOptions Collection()=>new(Speed||Current,Speed||Current,Conversation,Any);
}
public enum TokenPhase { Unknown, Generating, Paused, Ended }
public sealed record TokenRate(double TokensPerSecond,DateTimeOffset Start,DateTimeOffset End);
// Cumulative per-turn observation. Only validated, positive output deltas enter the sums.
public readonly record struct GenerationTotals(double Output,double Seconds,bool Incomplete=false)
{
    public double? Average=>Seconds>0&&double.IsFinite(Seconds)&&Output/Seconds is >0 and <=10000?Output/Seconds:null;
    public static string Label(double speed,bool partial,bool compact=false,bool card=false)
    {
        string prefix=(compact||card)?(partial?"均* ":"均 "):(partial?"部分平均 ":"平均 ");
        return prefix+(speed<.5?"<1":"≈"+Math.Round(speed,MidpointRounding.AwayFromZero).ToString(CultureInfo.InvariantCulture))+(compact?" /s":" tok/s");
    }
}
public sealed record TokenTask(Guid Key,DateTimeOffset Start,DateTimeOffset? End,DateTimeOffset Stamp,
    long? Tokens,bool Partial,TokenRate? Rate,TokenPhase Phase,Guid? SessionKey=null,long? ConversationTotal=null,
    bool ReliableStart=true,bool ReliableEnd=true)
{
    public GenerationTotals Generation {get;init;}
    public string? AverageLabel {get;init;}
    public TimeSpan? Elapsed(DateTimeOffset now)
    {
        var end=End??now;
        return ReliableStart&&(End is null||ReliableEnd)&&end>=Start?end-Start:null;
    }
}
public sealed record TokenBatch(IReadOnlyList<TokenTask> Tasks,long? Total,bool Partial,double? Rate,bool RatePartial)
{
    public static TokenBatch Empty {get;}=new(Array.Empty<TokenTask>(),null,true,null,false);
    public static string FormatTotal(decimal value)
    {
        string exact=value.ToString("N0",CultureInfo.InvariantCulture);
        if(value<10000)return exact;
        return exact+"（约"+ApproximateTotal(value)+"）";
    }
    private static string ApproximateTotal(decimal value)
    {
        var (unit,suffix)=value>=99_500_000?(100_000_000m,"亿"):value>=9_999_500?(10_000_000m,"千万"):(10_000m,"万");
        return Math.Round(value/unit,1,MidpointRounding.AwayFromZero).ToString("0.#",CultureInfo.InvariantCulture)+suffix;
    }
    public static string Amount(long? tokens,bool partial)=>tokens is long n?(partial?"≥":"")+FormatTotal(n):"未知";
    private static string ShortAmount(long? tokens,bool partial)
    {
        if(tokens is not long n)return "--";
        string text=n<10000?n.ToString("N0",CultureInfo.InvariantCulture):ApproximateTotal(n);
        return (partial?"≥":"")+text;
    }
    private bool Finished=>Tasks.Count>0&&Tasks.All(t=>t.End.HasValue);
    private const string AverageNote="有效阶段输出（含推理）÷各任务有效生成秒数之和，含请求开销，排除工具和等待。均* 表示部分平均：只有有效生成区间计入平均速度。";
    public string Label=>Tasks.Count==0?"Token --":ShortAmount(Total,Partial)+" tok · "+
        (Finished?(Rate is double mean?GenerationTotals.Label(mean,RatePartial,true):"— /s"):Rate is double rate?"≈"+Math.Round(rate).ToString(CultureInfo.InvariantCulture)+" /s"+(RatePartial?"*":""):
          Tasks.Where(x=>x.End==null).All(x=>x.Phase==TokenPhase.Paused)?"暂停":"— tok/s");
    public string CardSpeedLabel=>Finished&&Rate is double mean?GenerationTotals.Label(mean,RatePartial,card:true):SpeedLabel;
    public string SpeedLabel=>Tasks.Count==0?"— tok/s":
        Finished?(Rate is double mean?GenerationTotals.Label(mean,RatePartial):"— tok/s"):
        Rate is double rate?"≈"+Math.Round(rate).ToString(CultureInfo.InvariantCulture)+" tok/s"+(RatePartial?"*":""):
        Tasks.Where(x=>x.End==null).All(x=>x.Phase==TokenPhase.Paused)?"暂停":"— tok/s";
    public string CurrentLabel=>Total is null?"未知":ShortAmount(Total,Partial);
    public long? ConversationTotal
    {
        get
        {
            if(Tasks.Count==0||Tasks.Any(t=>t.SessionKey is null))return null;
            long total=0;
            foreach(var group in Tasks.GroupBy(t=>t.SessionKey))
            {
                var latest=group.Max(t=>t.Stamp);
                var values=group.Where(t=>t.Stamp==latest).Select(t=>t.ConversationTotal).Distinct().ToArray();
                if(values.Length!=1||values[0] is not long value||total>long.MaxValue-value)return null;
                total+=value;
            }
            return total;
        }
    }
    public string ConversationLabel=>ConversationTotal is null?"未知":ShortAmount(ConversationTotal,false);
    public TimeSpan? Elapsed(DateTimeOffset now)
    {
        if(Tasks.Count==0||Tasks.Any(t=>t.Elapsed(now) is null))return null;
        var intervals=Tasks.OrderBy(t=>t.Start).ToArray();
        DateTimeOffset start=intervals[0].Start,end=intervals[0].End??now;
        long ticks=0;
        foreach(var task in intervals.Skip(1))
        {
            var taskEnd=task.End??now;
            if(task.Start>end){ticks+=(end-start).Ticks;start=task.Start;end=taskEnd;}
            else if(taskEnd>end)end=taskEnd;
        }
        return TimeSpan.FromTicks(ticks+(end-start).Ticks);
    }
    public static string DurationLabel(TimeSpan? duration)
    {
        if(duration is not TimeSpan d||d<TimeSpan.Zero)return "未知";
        long seconds=(long)d.TotalSeconds;
        return seconds<60?seconds+" 秒":seconds/60+" 分 "+seconds%60+" 秒";
    }
    public string DisplayDetail(TokenDisplayOptions options,DateTimeOffset now)
    {
        var details=new List<string>();
        if(options.Current)details.Add("本次 Token："+Amount(Total,Partial)+"（根任务；输入+输出，缓存及推理不重复）");
        if(options.Conversation)details.Add("完整对话累计 Token："+Amount(ConversationTotal,false)+"（按会话去重；未知不推算）");
        if(options.Duration)details.Add("运行时间："+DurationLabel(Elapsed(now))+"（含工具、等待；并发按墙钟区间并集，不相加）");
        if(options.Speed)details.Add("速率："+SpeedLabel+(Finished?"（"+AverageNote+"）":"（最近生成区间估算；* 部分共同区间）"));
        details.AddRange(Tasks.Select((t,i)=>DisplayTask(t,i,options,now)));
        return string.Join("\n",details);
    }
    public static string DisplayTask(TokenTask t,int i,TokenDisplayOptions options,DateTimeOffset now)
    {
        var fields=new List<string>{"任务 "+(i+1)};
        if(options.Current)fields.Add("本次 "+Amount(t.Tokens,t.Partial));
        if(options.Conversation)fields.Add("对话累计 "+Amount(t.ConversationTotal,false));
        if(options.Duration)fields.Add(DurationLabel(t.Elapsed(now)));
        if(options.Speed)fields.Add(t.AverageLabel??(t.End==null&&t.Phase==TokenPhase.Generating&&t.Rate is {} r?"≈"+Math.Round(r.TokensPerSecond).ToString(CultureInfo.InvariantCulture)+" tok/s":t.Phase==TokenPhase.Paused?"暂停":"— tok/s"));
        return string.Join(" · ",fields);
    }
    public TokenBatch At(DateTimeOffset now)
    {
        if(Tasks.Count==0)return this;
        if(Finished)return now-Tasks.Max(t=>t.End!.Value)>TimeSpan.FromMinutes(10)?Empty:this;
        bool Recent(TokenRate r)=>r.End<=now&&now-r.End<=TimeSpan.FromSeconds(15);
        if(Tasks.Any(t=>t.Rate is {} r&&!Recent(r)))
        {
            var cleaned=Tasks.Select(t=>t.Rate is {} r&&!Recent(r)?t with {Rate=null}:t).ToArray();
            return (this with {Tasks=cleaned}).At(now);
        }
        if(Rate is null)return this;
        var active=Tasks.Where(t=>t.End is null).ToArray();
        var rates=active.Where(t=>t.Phase==TokenPhase.Generating&&t.Rate is {} r&&Recent(r)).Select(t=>t.Rate!).ToArray();
        double? value=rates.Length>0&&rates.Max(r=>r.Start)<rates.Min(r=>r.End)?rates.Sum(r=>r.TokensPerSecond):null;
        return this with {Rate=value,RatePartial=value.HasValue&&rates.Length<active.Length};
    }
    public string Detail=>"本批 "+Amount(Total,Partial)+" Token\n"+string.Join("\n",new[]{"本地可见任务；输入+输出，缓存及推理不重复计入；非套餐扣减。",Finished?SpeedLabel+" "+AverageNote:"速率为最近生成阶段估算（含推理），不是纯解码实时速度。* 仅部分共同区间。"}
        .Concat(Tasks.Select((task,i)=>TaskDetail(task,i))));
    public static string TaskDetail(TokenTask t,int i)=>"任务 "+(i+1)+" · "+Amount(t.Tokens,t.Partial)+" tokens · "+
        (t.End!=null?"已结束":t.Phase==TokenPhase.Paused?"暂停":"进行中")+
        (t.AverageLabel is {} label?" · "+label:t.End==null&&t.Phase==TokenPhase.Generating&&t.Rate is {} r?" · 上段≈"+Math.Round(r.TokensPerSecond).ToString(CultureInfo.InvariantCulture)+" tok/s":"");
}
/// <summary>Ephemeral per-file meter: no raw content retained, only counters and bounded IDs.</summary>
public sealed class TokenMeter
{
    private readonly TokenDisplayOptions display;
    public TokenMeter(TokenDisplayOptions? display=null)=>this.display=display??TokenDisplayOptions.All;
    private Guid? sessionKey;
    private long? conversationTotal;
    private bool cumulativeBroken,reliableEnd=true,published;
    private TokenUsage? previous;
    private bool fresh,seenTask,subagent,rootSource,unsafeTask;
    private string? turn,model;
    private Guid key;
    private DateTimeOffset started,lastStamp;
    private DateTimeOffset? segmentStart,terminal,ended;
    private long? tokens;
    private bool partial,invalidSegment,approval,countedWhileTool,requireFreshLast;
    private TokenRate? rate;
    private GenerationTotals generation;
    private TokenPhase phase;
    private readonly HashSet<string> tools=new(StringComparer.Ordinal);
    public bool Active=>turn!=null&&ended==null;
    public void ClassifySource(JsonElement source,bool completeInitialSequence)
    {
        if(source.ValueKind==JsonValueKind.Object||(source.ValueKind==JsonValueKind.String&&source.GetString()!.Contains("subagent",StringComparison.OrdinalIgnoreCase)))subagent=true;
        rootSource=source.ValueKind==JsonValueKind.String&&!subagent&&!string.IsNullOrWhiteSpace(source.GetString());
        if(!completeInitialSequence){seenTask=true;fresh=false;}
        else if(!seenTask&&previous is null&&rootSource)fresh=true;
    }
    public void ClassifyMetadata(JsonElement p,bool completeInitialSequence)
    {
        scope.Classify(p);
        if(scope.Excluded)subagent=true;
        bool independent=QuotaJson.Get(p,"forked_from_id").ValueKind is JsonValueKind.Undefined or JsonValueKind.Null &&
            QuotaJson.Get(p,"parent_thread_id").ValueKind is JsonValueKind.Undefined or JsonValueKind.Null;
        ClassifySource(QuotaJson.Get(p,"source"),completeInitialSequence&&independent);
        var id=Id(p,"id");
        if(display.Conversation&&rootSource&&independent&&!string.IsNullOrWhiteSpace(id))
            sessionKey=new Guid(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes("session:"+id)).AsSpan(0,16));
    }
    private static string? Id(JsonElement p,string name)=>QuotaJson.Text(p,name,256);
    private DesktopTurnScope scope=new();
    private TokenTask Snapshot(DateTimeOffset stamp)=>new(key,started,ended,stamp,display.Current?tokens:null,partial,display.Speed?rate:null,phase,sessionKey,conversationTotal,rootSource,reliableEnd){Generation=generation};
    private void MarkPartial(){partial=true;invalidSegment=true;rate=null;}
    public IReadOnlyList<TokenTask> Retire(DateTimeOffset now)
    {
        if(!Active)return Array.Empty<TokenTask>();
        MarkPartial();reliableEnd=false;conversationTotal=null;ended=now<started?started:now;phase=TokenPhase.Ended;var item=Snapshot(lastStamp);turn=null;
        bool visible=published;published=false;return visible?new[]{item}:Array.Empty<TokenTask>();
    }
    public IReadOnlyList<TokenTask> Invalidate(DateTimeOffset now)
    {
        if(!Active)return Array.Empty<TokenTask>();
        MarkPartial();previous=null;conversationTotal=null;segmentStart=null;terminal=null;return published?new[]{Snapshot(lastStamp)}:Array.Empty<TokenTask>();
    }
    // A startup or reconciliation read can contain only events predating the
    // subscription. Recover at most a recently observed, unfinished verified
    // root turn, never replay a completed turn or fabricate stale speed.
    internal IReadOnlyList<TokenTask> RecoverActive(DateTimeOffset now)
    {
        if(!Active||published||!rootSource||unsafeTask||lastStamp>now+TimeSpan.FromSeconds(5)||
            now-lastStamp>TimeSpan.FromMinutes(2))return Array.Empty<TokenTask>();
        published=true;
        return new[]{Snapshot(lastStamp)};
    }
    private void BeginSegment(DateTimeOffset stamp)
    {segmentStart=stamp;terminal=null;invalidSegment=false;countedWhileTool=false;phase=approval||tools.Count>0?TokenPhase.Paused:TokenPhase.Generating;}
    public IReadOnlyList<TokenTask> Process(string? type,JsonElement p,DateTimeOffset stamp,DateTimeOffset since)
    {
        // An authorized changed-file read may encounter the start of a task
        // before the option was enabled. Reconstruct bounded state, but never
        // publish completed historical rows or trigger old task actions.
        var reports=ProcessCore(type,p,stamp);
        if(stamp<since&&Active)generation=generation with {Incomplete=true};
        if(stamp<since)return Array.Empty<TokenTask>();
        if(Active&&reports.Any(t=>t.Key==key&&t.End is null))published=true;
        else if(Active&&!published&&reports.Count==0&&rootSource&&type!="session_meta")
        {published=true;return new[]{Snapshot(lastStamp)};}
        return reports;
    }
    private IReadOnlyList<TokenTask> ProcessCore(string? type,JsonElement p,DateTimeOffset stamp)
    {
        var result=new List<TokenTask>(2);
        if(p.ValueKind!=JsonValueKind.Object)return result;
        string? kind=Id(p,"type"),id=Id(p,"turn_id");
        if(type=="session_meta")
        {
            ClassifyMetadata(p,true);
            return result;
        }
        if(subagent)return result;
        if(!scope.Accepts(type,p))
        {
            if(Active){previous=null;conversationTotal=null;unsafeTask=true;MarkPartial();result.Add(Snapshot(stamp));}
            return result;
        }
        if(Active&&stamp<started){previous=null;conversationTotal=null;MarkPartial();return new[]{Snapshot(lastStamp)};}
        if(type=="event_msg"&&kind=="task_started"&&id!=null)
        {
            if(Active&&id==turn)return result;
            bool overlap=Active;
            if(overlap)result.AddRange(Retire(stamp));
            bool firstFresh=fresh&&!seenTask&&previous is null;seenTask=true;
            if(firstFresh)previous=TokenUsage.Zero;
            generation=default;published=false;
            turn=id;key=new Guid(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(id)).AsSpan(0,16));started=stamp;lastStamp=stamp;ended=null;reliableEnd=true;model=null;tokens=null;
            partial=overlap||previous is null||!rootSource;unsafeTask=overlap||!rootSource;rate=null;tools.Clear();approval=false;segmentStart=null;terminal=null;
            invalidSegment=overlap;countedWhileTool=false;requireFreshLast=firstFresh;phase=TokenPhase.Unknown;
            result.Add(Snapshot(stamp));return result;
        }
        if(type=="event_msg"&&kind=="token_count")
        {
            if(!display.Counters)return result;
            var info=QuotaJson.Get(p,"info");var cumulative=QuotaJson.Get(info,"total_token_usage");
            if(cumulative.ValueKind is JsonValueKind.Null or JsonValueKind.Undefined)return result;
            if(!TokenUsage.TryRead(cumulative,out var total))
            {previous=null;conversationTotal=null;return Invalidate(stamp);}
            if(Active&&id!=null&&id!=turn){previous=null;conversationTotal=null;unsafeTask=true;MarkPartial();return new[]{Snapshot(stamp)};}
            if(Active&&unsafeTask){previous=null;conversationTotal=null;return result;}
            if(Active&&stamp<lastStamp){previous=null;conversationTotal=null;MarkPartial();return new[]{Snapshot(lastStamp)};}
            var old=previous;previous=total;
            if(old is TokenUsage former&&!total.TryDelta(former,out _))cumulativeBroken=true;
            if(display.Conversation&&sessionKey is not null&&!cumulativeBroken)
                conversationTotal=total.Total;
            else conversationTotal=null;
            if(!Active)return result;
            lastStamp=stamp;
            if(old is null||!total.TryDelta(old.Value,out var delta))
            {MarkPartial();segmentStart=null;terminal=null;return new[]{Snapshot(stamp)};}
            var last=QuotaJson.Get(info,"last_token_usage");
            bool hasLast=last.ValueKind is not (JsonValueKind.Null or JsonValueKind.Undefined);
            bool validLast=hasLast&&TokenUsage.TryRead(last,out var parsed)&&parsed==delta;
            if(delta.Total==0)
            {
                if(tokens is null&&validLast){tokens=0;result.Add(Snapshot(stamp));}
                else if(display.Conversation)result.Add(Snapshot(stamp));
                return result;
            }
            bool freshRequired=requireFreshLast;requireFreshLast=false;
            if((hasLast||freshRequired)&&!validLast){MarkPartial();BeginSegment(stamp);return new[]{Snapshot(stamp)};}
            if(tokens.GetValueOrDefault()<=long.MaxValue-delta.Total)tokens=tokens.GetValueOrDefault()+delta.Total;
            else MarkPartial();
            rate=null;
            if(display.Speed&&model!=null&&!invalidSegment&&!approval&&validLast&&delta.Output>0&&segmentStart is {} begin&&terminal is {} end&&end<=stamp)
            {
                double seconds=(end-begin).TotalSeconds;
                double speed=seconds>0?delta.Output/seconds:0;
                if(seconds>=.25&&seconds<=120&&speed>0&&speed<=10000)rate=new(speed,begin,end);
            }
            if(display.Speed&&delta.Output>0)
                generation=rate is {} sample
                    ?new(generation.Output+delta.Output,generation.Seconds+(sample.End-sample.Start).TotalSeconds,generation.Incomplete)
                    :generation with {Incomplete=true};
            if(tools.Count>0||approval)
            {countedWhileTool=true;segmentStart=null;terminal=null;phase=TokenPhase.Paused;}
            else BeginSegment(stamp);
            result.Add(Snapshot(stamp));return result;
        }
        if(!Active)return result;
        if(id!=null&&id!=turn){if(type=="event_msg"){previous=null;conversationTotal=null;unsafeTask=true;MarkPartial();result.Add(Snapshot(stamp));}return result;}
        if(stamp<lastStamp){MarkPartial();return new[]{Snapshot(lastStamp)};}
        lastStamp=stamp;
        if(type=="turn_context"&&id==turn)
        {
            var next=Id(p,"model");
            if(next==null){MarkPartial();}
            else if(model==null){model=next;BeginSegment(stamp);}
            else if(next!=model){model=next;invalidSegment=true;rate=null;segmentStart=null;terminal=null;}
            result.Add(Snapshot(stamp));return result;
        }
        if(type=="event_msg"&&id==turn&&(kind is "task_complete" or "turn_aborted"))
        {
            if(kind=="turn_aborted"||invalidSegment)generation=generation with {Incomplete=true};
            rate=null;ended=stamp;phase=TokenPhase.Ended;result.Add(Snapshot(stamp));turn=null;return result;
        }
        bool changed=false;
        if(type=="response_item")
        {
            if(kind=="message"&&Id(p,"role")=="assistant"&&tools.Count==0&&!approval){terminal=stamp;changed=true;}
            else if(kind is "function_call" or "custom_tool_call" or "web_search_call" or "computer_call" or "mcp_tool_call")
            {
                string? call=Id(p,"call_id");
                if(tools.Count==0&&!approval)terminal=stamp;else invalidSegment=true;
                if(call==null||tools.Count>=64){invalidSegment=true;approval=true;}else tools.Add(call);
                if(Id(p,"name") is "request_user_input" or "request_user_input_async" or "request_permissions"){approval=true;invalidSegment=true;}
                phase=TokenPhase.Paused;changed=true;
            }
            else if(kind is "function_call_output" or "custom_tool_call_output" or "computer_call_output" or "mcp_tool_call_output")
            {
                string? call=Id(p,"call_id");
                if(call==null||!tools.Remove(call)){invalidSegment=true;}
                if(tools.Count==0&&!approval&&countedWhileTool)BeginSegment(stamp);
                changed=true;
            }
            else if(kind=="message"&&Id(p,"role")=="user"){invalidSegment=true;changed=true;}
        }
        else if(type=="event_msg")
        {
            if(kind is "exec_approval_request" or "apply_patch_approval_request" or "request_user_input" or "request_permissions")
            {approval=true;invalidSegment=true;phase=TokenPhase.Paused;changed=true;}
            else if(kind is "approval_response" or "request_resolved")
            {approval=false;invalidSegment=true;changed=true;}
            else if(kind!=null&&(kind.EndsWith("_begin",StringComparison.Ordinal)||kind.EndsWith("_end",StringComparison.Ordinal))&&
                 (kind.Contains("exec",StringComparison.Ordinal)||kind.Contains("tool_call",StringComparison.Ordinal)||kind.Contains("patch",StringComparison.Ordinal)))
            {if(tools.Count==0){invalidSegment=true;phase=TokenPhase.Paused;}changed=true;}
        }
        if(changed)result.Add(Snapshot(stamp));
        return result;
    }
}
/// <summary>Overlapping root turns form batches by observed event intervals, not delivery order.</summary>
public sealed class TokenBatchBook
{
    private readonly Dictionary<Guid,TokenTask> tasks=new();
    private bool overflow;
    public void Clear(){tasks.Clear();overflow=false;}
    public void Apply(IEnumerable<TokenTask> reports)
    {
        foreach(var task in reports)
        {
            var update=task;
            if(tasks.TryGetValue(task.Key,out var old))
            {
                if(old.Stamp>task.Stamp||(old.End!=null&&task.End==null))continue;
                // A mirrored lifecycle event can omit the earlier counters.
                if(old.Generation.Output>task.Generation.Output)
                    update=task with {Generation=old.Generation with {Incomplete=true}};
            }
            if(!tasks.ContainsKey(task.Key)&&tasks.Count>=128)
            {
                var oldest=tasks.Values.Where(x=>x.End!=null).OrderBy(x=>x.End).FirstOrDefault();
                if(oldest is null){overflow=true;continue;}
                tasks.Remove(oldest.Key);overflow=true;
            }
            tasks[task.Key]=update.AverageLabel==null?update:update with {AverageLabel=null};
        }
    }
    public TokenBatch View(DateTimeOffset now)
    {
        var ordered=tasks.Values.Where(t=>t.Start<=now+TimeSpan.FromSeconds(5)).OrderBy(t=>t.Start).ThenBy(t=>t.Key).ToArray();
        if(ordered.Length==0)return TokenBatch.Empty;
        var batch=new List<TokenTask>();DateTimeOffset limit=DateTimeOffset.MinValue;
        foreach(var t in ordered)
        {
            if(batch.Count>0&&t.Start>=limit)batch.Clear();
            batch.Add(t);var end=t.End??DateTimeOffset.MaxValue;
            limit=batch.Count==1||end>limit?end:limit;
        }
        long? total=null;bool partial=overflow||batch.Any(x=>x.Partial||x.Tokens==null);
        foreach(var t in batch)if(t.Tokens is long valid){if(total.GetValueOrDefault()<=long.MaxValue-valid)total=total.GetValueOrDefault()+valid;else partial=true;}
        var active=batch.Where(t=>t.End==null).ToArray();
        if(active.Length==0)
        {
            if(now-limit>TimeSpan.FromMinutes(10))return TokenBatch.Empty;
            var totals=new GenerationTotals(batch.Sum(t=>t.Generation.Output),batch.Sum(t=>t.Generation.Seconds));
            bool Missing(TokenTask t)=>overflow||t.Partial||!t.ReliableStart||!t.ReliableEnd||t.Generation.Incomplete;
            var finished=batch.Select(t=>t with {Rate=null,AverageLabel=t.Generation.Average is double mean
                ?GenerationTotals.Label(mean,Missing(t)):"— tok/s"}).ToArray();
            return new(finished,total,partial,totals.Average,batch.Any(Missing));
        }
        var rates=active.Where(t=>t.Phase==TokenPhase.Generating&&t.Rate is {} r&&r.End<=now&&now-r.End<=TimeSpan.FromSeconds(15)).Select(t=>t.Rate!).ToArray();
        double? aggregate=null;
        if(!overflow&&rates.Length>0&&rates.Max(r=>r.Start)<rates.Min(r=>r.End))aggregate=rates.Sum(r=>r.TokensPerSecond);
        return new(batch.ToArray(),total,partial,aggregate,aggregate.HasValue&&rates.Length<active.Length);
    }
}
