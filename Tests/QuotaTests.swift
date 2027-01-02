import Foundation
@main struct QuotaTests {
 static func main(){
    let now=Date().timeIntervalSince1970
    func quota(_ p:Double?,_ s:Double?)->Limits {
        Limits(limit_id:"codex",plan_type:"plus",
          primary:p.map{WindowQuota(used_percent:92,window_minutes:300,resets_at:now+$0)},
          secondary:s.map{WindowQuota(used_percent:47,window_minutes:10080,resets_at:now+$0)})
    }
    for (a,b) in [(-1.0,480.0),(480,-1),(0,0)] {
        let q=quota(a,b)
        precondition(q.needsUpdate(at:now))
        precondition(q.primary!.remaining(at:now)==(a<=0 ? 100:8))
        precondition(q.secondary!.remaining(at:now)==(b<=0 ? 100:53))
        precondition(q.primary!.estimated(at:now)==(a<=0))
        precondition(q.secondary!.estimated(at:now)==(b<=0))
    }
    precondition(quota(10,20).nextBoundary(after:now)==now+10)
    precondition(quota(-1,20).nextBoundary(after:now)==now+20)
    precondition(!quota(1,2).needsUpdate(at:now))
    let reply=#"{"id":2,"result":{"rateLimits":{"limitId":"other"},"rateLimitsByLimitId":{"codex":{"planType":"plus","primary":{"usedPercent":2,"windowDurationMins":300,"resetsAt":9999999999},"secondary":{"usedPercent":47,"windowDurationMins":10080,"resetsAt":9999999999}}}}}"#
    let parsed=CodexQuota.parse(Data(reply.utf8),now:now)!
    precondition(parsed.primary?.remaining(at:now)==98 && parsed.secondary?.remaining(at:now)==53)
    precondition(parsed.primary?.label=="5 小时" && parsed.secondary?.label=="7 天")
    precondition(CodexQuota.parse(Data(#"{"id":2,"result":{"rateLimits":{"limitId":"review","primary":{"usedPercent":5}}}}"#.utf8),now:now)==nil)
    let partial=quota(10,nil).preservingValid(from:quota(-1,75),at:now)
    precondition(partial.secondary?.remaining(at:now)==53 && partial.primary?.remaining(at:now)==8)
    let stale=quota(-1,600).preservingValid(from:parsed,at:now)
    precondition(stale.primary?.remaining(at:now)==98)
    let zero=CodexQuota.parse(Data(#"{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":0,"windowDurationMins":300,"resetsAt":1}}}}"#.utf8),now:now)!
    precondition(zero.primary!.valid(at:now) && zero.primary!.resets_at==nil)
    print("PASS independent 5h and weekly rollover, simultaneous reset, partial/expired replies, idle 100%, codex bucket")
    func credits(_ value:Any?=nil,account:String?="fixture-account",plan:String="plus",details:Any?=nil)->CodexQuota.LiveReading? {
        var result:[String:Any]=["rateLimits":["limitId":"codex","planType":plan,"primary":["usedPercent":99.5,"windowDurationMins":300,"resetsAt":now+100]]]
        if let account=account {result["accountId"]=account}
        if let value=value {result["rateLimitResetCredits"]=["availableCount":value,"credits":details ?? NSNull()]}
        return CodexQuota.parseLive(try! JSONSerialization.data(withJSONObject:["id":2,"result":result]),now:now)
    }
    precondition(credits(2)?.resetCredits==2 && credits(2)?.primaryWindowMinutes==300)
    precondition(credits(5,details:[["status":"fixture"]])?.resetCredits==5)
    precondition(credits(0)?.resetCredits==0)
    precondition(credits()?.resetCredits==nil && credits(-1)?.resetCredits==nil && credits(1_000_001)?.resetCredits==nil)
    precondition(credits("2")?.resetCredits==nil && credits(2,account:nil)?.resetCredits==nil && credits(2,plan:"unknown")?.resetCredits==nil)
    let salt=Data(repeating:7,count:32)
    let keyA=PlusAccountIdentity.key(account:"fixture-a",salt:salt)
    precondition(keyA?.utf8.count==64 && keyA != PlusAccountIdentity.key(account:"fixture-b",salt:salt))
    precondition(keyA != PlusAccountIdentity.key(account:"fixture-a",salt:Data(repeating:8,count:32)))
    precondition(PlusAccountIdentity.key(account:nil,salt:salt)==nil && PlusAccountIdentity.key(account:"fixture-a",salt:nil)==nil)
    var creditState=ResetCreditObservation()
    creditState.accept(2,at:now)
    precondition(creditState.current(now:now+30,authorized:true)==2)
    precondition(creditState.current(now:now+61,authorized:true)==nil && creditState.current(now:now+1,authorized:false)==nil)
    precondition(creditState.current(now:now-1,authorized:true)==nil)
    creditState.clear();precondition(creditState.current(now:now,authorized:true)==nil)
    print("PASS reset credits authoritative count, nullable/capped details, zero/unknown/invalid, identity, expiry and revocation")
    var policy=QuotaSchedule()
    func decision(_ a:Double,_ b:Double,_ s:Double)->QuotaSchedule.Action {
        policy.decide(Sample(stamp:now,quota:quota(a,b),id:"",finished:0),at:now+s)
    }
    precondition(decision(3,5,0) == .wake(now+3))
    precondition(decision(3,5,3) == .query)
    precondition(decision(3,5,3) == .idle)
    policy.finish(success:false,at:now+3)
    precondition(decision(3,5,3) == .wake(now+5))
    precondition(decision(3,5,5) == .query)
    policy.finish(success:false,at:now+5)
    precondition(decision(3,5,5) == .wake(now+20))
    precondition(decision(3,5,20) == .query)
    policy.finish(success:true,at:now+20)
    precondition(decision(30,60,20) == .wake(now+30))
    print("PASS exact timer, no concurrent reads, retry backoff, second reset during retry, next cycle")
    // Completion and periodic triggers force a fresh authorized request even
    // if both existing buckets remain valid. In-flight events enqueue at most
    // one follow-up because the running query may have sampled before the event.
    var events=QuotaSchedule()
    func fresh(_ t:Double)->Sample {Sample(stamp:now+t,quota:quota(3600,7200),id:"",finished:0,live:true)}
    events.requestRefresh()
    precondition(events.decide(fresh(0),at:now) == .query)
    events.requestRefresh();events.requestRefresh()
    precondition(events.decide(fresh(0),at:now+1) == .idle)
    events.finish(success:true,at:now+2)
    precondition(events.decide(fresh(2),at:now+2) == .wake(now+60))
    events.requestRefresh();events.requestRefresh()
    precondition(events.decide(fresh(2),at:now+3) == .wake(now+60))
    precondition(events.decide(fresh(2),at:now+59) == .wake(now+60))
    precondition(events.decide(fresh(2),at:now+60) == .query)
    precondition(events.decide(fresh(2),at:now+60) == .idle)
    events.finish(success:false,at:now+61)
    // A forced failed query backs off even while previous live windows are valid.
    precondition(events.decide(fresh(2),at:now+61) == .wake(now+120))
    precondition(events.decide(fresh(2),at:now+120) == .query)
    events.finish(success:true,at:now+121)
    precondition(events.decide(fresh(121),at:now+121) == .wake(now+3600))
    var duringOrdinary=QuotaSchedule()
    precondition(duringOrdinary.decide(nil,at:now) == .query)
    duringOrdinary.requestRefresh();duringOrdinary.requestRefresh()
    precondition(duringOrdinary.decide(nil,at:now+1) == .idle)
    duringOrdinary.finish(success:true,at:now+2)
    precondition(duringOrdinary.decide(fresh(2),at:now+2) == .wake(now+60))
    precondition(duringOrdinary.decide(fresh(2),at:now+60) == .query)
    duringOrdinary.finish(success:true,at:now+61)
    precondition(duringOrdinary.decide(fresh(61),at:now+61) == .wake(now+3600))
    print("PASS forced authorized refresh, one follow-up for in-flight bursts, throttling and failure retry")
    let revoked=QuotaCancellation();revoked.cancel()
    precondition(revoked.cancelled && CodexQuota.read(cancellation:revoked)==nil)
    print("PASS revoked request cannot launch real CLI; tests are offline")

 }
}
