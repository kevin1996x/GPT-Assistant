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
    let revoked=QuotaCancellation();revoked.cancel()
    precondition(revoked.cancelled && CodexQuota.read(cancellation:revoked)==nil)
    print("PASS revoked request cannot launch real CLI; tests are offline")

 }
}
