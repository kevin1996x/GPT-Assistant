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
        string Credits(string raw)=>"{\"id\":2,\"result\":{\"accountId\":\"synthetic\",\"rateLimitResetCredits\":"+raw+",\"rateLimits\":{\"limitId\":\"codex\",\"planType\":\"plus\",\"primary\":{\"usedPercent\":90,\"windowDurationMins\":300}}}}";
        var scoped=QuotaRpc.Parse(Credits("{\"availableCount\":1}"),now,true);
        checkScope();
        void checkScope()
        {
            Check(scoped?.AccountFingerprint==PlusObservationAccess.Fingerprint("synthetic")&&
                QuotaRpc.Parse(Credits("{\"availableCount\":1}"),now)?.AccountFingerprint is null,
                "account marker only derived for authorized Plus feature");
        }

        Check(QuotaRpc.Parse(Credits("""{"availableCount":2,"credits":null}"""),now)?.ResetCredits==2,"reset credits total despite missing detail");
        Check(QuotaRpc.Parse(Credits("""{"availableCount":2,"credits":[{}]}"""),now)?.ResetCredits==2,"capped reset credit details");
        Check(QuotaRpc.Parse(Credits("""{"availableCount":0}"""),now)?.ResetCredits==0,"known zero reset credits");
        Check(QuotaRpc.Parse(Credits("""{"credits":[]}"""),now)?.ResetCredits is null,"unknown reset credits");
        Check(QuotaRpc.Parse(Credits("""{"availableCount":-1}"""),now)?.ResetCredits is null,"invalid reset credits");
        Check(QuotaRpc.Parse(Credits("""{"availableCount":3}""").Replace("synthetic",""),now)?.ResetCredits is null,"unknown account hides reset credits");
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

    private static void Updates(string directory)
    {
        ReleaseVersion old=ReleaseVersion.Parse("1.3.0")!.Value, latest=ReleaseVersion.Parse("1.4.0")!.Value;
        Check(old.CompareTo(latest)<0&&ReleaseVersion.Parse("1.10.0")!.Value.CompareTo(latest)>0,"numeric update comparison");
        foreach(string text in new[]{"v1.4.0","1.4","1.4.0-beta","01.4.0","1.4.0.1","-1.4.0","9999999999.1.0"})
            Check(ReleaseVersion.Parse(text) is null,"reject invalid update version");
        byte[] Release(string tag,bool draft=false,bool prerelease=false)=>JsonSerializer.SerializeToUtf8Bytes(new{tag_name=tag,draft,prerelease});
        Check(UpdateRelease.Latest(Release("v1.4.0"),old)==latest,"new stable release");
        foreach(byte[] data in new[]{Release("v1.3.0"),Release("v1.2.9"),Release("v1.4.0",draft:true),Release("v1.4.0",prerelease:true),Release("v1.4.0-beta"),new byte[300000]})
            Check(UpdateRelease.Latest(data,old) is null,"reject malformed or older release");
        var pinned=UpdateManifest.PinnedKey.ToArray();
        Check(pinned.Length==65&&pinned[0]==4,"owner public point is P-256 X9.63");
        using(var productionPublic=System.Security.Cryptography.ECDsa.Create(new System.Security.Cryptography.ECParameters{
            Curve=System.Security.Cryptography.ECCurve.NamedCurves.nistP256,
            Q=new System.Security.Cryptography.ECPoint{X=pinned[1..33],Y=pinned[33..65]}}))
        {
          Check(Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(productionPublic.ExportSubjectPublicKeyInfo())).ToLowerInvariant()=="8788fe98dc4a709c91bc705a6895cd3ffc1aee6f0a266e4fdd46dc40b77dd1c5","owner SPKI fingerprint exact");
          byte[] interoperability=Convert.FromHexString("52656d694d617465207369676e617475726520766572696669636174696f6e2066697874757265206f6e6c793b206e6f7420612072656c65617365206d616e69666573742e0a");
          byte[] interoperabilitySig=Convert.FromHexString("304402201614b89ddb4e7c41200616821f34030f623ff55ec9c2b5bc00caf2c4ae7d9a92022037b06a9deaa5201cc9ea0bf0e3fc79be10074348fb128efb61d5b211f497806c");
          Check(productionPublic.VerifyData(interoperability,interoperabilitySig,System.Security.Cryptography.HashAlgorithmName.SHA256,System.Security.Cryptography.DSASignatureFormat.Rfc3279DerSequence),"owner public key verifies cross-platform synthetic ECDSA fixture");
          Check(UpdateManifest.Verify(interoperability,interoperabilitySig,pinned,latest,old,28,UpdatePlatform.WindowsX64) is null,"signed interoperability text is not a release manifest");
          interoperability[0]^=1;
          Check(!productionPublic.VerifyData(interoperability,interoperabilitySig,System.Security.Cryptography.HashAlgorithmName.SHA256,System.Security.Cryptography.DSASignatureFormat.Rfc3279DerSequence),"tampered signed fixture rejected");
        }
        // All actual signing in tests uses a temporary fixture key only.
        byte[] payload=Bytes("test update package");
        string hash=Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(payload)).ToLowerInvariant();
        byte[] manifest=JsonSerializer.SerializeToUtf8Bytes(new{schema=1,repository="kevin1996x/GPT-Assistant",version="1.4.0",build=29,assets=new[]{new{platform="win-x64",filename="GPT-Assistant-1.4.0-win-x64.zip",bytes=payload.Length,sha256=hash}}});
        using var key=System.Security.Cryptography.ECDsa.Create(System.Security.Cryptography.ECCurve.NamedCurves.nistP256);
        byte[] Sign(byte[] data)=>key.SignData(data,System.Security.Cryptography.HashAlgorithmName.SHA256,System.Security.Cryptography.DSASignatureFormat.Rfc3279DerSequence);
        var point=key.ExportParameters(false).Q;
        byte[] publicKey=[4,..point.X!,..point.Y!];
        byte[] signature=Sign(manifest);
        var asset=UpdateManifest.Verify(manifest,signature,publicKey,latest,old,28,UpdatePlatform.WindowsX64);
        Check(asset is not null,"valid ECDSA signed manifest");
        Check(asset!.Matches(payload)&&!asset.Matches(Bytes("tamper")),"payload SHA256 and length");
        Check(asset.Url.AbsoluteUri=="https://github.com/kevin1996x/GPT-Assistant/releases/download/v1.4.0/GPT-Assistant-1.4.0-win-x64.zip","static official URL");
        var storage=new Uri("https://release-assets.githubusercontent.com/github-production-release-asset/123/file?token=synthetic");
        Check(UpdateAssetUrl.Allowed(asset.Url)&&UpdateAssetUrl.Redirect(asset.Url,storage),"official archive storage redirect");
        foreach(string badUrl in new[]{"http://github.com/kevin1996x/GPT-Assistant/releases/download/v1.4.0/update-manifest.json","https://github.com/another/repo/releases/download/v1.4.0/update-manifest.json","https://github.com/kevin1996x/GPT-Assistant/releases/download/v1.4.0/evil.exe","https://release-assets.githubusercontent.com.evil.test/github-production-release-asset/123/file","https://user@example.com/path"})
        {
            Uri badAsset=new(badUrl);Check(!UpdateAssetUrl.Allowed(badAsset)&&!UpdateAssetUrl.Redirect(asset.Url,badAsset),"foreign asset URL/redirect blocked");
        }
        Check(UpdateManifest.Verify(manifest,signature,[],latest,old,28,UpdatePlatform.WindowsX64) is null,"no pinned key fails closed");
        Check(UpdateManifest.Verify([..manifest,32],signature,publicKey,latest,old,28,UpdatePlatform.WindowsX64) is null,"signed bytes changed");
        Check(UpdateManifest.Verify(manifest,signature,publicKey,latest,latest,28,UpdatePlatform.WindowsX64) is null,"cannot reinstall equal release");
        Check(UpdateManifest.Verify(manifest,signature,publicKey,latest,old,28,UpdatePlatform.WindowsArm64) is null,"wrong architecture");
        byte[] bad=Bytes(Encoding.UTF8.GetString(manifest).Replace("GPT-Assistant-1.4.0-win-x64.zip","../evil.zip"));
        Check(UpdateManifest.Verify(bad,Sign(bad),publicKey,latest,old,28,UpdatePlatform.WindowsX64) is null,"signed arbitrary path rejected");
        // macOS fixture temp paths under /var use an OS-managed symlink.
        // Canonicalize only the fixture; the update stage must reject reparse points.
        if(OperatingSystem.IsMacOS()&&directory.StartsWith("/var/",StringComparison.Ordinal))directory="/private"+directory;
        string input=Path.Combine(directory,"update-input.zip"),stage=Path.Combine(directory,"staging");
        File.WriteAllBytes(input,payload);Directory.CreateDirectory(stage);
        string verified=asset.VerifiedCopy(input,stage);
        Check(File.ReadAllBytes(verified).SequenceEqual(payload),"verified staged content");
        File.Delete(verified);File.WriteAllBytes(input,payload.Select(b=>(byte)(b^1)).ToArray());
        try{asset.VerifiedCopy(input,stage);Check(false,"tampered stage must fail");}catch(InvalidDataException){}
        Check(!Directory.EnumerateFileSystemEntries(stage).Any(),"invalid staging is cleaned");
        Check(!UpdateCheckPolicy.ShouldCheck(false,0,100000)&&!UpdateCheckPolicy.ShouldCheck(true,90000,100000)&&UpdateCheckPolicy.ShouldCheck(true,0,100000),"opt-in daily cadence");
        string pipeline=Path.Combine(directory,"pipeline");Directory.CreateDirectory(pipeline);
        var requests=new List<string>();
        Task<byte[]> Fetch(Uri url,int cap,CancellationToken token)
        {
            requests.Add(url.Segments.Last());
            return Task.FromResult(url.Segments.Last()=="update-manifest.json"?manifest:signature);
        }
        Task<string> Download(Uri url,int size,string incoming,CancellationToken token)
        {
            requests.Add(url.Segments.Last());Check(size==payload.Length,"signed download bound");
            string path=Path.Combine(incoming,"payload.tmp");File.WriteAllBytes(path,payload);return Task.FromResult(path);
        }
        try{UpdatePreparation.PrepareAsync(latest,old,28,UpdatePlatform.WindowsX64,[],pipeline,Fetch,Download,CancellationToken.None).GetAwaiter().GetResult();Check(false,"no key allowed");}
        catch(InvalidDataException){}
        Check(requests.Count==0,"no request without pinned key");
        string ready=UpdatePreparation.PrepareAsync(latest,old,28,UpdatePlatform.WindowsX64,publicKey,pipeline,Fetch,Download,CancellationToken.None).GetAwaiter().GetResult();
        Check(requests.SequenceEqual(new[]{"update-manifest.json","update-manifest.sig","GPT-Assistant-1.4.0-win-x64.zip"}),"verify manifest before requesting archive");
        Check(File.ReadAllBytes(ready).SequenceEqual(payload)&&!Directory.Exists(Path.Combine(pipeline,"incoming")),"prepare verified staged archive only");
        UpdatePreparation.Recheck(ready,latest,old,UpdatePlatform.WindowsX64,publicKey,CancellationToken.None);
        File.WriteAllBytes(ready,payload.Select(b=>(byte)(b^1)).ToArray());
        try{UpdatePreparation.Recheck(ready,latest,old,UpdatePlatform.WindowsX64,publicKey,CancellationToken.None);Check(false,"changed staged archive allowed after prompt");}catch(InvalidDataException){}
        File.WriteAllBytes(ready,payload);
        Check(asset.MatchesFile(ready,CancellationToken.None),"post-confirmation recheck validates exact staged hash");
        Console.WriteLine("PASS update metadata, signature, architecture, staging and schedule");
    }

    private static void PortableUpdates(string directory)
    {
        if(OperatingSystem.IsMacOS()&&directory.StartsWith("/var/",StringComparison.Ordinal))directory="/private"+directory;
        string root=Path.Combine(directory,"portable"),app=Path.Combine(root,"Application"),stage=Path.Combine(root,"stage");
        string verified=Path.Combine(stage,"verified");
        Directory.CreateDirectory(app);Directory.CreateDirectory(verified);
        File.WriteAllText(PortableUpdate.Executable(app),"old");File.WriteAllText(Path.Combine(app,"local-extra.txt"),"personal");
        string settings=Path.Combine(root,"settings.json");File.WriteAllText(settings,"preferences");
        string archive=Path.Combine(verified,"GPT-Assistant-1.4.0-win-x64.zip");
        void Zip(string path,params (string Name,int Attributes)[] extra)
        {
            using var zip=System.IO.Compression.ZipFile.Open(path,System.IO.Compression.ZipArchiveMode.Create);
            foreach(var item in new[]{("GptAssistant.Windows.exe",0),("Updater/GptAssistant.UpdateWorker.exe",0)}.Concat(extra))
            {
                var entry=zip.CreateEntry(item.Item1);entry.ExternalAttributes=item.Item2;
                using var stream=entry.Open();stream.Write(Bytes("fixture-new"));
            }
        }
        Zip(archive);
        byte[] payload=File.ReadAllBytes(archive);
        string hash=Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(payload)).ToLowerInvariant();
        byte[] manifest=JsonSerializer.SerializeToUtf8Bytes(new{schema=1,repository=UpdateRelease.Repository,version="1.4.0",build=29,assets=new[]{new{platform="win-x64",filename=Path.GetFileName(archive),bytes=payload.Length,sha256=hash}}});
        using var key=System.Security.Cryptography.ECDsa.Create(System.Security.Cryptography.ECCurve.NamedCurves.nistP256);
        var point=key.ExportParameters(false).Q;byte[] publicKey=[4,..point.X!,..point.Y!];
        byte[] signature=key.SignData(manifest,System.Security.Cryptography.HashAlgorithmName.SHA256,System.Security.Cryptography.DSASignatureFormat.Rfc3279DerSequence);
        File.WriteAllBytes(Path.Combine(verified,"update-manifest.json"),manifest);
        string sigPath=Path.Combine(verified,"update-manifest.sig");File.WriteAllBytes(sigPath,[1,2,3]);
        ReleaseVersion current=new(1,3,0),target=new(1,4,0);
        try{PortableUpdate.Prepare(stage,current,target,publicKey,UpdatePlatform.WindowsX64);Check(false,"invalid worker signature accepted");}catch(InvalidDataException){}
        Check(File.ReadAllText(PortableUpdate.Executable(app))=="old","bad proof preserves old app");
        File.WriteAllBytes(sigPath,signature);
        var broken=payload.ToArray();broken[0]^=1;File.WriteAllBytes(archive,broken);
        try{PortableUpdate.Prepare(stage,current,target,publicKey,UpdatePlatform.WindowsX64);Check(false,"invalid worker hash accepted");}catch(InvalidDataException){}
        File.WriteAllBytes(archive,payload);
        var candidate=PortableUpdate.Prepare(stage,current,target,publicKey,UpdatePlatform.WindowsX64);
        Check(File.ReadAllText(PortableUpdate.Executable(candidate))=="fixture-new","signed candidate extracted");
        string backup=Path.Combine(stage,"backup"),failed=Path.Combine(stage,"failed");
        int restore=0;
        try{PortableUpdate.Swap(app,candidate,backup,failed,_=>false,()=>restore++);Check(false,"startup failure ignored");}catch(IOException){}
        Check(File.ReadAllText(PortableUpdate.Executable(app))=="old"&&File.ReadAllText(Path.Combine(app,"local-extra.txt"))=="personal"&&restore==1,"failed startup restores full old app");
        Check(File.ReadAllText(settings)=="preferences"&&Directory.Exists(failed),"external settings unchanged, failed candidate retained");
        Directory.Move(failed,candidate);
        PortableUpdate.Swap(app,candidate,backup,failed,_=>true,()=>restore++);
        Check(File.ReadAllText(PortableUpdate.Executable(app))=="fixture-new"&&File.ReadAllText(PortableUpdate.Executable(backup))=="old","successful swap retains full old backup");
        Check(File.ReadAllText(Path.Combine(backup,"local-extra.txt"))=="personal"&&File.ReadAllText(settings)=="preferences","portable extra and settings retained");
        foreach(var bad in new[]{("../escape",0),("C:/path",0),("a\\bad",0),("NUL.txt",0),("dir/CON",0),("tail. ",0),("gptassistant.windows.exe",0),("Updater",0),("link",unchecked((int)0xa1ff0000))})
        {
            string malicious=Path.Combine(root,Guid.NewGuid()+".zip"),outDir=Path.Combine(root,Guid.NewGuid().ToString());Directory.CreateDirectory(outDir);
            Zip(malicious,bad);
            try{PortableUpdate.Extract(malicious,outDir);Check(false,"unsafe archive accepted: "+bad.Item1);}catch(InvalidDataException){}
            Check(!Directory.EnumerateFileSystemEntries(outDir).Any(),"unsafe ZIP rejected before extraction");
        }
        Check(!WindowsUpdateTrust.CanInstall(current),"isolated test location cannot auto-install even with pinned release key");
        string manual=Path.Combine(root,"manual.zip");
        void ManualZip(params (string Name, byte[] Payload)[] items)
        {
            if(File.Exists(manual))File.Delete(manual);
            using var zip=System.IO.Compression.ZipFile.Open(manual,System.IO.Compression.ZipArchiveMode.Create);
            foreach(var item in items){var entry=zip.CreateEntry(item.Name);using var stream=entry.Open();stream.Write(item.Payload);}
        }
        ManualZip(("GptAssistant.Windows.exe",Bytes("not PE")));
        Check(PortableUpdate.ManualStructureValid(manual),"normal manual ZIP does not require unused worker");
        try{PortableUpdate.ValidateManualArchive(manual,target,UpdatePlatform.WindowsX64);Check(false,"invalid main PE accepted");}catch(InvalidDataException){}
        ManualZip(("GptAssistant.Windows.exe",Bytes("dummy")),("../escape",Bytes("bad")));
        Check(!PortableUpdate.ManualStructureValid(manual),"manual ZIP still rejects traversal");
        ManualZip(("GptAssistant.Windows.exe",Bytes("dummy")),("gptassistant.windows.exe",Bytes("duplicate")));
        Check(!PortableUpdate.ManualStructureValid(manual),"manual ZIP still rejects case-fold collision");
        ManualZip(("README.txt",Bytes("no executable")));
        Check(!PortableUpdate.ManualStructureValid(manual),"manual ZIP still requires root executable");
        if(!OperatingSystem.IsWindows())
            Check(!WindowsUpdateTrust.TryMarkInternetZone(manual)&&!File.Exists(manual+":Zone.Identifier"),"non-Windows marker fails without creating a sidecar");
        Console.WriteLine("PASS Windows signed worker extraction, dangerous paths, directory swap, backup, failed startup rollback and settings preservation (synthetic)");
    }

    private static void RunModes()
    {
        Check(RunMode.Normalize(null)==RunMode.Independent&&RunMode.Normalize("invalid")==RunMode.Independent,"legacy Windows independent");
        var life=new HostLifecycle();TimeSpan T(int seconds)=>TimeSpan.FromSeconds(seconds);
        Check(!life.ShouldExit(RunMode.FollowCodex,DesktopObservation.Absent,T(0)),"unseen host must not auto terminate");
        Check(!life.ShouldExit(RunMode.FollowCodex,DesktopObservation.Verified,T(1)),"verified host running");
        Check(!life.ShouldExit(RunMode.FollowCodex,DesktopObservation.Verified,T(4)),"hidden/minimized process remains verified");
        Check(!life.ShouldExit(RunMode.FollowCodex,DesktopObservation.Absent,T(5)),"exit grace");
        Check(!life.ShouldExit(RunMode.FollowCodex,DesktopObservation.Verified,T(6)),"reopen cancels exit");
        Check(!life.ShouldExit(RunMode.FollowCodex,DesktopObservation.Absent,T(7)),"new exit candidate");
        Check(!life.ShouldExit(RunMode.FollowCodex,DesktopObservation.Unknown,T(11)),"unknown host never auto terminates");
        Check(!life.ShouldExit(RunMode.FollowCodex,DesktopObservation.Absent,T(12))&&life.ShouldExit(RunMode.FollowCodex,DesktopObservation.Absent,T(14)),"confirmed exit after grace");
        Check(!life.ShouldExit(RunMode.Independent,DesktopObservation.Absent,T(20)),"independent remains running");
        Check(!life.ShouldExit(RunMode.FollowCodex,DesktopObservation.Absent,T(25)),"switch resets observed lifecycle");
        byte[] pe=new byte[256];System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(pe,0x5a4d);
        System.Buffers.Binary.BinaryPrimitives.WriteInt32LittleEndian(pe.AsSpan(60),64);
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32LittleEndian(pe.AsSpan(64),0x4550);
        System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(pe.AsSpan(88),0x20b);
        System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(pe.AsSpan(156),2);
        Check(DesktopImage.IsGui(new MemoryStream(pe))==true,"GUI subsystem allowed");
        System.Buffers.Binary.BinaryPrimitives.WriteUInt16LittleEndian(pe.AsSpan(156),3);
        Check(DesktopImage.IsGui(new MemoryStream(pe))==false,"CLI console subsystem excluded");
        Check(DesktopImage.IsGui(new MemoryStream(new byte[24])) is null,"uninspectable image is unknown, not an exit");
        Console.WriteLine("PASS independent/follow Windows lifecycle, initial absent, hidden, reopen and unknown");
    }

    private static void AtlasGeometryRegression()
    {
        foreach(var pair in new[]{(Width:384,Height:416),(Width:252,Height:273)})
        {
            var g=AtlasGeometry.FromAtlas(pair.Width*8,pair.Height*11)!;
            Check(g.Width==pair.Width&&g.Height==pair.Height,"strict atlas geometry");
            Check(g.MatchesWave(pair.Width*8,pair.Height*3)&&!g.MatchesWave(pair.Width*8,pair.Height*3+1),"strict wave geometry");
            for(int row=0;row<11;row++)
            for(int col=0;col<8;col++)
                Check(g.Crop(row,col)==(col*pair.Width,row*pair.Height,pair.Width,pair.Height),"each atlas cell");
            for(int row=0;row<3;row++)
            for(int col=0;col<8;col++)
                Check(g.Crop(row,col,true)==(col*pair.Width,row*pair.Height,pair.Width,pair.Height),"each smooth wave cell");
            try{g.Crop(11,0);Check(false,"reject row");}catch(ArgumentOutOfRangeException){Check(true,"reject row");}
            try{g.Crop(0,8);Check(false,"reject col");}catch(ArgumentOutOfRangeException){Check(true,"reject col");}
        }
        Check(AtlasGeometry.FromAtlas(2016,3004)==null&&AtlasGeometry.FromAtlas(2015,3003)==null&&
            AtlasGeometry.FromAtlas(3072,3003)==null,"reject near misses and mixed dimensions");
    }

    public static int Main(string[] args)
    {
        string directory=Path.Combine(Path.GetTempPath(),"gptassistant-core-fixture-"+Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(directory);
        try{StoreCliFixtures.Run(Check).GetAwaiter().GetResult();RuntimeEditionFixtures.Run(Check,directory);AtlasGeometryRegression();OptionalFixtures.CheckIP().GetAwaiter().GetResult();OptionalFixtures.Panel();OptionalFixtures.Notices();OfficialStatusFixtures.Run(Check);PlacementRegressionFixtures.Run(Check);PlusExhaustionFixtures.Run(Check);SubscriptionDateFixtures.Run();TokenHistoryFixtures.Run(Check);TokenAccountingFixtures.Run(Check);SessionTitleFixtures.Run(Check);SessionSelectionFixtures.Run(Check);ManualNoticeConsentFixtures.Run(Check);PlusWindowUsageFixtures.Run(Check);TokenMeterTests.Run(Check);Quota();CardTriggers();RunModes();Updates(directory);PortableUpdates(directory);Privacy();Parser();Motion(directory,args);Files(directory);Console.WriteLine($"PASS {assertions} assertions");return 0;}
        finally{Directory.Delete(directory,recursive:true);}
    }
}
