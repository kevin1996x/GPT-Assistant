using System.Text.Json;

namespace GptAssistant.Core;

public enum MotionSignalKind { Start, Wait, Resume, Complete, Fail, Cancel }
public sealed record MotionSignal(MotionSignalKind Kind,string TurnId);
public enum MotionKind { Idle=0, RunningRight=1, RunningLeft=2, Waving=3, Jumping=4, Failed=5, Waiting=6, Working=7, Review=8, Look=9 }
public sealed record MotionPose(int Row,int Column);

public sealed class AtlasTiming
{
    private static readonly string[] Codes=["idle","running-right","running-left","waving","jumping","failed","waiting","working","review","look"];
    private readonly int[][] delays;
    private AtlasTiming(int[][] delays)=>this.delays=delays;
    public static AtlasTiming Load(string path)
    {
        using var input=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read);
        if(input.Length>1024*1024)throw new InvalidDataException("Atlas metadata exceeds 1 MiB.");
        using var doc=JsonDocument.Parse(input,new JsonDocumentOptions{MaxDepth=32});
        var states=doc.RootElement.GetProperty("states");
        if(states.ValueKind!=JsonValueKind.Array||states.GetArrayLength()!=Codes.Length)throw new InvalidDataException("Unexpected atlas rows.");
        var parsed=new int[Codes.Length][];
        for(int row=0;row<Codes.Length;row++)
        {
            var state=states[row];
            if(state.GetProperty("code").GetString()!=Codes[row])throw new InvalidDataException("Unexpected atlas row order.");
            var timing=state.GetProperty("delay");
            if(timing.ValueKind!=JsonValueKind.Array||timing.GetArrayLength()!=(row==9?16:8))throw new InvalidDataException("Unexpected frame count.");
            parsed[row]=timing.EnumerateArray().Select(e=>e.GetInt32()).ToArray();
            if(parsed[row].Any(t=>t<1||t>2000))throw new InvalidDataException("Invalid frame duration.");
        }
        return new(parsed);
    }
    public TimeSpan Duration(MotionKind kind)=>TimeSpan.FromMilliseconds(delays[(int)kind].Sum());
    public MotionPose Frame(MotionKind kind,TimeSpan elapsed)
    {
        int row=(int)kind;var times=delays[row];
        double remaining=Math.Max(0,elapsed.TotalMilliseconds)%times.Sum();
        for(int column=0;column<times.Length;column++)
        {if(remaining<times[column])return new(row+column/8,column%8);remaining-=times[column];}
        return new(row,0);
    }
}

/// <summary>Bounded task state; waiting overrides working, which overrides completion.</summary>
public sealed class MotionStateMachine
{
    private AtlasTiming timing;
    private readonly object sync=new();
    private readonly Dictionary<string,DateTimeOffset> active=new(StringComparer.Ordinal),waiting=new(StringComparer.Ordinal);
    private readonly HashSet<string> recent=new(StringComparer.Ordinal);
    private readonly Queue<string> recentOrder=new();
    private (MotionKind Kind,DateTimeOffset At)? result;
    private bool greeting;
    private TimeSpan greetingTime;
    private DateTimeOffset? lastVisible, idleSince;
    public MotionStateMachine(AtlasTiming timing,bool greet=false){this.timing=timing;Reset(greet);}
    /// <summary>Use the selected role timing without losing active tasks or approvals.</summary>
    public void SetTiming(AtlasTiming timing){ArgumentNullException.ThrowIfNull(timing);lock(sync)this.timing=timing;}
    public void Reset(bool greet=false)
    {
        lock(sync){active.Clear();waiting.Clear();recent.Clear();recentOrder.Clear();result=null;greeting=greet;greetingTime=TimeSpan.FromSeconds(-1);lastVisible=idleSince=null;}
    }
    private void Prune(DateTimeOffset now)
    {
        foreach(var id in active.Where(x=>now-x.Value>TimeSpan.FromHours(1)&&(!waiting.TryGetValue(x.Key,out var w)||now-w>TimeSpan.FromHours(1))).Select(x=>x.Key).ToArray())
        {active.Remove(id);waiting.Remove(id);}
        if(result is {} finished && now-finished.At>=Multiply(timing.Duration(finished.Kind),finished.Kind==MotionKind.Failed?3:4))result=null;
    }
    private static TimeSpan Multiply(TimeSpan duration,double count)=>TimeSpan.FromTicks((long)(duration.Ticks*count));
    public bool IsBusy {get{lock(sync)return active.Count>0||result is not null||greeting;}}
    public void Receive(MotionSignal signal,DateTimeOffset now)
    {
        if(string.IsNullOrWhiteSpace(signal.TurnId)||signal.TurnId.Length>256)return;
        lock(sync)
        {
            Prune(now);
            var id=signal.TurnId;
            switch(signal.Kind)
            {
                case MotionSignalKind.Start:
                    if(recent.Contains(id)||active.ContainsKey(id)||active.Count>=512)return;
                    active[id]=now;result=null;greeting=false;break;
                case MotionSignalKind.Wait:
                    if(!active.ContainsKey(id))return;
                    waiting[id]=now;result=null;greeting=false;break;
                case MotionSignalKind.Resume:
                    if(waiting.Remove(id))active[id]=now;
                    break;
                case MotionSignalKind.Cancel:
                case MotionSignalKind.Complete:
                case MotionSignalKind.Fail:
                    if(!recent.Add(id))return;
                    recentOrder.Enqueue(id);
                    if(recentOrder.Count>512)recent.Remove(recentOrder.Dequeue());
                    active.Remove(id);waiting.Remove(id);
                    if(signal.Kind!=MotionSignalKind.Cancel)
                    {greeting=false;if(active.Count==0&&waiting.Count==0)result=(signal.Kind==MotionSignalKind.Fail?MotionKind.Failed:MotionKind.Jumping,now);}
                    break;
            }
        }
    }
    public MotionPose Current(DateTimeOffset now,bool visible=true)
    {
        lock(sync)
        {
            Prune(now);
            idleSince??=now;
            if(!visible){lastVisible=null;return timing.Frame(MotionKind.Idle,TimeSpan.Zero);}
            var visibleDelta=lastVisible is DateTimeOffset last&&now>last?now-last:TimeSpan.Zero;
            lastVisible=now;
            if(waiting.Count>0)
            {
                double seconds=Math.Max(0,(now-waiting.Values.Max()).TotalSeconds)%18;
                return TimeSpan.FromSeconds(seconds)<Multiply(timing.Duration(MotionKind.Waiting),3)?timing.Frame(MotionKind.Waiting,TimeSpan.FromSeconds(seconds)):new MotionPose(6,4);
            }
            if(active.Count>0)
            {
                var work=Multiply(timing.Duration(MotionKind.Working),8);
                var period=work+timing.Duration(MotionKind.Review);
                var t=TimeSpan.FromTicks(Math.Max(0,(now-active.Values.Max()).Ticks)%period.Ticks);
                return t<work?timing.Frame(MotionKind.Working,t):timing.Frame(MotionKind.Review,t-work);
            }
            if(result is {} done)return timing.Frame(done.Kind,now-done.At);
            if(greeting)
            {
                greetingTime+=visibleDelta;
                if(greetingTime>=Multiply(timing.Duration(MotionKind.Waving),5))greeting=false;
                else if(greetingTime>=TimeSpan.Zero)return timing.Frame(MotionKind.Waving,greetingTime);
            }
            return timing.Frame(MotionKind.Idle,now-idleSince.Value);
        }
    }
}
