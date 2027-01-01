using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using GptAssistant.Core;

internal static class Program
{
    private static int assertions;
    private static void Check(bool ok,string message)
    {assertions++;if(!ok)throw new InvalidOperationException(message);}
    private static DateTimeOffset Now => DateTimeOffset.UtcNow;
    private static DateTimeOffset Time(double seconds)=>DateTimeOffset.UnixEpoch+TimeSpan.FromSeconds(seconds);
    private static string Row(string eventType,string payload,DateTimeOffset now)
        => "{\"timestamp\":"+JsonSerializer.Serialize(now.ToString("O"))+",\"type\":"+JsonSerializer.Serialize(eventType)+",\"payload\":"+payload+"}";
    private static byte[] Bytes(string value)=>Encoding.UTF8.GetBytes(value);
    private static SessionUpdate Line(SessionParser parser,string body,string eventType,DateTimeOffset now,DateTimeOffset? since=null)
        =>parser.ParseLine(Bytes(Row(eventType,body,now)),since??now-TimeSpan.FromSeconds(1),now);
    private static void Signal(SessionUpdate update,MotionSignalKind kind,string turn)
        =>Check(update.Signals.SequenceEqual(new[]{new MotionSignal(kind,turn)}),$"Expected {kind}:{turn}");
    private static void NoSignal(SessionUpdate update)=>Check(update.Signals.Count==0,"Unexpected motion");
    private static QuotaLimits Q(DateTimeOffset now,int? a,int? b)=>new("plus",a is int p?new(92,300,now+TimeSpan.FromSeconds(p)):null,b is int s?new(47,10080,now+TimeSpan.FromSeconds(s)):null);

    private static void Quota()
    {
        var now=Time(2_000_000_000);
        var q=Q(now,-1,480);
        Check(q.NeedsUpdate(now),"independent windows");
        Check(q.Primary!.Remaining(now)==100&&q.Primary.IsEstimated(now)&&!q.Primary.IsValid(now),"expired forecast");
        Check(q.Secondary!.Remaining(now)==53&&q.Secondary.IsValid(now),"valid weekly quota");
        Check(q.Primary.BalanceLabel(now).Contains("待确认"),"forecast clearly marked");
        Check(Q(now,-240,1).Primary!.BalanceLabel(now)=="余量待确认","stale forecast");
        Check(Q(now,10,20).NextBoundary(now)==now.AddSeconds(10),"next boundary");
        Check(new QuotaWindow(0,300,now.AddSeconds(5580)).Countdown(now)=="1小时33分后重置","countdown hour");
        Check(new QuotaWindow(0,300,now.AddSeconds(86400)).Countdown(now)=="1天后重置","countdown day");
        Check(new QuotaWindow(0,300,now.AddSeconds(37.6)).Countdown(now)=="38秒后重置","countdown seconds");
        const string reply="""{"id":2,"result":{"rateLimits":{"limitId":"other"},"rateLimitsByLimitId":{"codex":{"planType":"plus","primary":{"usedPercent":2,"windowDurationMins":300,"resetsAt":9999999999},"secondary":{"usedPercent":47,"windowDurationMins":10080,"resetsAt":9999999999}}}}}""";
        var parsed=QuotaRpc.Parse(reply,now);
        Check(parsed?.Primary?.Remaining(now)==98&&parsed.Secondary?.Remaining(now)==53,"read-only codex bucket");
        Check(QuotaRpc.Parse("""{"id":2,"result":{"rateLimits":{"limitId":"review","primary":{"usedPercent":5}}}}""",now) is null,"reject unrelated limit");
        Check(QuotaRpc.Parse("""{"id":2,"error":{},"result":{"rateLimits":{"primary":{"usedPercent":5}}}}""",now) is null,"reject error reply");
        Check(QuotaRpc.Parse("""{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":5}}}}""",now) is null,"reject wrong request id");
        Check(QuotaRpc.Parse("""{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":-1}}}}""",now) is null,"reject negative percentage");
        Check(QuotaRpc.Parse("""{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":101}}}}""",now) is null,"reject invalid percentage");
        Check(QuotaRpc.Parse("""{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":5,"resetsAt":1e99}}}}""",now) is null,"reject invalid reset epoch");
        Check(QuotaRpc.Parse("""{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":0,"windowDurationMins":300,"resetsAt":1}}}}""",now)?.Primary?.ResetsAt is null,"unused expired window has no known next reset");
        Check(QuotaRpc.Parse(new string('x',QuotaRpc.MaxReplyBytes+1),now) is null,"reply cap");
        var live=new QuotaSnapshot(now,Q(now,2,5),true);
        Check(!new QuotaSnapshot(now.AddSeconds(1),Q(now,10,20)).MayReplace(live),"local history cannot replace live");
        Check(new QuotaSnapshot(now.AddSeconds(1),Q(now,10,null),true).MayReplace(live),"new live partial record independent");
        Check(live.MayReplace(new(now.AddSeconds(4),Q(now,10,20))),"authenticated result overrides clock-skewed local cache");
        Check(!live.MayReplace(new(now.AddSeconds(1),Q(now,10,20),true)),"out-of-order response cannot replace");
        Check(live.SourceLabel.Contains("联网")&&new QuotaSnapshot(now,q).SourceLabel.Contains("未确认"),"source labels");
        var schedule=new QuotaScheduler();
        var snapshot=new QuotaSnapshot(now,Q(now,3,5),true);
        Check(schedule.Decide(snapshot,now)==new QuotaDecision(QuotaAction.Wake,now.AddSeconds(3)),"earliest reset alarm");
        Check(schedule.Decide(snapshot,now.AddSeconds(3)).Action==QuotaAction.Query,"boundary query");
        Check(schedule.Decide(snapshot,now.AddSeconds(3)).Action==QuotaAction.Idle,"no concurrent fetch");
        schedule.Finish(false,now.AddSeconds(3));
        Check(schedule.Decide(snapshot,now.AddSeconds(3))==new QuotaDecision(QuotaAction.Wake,now.AddSeconds(5)),"second reset can pre-empt retry");
        Check(schedule.Decide(snapshot,now.AddSeconds(5)).Action==QuotaAction.Query,"second boundary query");
        schedule.Finish(false,now.AddSeconds(5));
        Check(schedule.Decide(snapshot,now.AddSeconds(5))==new QuotaDecision(QuotaAction.Wake,now.AddSeconds(20)),"retry delay");
        Check(schedule.Decide(snapshot,now.AddSeconds(20)).Action==QuotaAction.Query,"retry due");
        schedule.Finish(true,now.AddSeconds(20));
        Check(schedule.Decide(new(now.AddSeconds(20),Q(now,30,60),true),now.AddSeconds(20))==new QuotaDecision(QuotaAction.Wake,now.AddSeconds(30)),"success resets backoff");
        schedule.Reset();
        Check(schedule.Decide(new(now,Q(now,30,60)),now).Action==QuotaAction.Query,"local cache isn't a live reply");
        schedule.Reset();Check(!schedule.Busy&&schedule.Failures==0,"reset after revoke");
        Console.WriteLine("PASS quota windows / RPC bounds / source authority / independent reset and backoff");
    }

    private static void CardTriggers()
    {
        var defaults = new CardTriggerSettings();
        Check(defaults.Completion && defaults.PetClick && !defaults.Timed && defaults.IntervalMinutes == 15, "card trigger defaults");
        Check(JsonSerializer.Deserialize<CardTriggerSettings>("{}") == defaults, "missing settings migrate to defaults");
        var noConsent = new PrivacyOptions();
        var mouseConsent = noConsent with { Mouse=true };
        Check(PetClickAccess.IsEnabled(defaults,noConsent,native:false), "floating click needs no global consent");
        Check(!PetClickAccess.IsEnabled(defaults,noConsent,native:true), "native click requires explicit consent");
        Check(!PetClickAccess.MonitorNative(defaults,noConsent,native:true), "unconsented native hook blocked");
        Check(PetClickAccess.MonitorNative(defaults,mouseConsent,native:true), "explicit native click consent");
        Check(!PetClickAccess.MonitorNative(defaults,mouseConsent,native:false), "never monitor floating clicks globally");
        Check(!PetClickAccess.MonitorNative(defaults with { PetClick=false },mouseConsent,native:true), "legacy mouse grant alone cannot start hook");
        Check(!PetClickAccess.IsEnabled(defaults with { PetClick=false },noConsent,native:false), "disabled floating click respected");
        Check(PetClickAccess.Revoke(mouseConsent with { Sessions=true, Online=true, Screen=true }) ==
            new PrivacyOptions(Sessions:true,Online:true,Screen:true), "disable click revokes only mouse consent");
        var disabled = new CardTriggerSettings(false,false,false,15);
        Check(JsonSerializer.Deserialize<CardTriggerSettings>(JsonSerializer.Serialize(disabled)) == disabled, "settings persist independently");
        Check((defaults with { IntervalMinutes = 0 }).Normalize().IntervalMinutes == 15 &&
              (defaults with { IntervalMinutes = 1441 }).Normalize().IntervalMinutes == 15, "invalid interval defaults");
        Check((defaults with { IntervalMinutes = 1 }).Normalize().IntervalMinutes == 1 &&
              (defaults with { IntervalMinutes = 1440 }).Normalize().IntervalMinutes == 1440, "custom interval bounds");
        var p = new CardTriggerPolicy(disabled, TimeSpan.Zero);
        Check(p.Handle(CardTrigger.Completion, TimeSpan.FromSeconds(1), false) == new CardDecision(false,true), "completion refresh independent of display");
        Check(p.Handle(CardTrigger.PetClick, TimeSpan.FromSeconds(2), false) == default, "pet click disabled");
        Check(p.Handle(CardTrigger.Explicit, TimeSpan.FromSeconds(3), true) == new CardDecision(true,true), "explicit menu always works");
        Check(p.Handle(CardTrigger.Timer, TimeSpan.FromHours(1), false) == default, "timer disabled");
        var both = defaults with { Timed = true, IntervalMinutes = 5 };
        p = new CardTriggerPolicy(both, TimeSpan.Zero);
        Check(p.Handle(CardTrigger.Timer, TimeSpan.FromMinutes(4), false) == default, "timer never early");
        Check(p.Handle(CardTrigger.Completion, TimeSpan.FromMinutes(5), false) == new CardDecision(true,true), "completion enabled");
        Check(p.Handle(CardTrigger.Timer, TimeSpan.FromMinutes(5), false) == new CardDecision(false,true), "simultaneous triggers merge display");
        Check(p.Handle(CardTrigger.Completion, TimeSpan.FromMinutes(5).Add(TimeSpan.FromSeconds(5)), false) == new CardDecision(false,true), "completion burst suppressed");
        Check(p.Handle(CardTrigger.PetClick, TimeSpan.FromMinutes(5).Add(TimeSpan.FromSeconds(6)), false) == new CardDecision(true,true), "pet click independent of automatic display cooldown");
        Check(p.Handle(CardTrigger.Completion, TimeSpan.FromMinutes(5).Add(TimeSpan.FromSeconds(16)), false) == new CardDecision(true,true), "automatic cooldown exactly ten seconds");
        Check(p.Handle(CardTrigger.Timer, TimeSpan.FromMinutes(10), true) == new CardDecision(false,true), "open context menu blocks timed display");
        Check(p.Handle(CardTrigger.Completion, TimeSpan.FromMinutes(10), true) == new CardDecision(false,true), "open menu blocks completion display");
        Check(p.Handle(CardTrigger.Timer, TimeSpan.FromHours(4), false) == new CardDecision(false,true), "sleep recovery refreshes but does not replay missed displays");
        Check(p.Handle(CardTrigger.Timer, TimeSpan.FromHours(4), false) == default, "no timer catchup storm");
        p.Configure(both with { IntervalMinutes=10 }, TimeSpan.FromHours(4));
        Check(p.Handle(CardTrigger.Timer, TimeSpan.FromHours(4).Add(TimeSpan.FromMinutes(5)), false) == default, "interval change restarts timer");
        p.Configure(both with { IntervalMinutes=10, PetClick=false }, TimeSpan.FromHours(4).Add(TimeSpan.FromMinutes(9)));
        Check(p.Handle(CardTrigger.Timer, TimeSpan.FromHours(4).Add(TimeSpan.FromMinutes(10)), false) == new CardDecision(true,true), "unrelated toggle preserves timer");
        var now=Time(2_000_000_000);
        var q=new QuotaScheduler();
        var snap=new QuotaSnapshot(now,Q(now,600,1200),true);
        Check(q.Decide(snap,now.AddSeconds(1),automatic:true).Action==QuotaAction.Query,"automatic refresh independent of snapshot age");
        Check(q.Decide(snap,now.AddSeconds(2),automatic:true).Action==QuotaAction.Idle,"concurrent refresh merged");
        q.Finish(true,now.AddSeconds(3));
        Check(q.Decide(snap,now.AddSeconds(4)).Action!=QuotaAction.Query,"automatic refresh throttled");
        Check(q.Decide(snap,now.AddSeconds(60)).Action!=QuotaAction.Query,"no pre-throttle background refresh");
        Check(q.Decide(snap,now.AddSeconds(61)).Action==QuotaAction.Query,"completion during query leaves one pending refresh after throttle");
        q.Finish(false,now.AddSeconds(62));
        Check(q.Decide(snap,now.AddSeconds(63),automatic:true).Action!=QuotaAction.Query,"event respects failure backoff");
        Check(q.Decide(snap,now.AddSeconds(66)).Action!=QuotaAction.Query,"event retry also throttled");
        Check(q.Decide(snap,now.AddSeconds(121)).Action==QuotaAction.Query,"event retry eventually due despite valid old snapshot");
        q.Finish(true,now.AddSeconds(122));
        q.Reset();
        Check(!q.Busy && q.Failures==0,"revocation clears pending refresh");
        Console.WriteLine("PASS independent persisted card triggers / cooldown / timer / menu / refresh coalescing and retry");
    }

    private static void Privacy()
    {
        var options=new PrivacyOptions();
        Check(!options.Sessions&&!options.Online&&!options.Mouse&&!options.Screen,"all defaults off");
        using var gate=new PrivacyGate();
        foreach(var feature in Enum.GetValues<PrivacyFeature>())
        {
            Check(!gate.IsAllowed(feature)&&gate.Token(feature).IsCancellationRequested,"initial lease blocked");
            gate.Set(feature,true);
            var old=gate.Token(feature);
            Check(gate.IsAllowed(feature)&&!old.IsCancellationRequested,"explicit grant");
            gate.Set(feature,false);
            Check(old.IsCancellationRequested&&!gate.IsAllowed(feature),"old lease cancelled immediately");
            gate.Set(feature,true);Check(!gate.Token(feature).IsCancellationRequested&&old.IsCancellationRequested,"old lease stays cancelled");
            gate.Set(feature,false);
        }
        gate.Dispose();Check(gate.Token(PrivacyFeature.Online).IsCancellationRequested,"disposed blocked");
        Console.WriteLine("PASS independent privacy grants and revocation tokens");
    }

    private static void Parser()
    {
        var now=Now;
        var p=new SessionParser();
        SessionUpdate Input(string body,string type="event_msg")=>Line(p,body,type,now);
        NoSignal(Line(p,"""{"type":"task_started","turn_id":"old"}""","event_msg",now.AddMinutes(-2),now.AddSeconds(-1)));
        NoSignal(Input("""{"type":"task_started","turn_id":"child","root_turn_id":"root"}"""));
        Signal(Input("""{"type":"task_started","turn_id":"root","root_turn_id":"root"}"""),MotionSignalKind.Start,"root");
        Signal(Input("""{"type":"function_call","name":"request_user_input_async","call_id":"question"}""","response_item"),MotionSignalKind.Wait,"root");
        NoSignal(Input("""{"type":"function_call_output","output":"accepted","call_id":"question"}""","response_item"));
        NoSignal(Input("""{"type":"exec_approval_request","call_id":"permission"}"""));
        NoSignal(Input("""{"type":"approval_response","call_id":"permission"}"""));
        Signal(Input("""{"type":"message","role":"user","content":[{"text":"<send_user_message_question_reply>"}]}""","response_item"),MotionSignalKind.Resume,"root");
        NoSignal(Input("""{"type":"item_completed","item":{"status":"failed"}}"""));
        var failed=Input("""{"type":"task_complete","turn_id":"root","error":{"message":"synthetic"}}""");
        Signal(failed,MotionSignalKind.Fail,"root");Check(failed.Completed,"completion recognized");
        NoSignal(Input("""{"type":"task_complete","turn_id":"sub","root_turn_id":"root"}"""));
        Signal(Input("""{"type":"task_complete","turn_id":"ok","error":null}"""),MotionSignalKind.Complete,"ok");
        Signal(Input("""{"type":"turn_aborted","turn_id":"cancel"}"""),MotionSignalKind.Cancel,"cancel");
        var quota=Input("""{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":92,"window_minutes":300,"resets_at":9999999999}}}""");
        Check(quota.Quota?.Limits.Primary?.Remaining(now)==8&&quota.Quota.Live==false,"local quota source");
        Check(Input("""{"type":"token_count","rate_limits":{"limit_id":"review","primary":{"used_percent":5}}}""").Quota is null,"wrong local bucket");
        NoSignal(p.ParseLine(Bytes("{not JSON}"),now.AddSeconds(-1),now));
        NoSignal(p.ParseLine(new byte[SessionParser.MaxLineBytes],now.AddSeconds(-1),now));
        NoSignal(p.ParseLine(Bytes(Row("event_msg","""{"type":"task_started","turn_id":"future"}""",now.AddMinutes(1))),now,now));
        var start=Row("event_msg","""{"type":"task_started","turn_id":"batch"}""",now);
        var end=Row("event_msg","""{"type":"task_complete","turn_id":"batch"}""",now);
        p.Reset();var batch=p.ParseCompleteLines(Bytes(start+"\n"+end),now.AddSeconds(-1),now);
        Signal(batch,MotionSignalKind.Start,"batch");Check(!batch.Completed,"partial trailing record ignored");
        Signal(p.ParseCompleteLines(Bytes(end+"\n"),now.AddSeconds(-1),now),MotionSignalKind.Complete,"batch");
        Check(p.ParseCompleteLines(new byte[SessionParser.MaxReadBytes+1],now,now)==SessionUpdate.Empty,"batch cap");
        Console.WriteLine("PASS root-only session events / async approval semantics / bounded records / local quota");
    }

    private static AtlasTiming FixtureTiming(string directory,int frameMs=100)
    {
        string[] names=["idle","running-right","running-left","waving","jumping","failed","waiting","working","review","look"];
        var states=names.Select((code,index)=>new{code,delay=Enumerable.Repeat(frameMs,index==9?16:8).ToArray()});
        var path=Path.Combine(directory,$"timing-{frameMs}.json");
        File.WriteAllText(path,JsonSerializer.Serialize(new{states}));
        return AtlasTiming.Load(path);
    }
    private static void Motion(string directory,string[] timingFiles)
    {
        var timing=FixtureTiming(directory);
        Check(timing.Frame(MotionKind.Working,TimeSpan.FromMilliseconds(799))==new MotionPose(7,7),"eighth frame");
        Check(timing.Frame(MotionKind.Look,TimeSpan.FromMilliseconds(800))==new MotionPose(10,0),"look second atlas row");
        Check(timing.Frame(MotionKind.Look,TimeSpan.FromMilliseconds(1600))==new MotionPose(9,0),"look loop");
        foreach(var file in timingFiles)
        {
            var actual=AtlasTiming.Load(file);
            Check(actual.Duration(MotionKind.Working).TotalMilliseconds>0&&actual.Frame(MotionKind.Look,actual.Duration(MotionKind.Look))==new MotionPose(9,0),"approved role timing");
        }
        var clock=new MotionStateMachine(timing,true);
        Check(clock.Current(Time(0),false).Row==0&&clock.Current(Time(10)).Row==0&&clock.Current(Time(11)).Row==3,"greeting counts only visible time");
        clock.Reset();
        void Send(MotionSignalKind kind,string id,double seconds)=>clock.Receive(new(kind,id),Time(seconds));
        int At(double seconds)=>clock.Current(Time(seconds)).Row;
        Check(At(0)==0,"idle");
        Send(MotionSignalKind.Start,"one",1);Check(At(1)==7,"working");
        Send(MotionSignalKind.Start,"two",2);
        Send(MotionSignalKind.Wait,"one",3);Check(At(3)==6,"waiting overrides working");
        clock.SetTiming(FixtureTiming(directory,200));
        Check(clock.Current(Time(3.15))==new MotionPose(6,0),"role timing swap preserves pending approval");
        clock.SetTiming(timing);
        Send(MotionSignalKind.Complete,"two",4);Check(At(4)==6,"other completion doesn't imply all done");
        Send(MotionSignalKind.Resume,"one",5);Check(At(5)==7,"resume");
        Send(MotionSignalKind.Complete,"one",6);Check(At(6)==4,"complete");
        Check(At(10)==0,"result expires");
        Send(MotionSignalKind.Complete,"one",11);Check(At(11)==0,"duplicate isn't replayed");
        Send(MotionSignalKind.Start,"fail",12);Send(MotionSignalKind.Fail,"fail",13);Check(At(13)==5,"failure");
        Send(MotionSignalKind.Start,"cancel",14);Send(MotionSignalKind.Cancel,"cancel",15);Check(At(15)==0,"cancel");
        Send(MotionSignalKind.Start,"stale",16);Check(At(3700)==0,"stale task expiry");
        clock.Reset();Send(MotionSignalKind.Start,"reset",1);clock.Reset();Check(At(2)==0,"revocation clears all motion");
        Console.WriteLine("PASS atlas row/frame validation and concurrent task priority / expiry / revocation");
    }

    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true,ExactSpelling=true)]
    [return:MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateHardLinkW(string newName,string existing,IntPtr reserved);

    private static void Files(string directory)
    {
        string sessions=Path.Combine(directory,"sessions");Directory.CreateDirectory(sessions);
        string valid=Path.Combine(sessions,"rollout-safe.jsonl"),outside=Path.Combine(directory,"rollout-outside.jsonl");
        var now=Now;
        string start=Row("event_msg","""{"type":"task_started","turn_id":"fixture"}""",now)+"\n";
        string end=Row("event_msg","""{"type":"task_complete","turn_id":"fixture"}""",now)+"\n";
        string quota=Row("event_msg","""{"type":"token_count","rate_limits":{"plan_type":"plus","primary":{"used_percent":4,"window_minutes":300,"resets_at":9999999999}}}""",now)+"\n";
        File.WriteAllText(valid,start);
        File.WriteAllText(outside,start);
        using var reader=new SessionReader(sessions);
        Check(!reader.IsEnabled&&reader.ReadChanged(valid,now.AddSeconds(-1))==SessionUpdate.Empty&&reader.RecentQuota(now) is null,"local reading disabled");
        reader.SetEnabled(true);
        reader.Revoke();
        Check(!reader.IsEnabled&&reader.ReadChanged(valid,now.AddSeconds(-1))==SessionUpdate.Empty,"nonblocking revoke invalidates access");
        reader.SetEnabled(true);
        Check(reader.ReadChanged(outside,now.AddSeconds(-1))==SessionUpdate.Empty,"reject path outside root");
        if(!OperatingSystem.IsWindows())
        {
            Check(reader.ReadChanged(valid,now.AddSeconds(-1))==SessionUpdate.Empty,"non-Windows real file access fails closed");
            Console.WriteLine("SKIP Windows handle tests on non-Windows; core parsers exercised separately.");
            return;
        }
        Signal(reader.ReadChanged(valid,now.AddSeconds(-1)),MotionSignalKind.Start,"fixture");
        Check(reader.ReadChanged(valid,now.AddSeconds(-1))==new SessionUpdate(Array.Empty<MotionSignal>(),null,false)||reader.ReadChanged(valid,now.AddSeconds(-1)).Signals.Count==0,"no duplicate line");
        File.AppendAllText(valid,quota+end[..^1]);
        var pending=reader.ReadChanged(valid,now.AddSeconds(-1));
        Check(!pending.Completed&&pending.Quota?.Limits.Primary?.Remaining(now)==96,"quota and partial completion");
        File.AppendAllText(valid,"\n");
        Signal(reader.ReadChanged(valid,now.AddSeconds(-1)),MotionSignalKind.Complete,"fixture");
        Check(reader.RecentQuota(now.AddSeconds(1))?.Limits.Primary?.Remaining(now)==96,"history quota");
        File.WriteAllText(valid,start);
        Signal(reader.ReadChanged(valid,now.AddSeconds(-1)),MotionSignalKind.Start,"fixture");
        // Hardlinks and both direct and ancestor reparse points are rejected.
        var hard=Path.Combine(sessions,"rollout-hardlink.jsonl");
        Check(CreateHardLinkW(hard,outside,IntPtr.Zero),"create test hardlink");
        Check(reader.ReadChanged(hard,now.AddSeconds(-1))==SessionUpdate.Empty,"reject hardlink");
        var link=Path.Combine(sessions,"rollout-symlink.jsonl");
        var alias=Path.Combine(sessions,"alias");
        try
        {
            File.CreateSymbolicLink(link,outside);
            Directory.CreateSymbolicLink(alias,directory);
            Check(reader.ReadChanged(link,now.AddSeconds(-1))==SessionUpdate.Empty,"reject direct reparse");
            Check(reader.ReadChanged(Path.Combine(alias,Path.GetFileName(outside)),now.AddSeconds(-1))==SessionUpdate.Empty,"reject ancestor reparse");
            #pragma warning disable CA1416
            Directory.Delete(alias);File.Delete(link);
            #pragma warning restore CA1416
        }
        catch(UnauthorizedAccessException){Console.WriteLine("SKIP symlink fixture: Windows symlink creation not authorized.");}
        catch(IOException ex) when ((ex.HResult&0xffff)==1314){Console.WriteLine("SKIP symlink fixture: Windows privilege not enabled.");}
        reader.Revoke();
        Check(reader.ReadChanged(valid,now.AddSeconds(-1))==SessionUpdate.Empty&&reader.RecentQuota(now) is null,"revoke stops reads");
        reader.SetEnabled(true);Signal(reader.ReadChanged(valid,now.AddSeconds(-1)),MotionSignalKind.Start,"fixture");
        Console.WriteLine("PASS Windows handle traversal/hardlink / bounded incremental reading / revoke clears cursors");
    }

    public static int Main(string[] args)
    {
        string directory=Path.Combine(Path.GetTempPath(),"gptassistant-core-fixture-"+Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try{Quota();CardTriggers();Privacy();Parser();Motion(directory,args);Files(directory);Console.WriteLine($"PASS {assertions} assertions");return 0;}
        finally{Directory.Delete(directory,recursive:true);}
    }
}
