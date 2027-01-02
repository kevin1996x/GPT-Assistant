import Foundation
@main struct Tests {
 static func main() throws {
  let now = ResetNoticeFeed.date("2027-01-01T01:12:00Z")!
  func data(_ published: String, _ stage: String = "confirmed", _ rev:Int = 1, _ post:String = "https://x.com/thsottiaux/status/2138805081932001443", _ time:String = "2027-01-01T01:12:00Z") -> Data {
    let e:[String:Any] = ["eventId":"reset-2027-01-01-c001443","revision":rev,"resetType":"automatic_global","lifecycle":stage,"verificationStatus":"primary_verified","sourceUrl":post,"confirmedAt":published,"evidence":[["role":stage == "confirmed" ? "confirmation" : "announcement","tier":"primary","verificationStatus":"primary_verified","sourceUrl":post,"publishedAt":published]]]
    return try! JSONSerialization.data(withJSONObject:["schemaVersion":"1.0","dataAsOf":time,"events":[e]])
  }
  let confirm = ResetNoticeFeed.parse(data("2027-01-01T01:10:43Z"),now:now)!
  precondition(confirm.records.count == 1 && confirm.records[0].stage == "confirmed")
  var s = ResetNoticeState()
  precondition(s.evaluate(confirm,now:now,mayNotify:true).isEmpty)
  let before = now.addingTimeInterval(-180)
  var old = ResetNoticeState(baseline:before)
  precondition(old.evaluate(confirm,now:now,mayNotify:false).isEmpty)
  precondition(old.evaluate(confirm,now:now,mayNotify:true).count == 1)
  precondition(old.evaluate(confirm,now:now,mayNotify:true).isEmpty)
  let plan = ResetNoticeFeed.parse(data("2027-01-01T01:10:00Z","announced",1,"https://x.com/thsottiaux/status/2138805081932001442"),now:now)!
  var phases = ResetNoticeState(baseline:before)
  precondition(phases.evaluate(plan,now:now,mayNotify:true).count == 1)
  precondition(phases.evaluate(confirm,now:now,mayNotify:true).count == 1)
  let invalid = ResetNoticeFeed.parse(data("2027-01-01T01:10:43Z","confirmed",1,"https://x.com.evil/thsottiaux/status/1"),now:now)!
  precondition(invalid.records.isEmpty)
  precondition(ResetNoticeFeed.parse(data("2027-01-01T01:10:43Z","confirmed",1,"https://x.com/thsottiaux/status/1","2026-12-31T12:00:00Z"),now:now) == nil)
  precondition(ResetNoticeFeed.parse(data("2027-01-01T01:20:00Z"),now:now)!.records.isEmpty)
  precondition(ResetNoticeFeed.parse(data("2027-01-01T01:10:43Z","possible"),now:now)!.records.isEmpty)
  let newer = ResetNoticeFeed.parse(data("2027-01-01T01:10:43Z","confirmed",3),now:now)!
  let lower = ResetNoticeFeed.parse(data("2027-01-01T01:10:44Z","announced",2,"https://x.com/thsottiaux/status/2138805081932001445"),now:now)!
  var ordered = ResetNoticeState(baseline:before)
  precondition(ordered.evaluate(newer,now:now,mayNotify:true).count == 1)
  precondition(ordered.evaluate(lower,now:now,mayNotify:true).isEmpty)
  var restored = try! JSONDecoder().decode(ResetNoticeState.self,from:JSONEncoder().encode(phases))
  precondition(restored.evaluate(confirm,now:now,mayNotify:true).isEmpty)
  precondition(restored.evaluate(plan,now:now,mayNotify:true).isEmpty)
  precondition(s.latestForDisplay==confirm.records[0] && s.latestSnapshot==confirm.asOf,"first success is visible but not notified")
  let empty = ResetNoticeFeed(asOf:now.addingTimeInterval(300),records:[],revisions:[:])
  precondition(s.evaluate(empty,now:now.addingTimeInterval(300),mayNotify:true).isEmpty)
  precondition(s.lastSuccessfulCheck==now,"empty snapshot must not advance query time")
  var repeated=ResetNoticeState()
  _=repeated.evaluate(confirm,now:now,mayNotify:false)
  _=repeated.evaluate(confirm,now:now.addingTimeInterval(301),mayNotify:false)
  precondition(repeated.lastSuccessfulCheck==now.addingTimeInterval(301),"unchanged valid record uses completion time")
  precondition(s.latestForDisplay==confirm.records[0] && s.latestSnapshot==confirm.asOf,"empty subsequent snapshot preserves visibly historical cached latest")
  var persisted = try! JSONDecoder().decode(ResetNoticeState.self,from:JSONEncoder().encode(s))
  precondition(persisted.latestForDisplay==confirm.records[0],"display cache survives restart")
  let retract = ResetNoticeFeed(asOf:now.addingTimeInterval(600),records:[],revisions:[confirm.records[0].id:2])
  precondition(persisted.evaluate(retract,now:now.addingTimeInterval(600),mayNotify:true).isEmpty && persisted.latestForDisplay==nil,"higher revision without valid evidence clears retracted latest")
  precondition(ResetNoticePollPolicy.delay(now:now,lastAttempt:nil,failures:0,manual:false)==0,"initial auto query starts immediately")
  precondition(ResetNoticePollPolicy.delay(now:now,lastAttempt:now.addingTimeInterval(-300),failures:0,manual:true)==0,"manual min 5 minutes")
  precondition(ResetNoticePollPolicy.delay(now:now,lastAttempt:now,failures:0,manual:true)==300,"manual click cannot bypass minimum")
  precondition(ResetNoticePollPolicy.delay(now:now,lastAttempt:now,failures:0,manual:false)==1200,"automatic minimum 20 minutes")
  precondition(ResetNoticePollPolicy.delay(now:now,lastAttempt:now.addingTimeInterval(15),failures:4,manual:true)==7200,"failed or clock rollback query honors backoff")
  func eventVariant(kind:String="automatic_global",plans:[String]?=nil,duplicate:Bool=false)->ResetNotice?{
      var root=try! JSONSerialization.jsonObject(with:data("2027-01-01T01:10:43Z")) as! [String:Any]
      var events=root["events"] as! [[String:Any]]
      events[0]["resetType"]=kind
      if let plans {events[0]["affectedPlans"]=plans}
      // Revision, snapshot and detection times are explicitly not publication times.
      events[0]["updatedAt"]="2027-01-01T01:11:59Z"
      var evidence=events[0]["evidence"] as! [[String:Any]]
      evidence[0]["detectedAt"]="2027-01-01T01:11:22Z"
      if duplicate {
          var revised=evidence[0];revised["publishedAt"]="2027-01-01T01:10:47Z";evidence.append(revised)
      }
      events[0]["evidence"]=evidence;root["events"]=events
      return ResetNoticeFeed.parse(try! JSONSerialization.data(withJSONObject:root),now:now)?.records.first
  }
  let worldwide=eventVariant(plans:[],duplicate:true)!
  precondition(worldwide.published==ResetNoticeFeed.date("2027-01-01T01:10:43Z"),"use primary original publication, not revision/duplicate/detection time")
  precondition(worldwide.scopeText=="全员重置（未限定范围）")
  precondition(eventVariant(plans:["plus","pro"])?.scopeText=="plus, pro")
  precondition(eventVariant(plans:["unexpected-scope"])?.scopeText=="未明确")
  precondition(eventVariant()?.scopeText=="未明确","missing plan scope is not proof of all accounts")
  precondition(eventVariant(kind:"banked",plans:[])?.scopeText=="未明确","banked scope is not global")
  let beijing=TimeZone(identifier:"Asia/Shanghai")!
  let losAngeles=TimeZone(identifier:"America/Los_Angeles")!
  precondition(ResetNoticePresentation.dateText(worldwide.published,timeZone:beijing).contains("2027-01-01 09:10:43 北京时间 (UTC+8)"))
  precondition(ResetNoticePresentation.localDateText(worldwide.published,timeZone:beijing)=="2027-01-01 09:10:43")
  precondition(ResetNoticePresentation.localDateText(worldwide.published,timeZone:losAngeles)=="2026-12-31 17:10:43")

  precondition(ResetNoticePresentation.dateText(worldwide.published,timeZone:losAngeles).contains("2026-12-31 17:10:43 UTC-08:00"))
  let summer=ResetNoticeFeed.date("2027-07-01T01:10:43Z")!
  precondition(ResetNoticePresentation.dateText(summer,timeZone:losAngeles).contains("UTC-07:00"),"timezone offset tracks DST")
  // Statistics use the same validated public feed, but do not depend on
  // whether an alert was notified, quiet hours, or plan type.
  func event(_ id:String,_ kind:String,_ published:String,_ post:String,_ group:String,
             stage:String="confirmed",revision:Int=1,role:String="confirmation")->[String:Any] {
      ["eventId":id,"revision":revision,"resetType":kind,"lifecycle":stage,"verificationStatus":"primary_verified",
       "sourceUrl":post,"sourceGroupId":group,"confirmedAt":published,
       "evidence":[["role":role,"tier":"primary","verificationStatus":"primary_verified","sourceUrl":post,"publishedAt":published]]]
  }
  func feed(_ rows:[[String:Any]],asOf:String="2027-01-01T01:12:00Z",clock:Date=now)->ResetNoticeFeed? {
      let bytes=try! JSONSerialization.data(withJSONObject:["schemaVersion":"1.0","dataAsOf":asOf,"events":rows])
      return ResetNoticeFeed.parse(bytes,now:clock)
  }
  var local=Calendar(identifier:.gregorian);local.timeZone=beijing
  let a=event("reset-a","automatic_global","2027-01-01T00:00:00Z","https://x.com/thsottiaux/status/11","source-1")
  let b=event("reset-b","banked","2026-12-31T01:00:00Z","https://x.com/thsottiaux/status/12","source-2")
  let c=event("reset-c","automatic_global","2027-01-01T00:15:00Z","https://x.com/thsottiaux/status/13","source-1")
  let alias=event("reset-alias","automatic_global","2027-01-01T00:00:00Z","https://x.com/thsottiaux/status/14","source-1")
  let aliasPost=event("reset-alias-post","automatic_global","2027-01-01T00:00:00Z","https://x.com/thsottiaux/status/11","source-3")
  let oldCard=event("reset-old-card","banked","2026-12-03T16:00:00Z","https://x.com/thsottiaux/status/15","source-4")
  // Dec 3 local time is the 30th day from Jan 1. This one is *outside*.
  let outside=event("reset-outside","banked","2026-12-02T15:59:59Z","https://x.com/thsottiaux/status/16","source-5")
  let planned=event("reset-plan","automatic_global","2027-01-01T00:45:00Z","https://x.com/thsottiaux/status/17","source-6",stage:"announced",role:"announcement")
  let future=event("reset-future","banked","2027-01-01T02:00:00Z","https://x.com/thsottiaux/status/18","source-7")
  let unverified=event("reset-bad","banked","2027-01-01T00:10:00Z","https://nextreset.org/sample","source-8")
  let fakeConfirmation=event("reset-not-confirm","banked","2027-01-01T00:10:00Z","https://x.com/thsottiaux/status/19","source-9",role:"announcement")
  var lowerA=a;lowerA["revision"]=0 // invalid revision fails entire feed
  precondition(feed([lowerA])==nil)
  var revisedA=a;revisedA["revision"]=2
  var counts=ResetNoticeState()
  precondition(counts.statisticsSnapshot==nil,"no successful query means unknown")
  let combined=feed([a,a,revisedA,b,c,alias,aliasPost,oldCard,outside,planned,future,unverified,fakeConfirmation])!
  precondition(counts.evaluate(combined,now:now,mayNotify:false).isEmpty)
  let report=counts.statisticsSnapshot!.report(now:now,calendar:local)!
  precondition(report.year==2027 && report.yearCount.global==2 && report.yearCount.banked==0 && report.yearCount.total==2)
  precondition(report.recentCount.global==2 && report.recentCount.banked==2 && report.recentCount.total==4,"cross-year 30-day local coverage and typed counts")
  precondition(report.contributing.count==4,"same source or same group/same confirmation dedup, distinct same-day confirmations preserved")
  precondition(report.contributing.contains{$0.id=="reset-c"} && report.contributing.contains{$0.id=="reset-b"})
  var conflicting=a;conflicting["sourceUrl"]="https://x.com/thsottiaux/status/999"
  precondition(feed([a,conflicting])==nil,"conflicting same event and revision cannot produce a count")
  let savedSnapshot=counts.statisticsSnapshot
  let stale=feed([a],asOf:"2027-01-01T01:13:00Z",clock:now.addingTimeInterval(60))!
  _=counts.evaluate(stale,now:now.addingTimeInterval(60),mayNotify:false)
  precondition(counts.statisticsSnapshot==savedSnapshot,"older revision never overwrites cached statistics")
  var retracted=revisedA;retracted["revision"]=3;retracted["lifecycle"]="retracted"
  let newerSnapshot=feed([retracted,b,c],asOf:"2027-01-01T01:14:00Z",clock:now.addingTimeInterval(120))!
  _=counts.evaluate(newerSnapshot,now:now.addingTimeInterval(120),mayNotify:false)
  precondition(counts.statisticsSnapshot?.report(now:now,calendar:local)?.recentCount.total==2,"withdrawn confirmation removed")
  let restoredCounts=try JSONDecoder().decode(ResetNoticeState.self,from:JSONEncoder().encode(counts))
  precondition(restoredCounts.statisticsSnapshot==counts.statisticsSnapshot,"last successful snapshot survives restart/query failure")
  let validEmpty=feed([],asOf:"2027-01-01T01:15:00Z",clock:now.addingTimeInterval(180))!
  _=counts.evaluate(validEmpty,now:now.addingTimeInterval(180),mayNotify:false)
  precondition(counts.statisticsSnapshot?.report(now:now,calendar:local)?.recentCount.total==0,"valid empty snapshot is zero observed public records")
  local.timeZone=losAngeles
  precondition(savedSnapshot?.report(now:now,calendar:local)?.year==2026,"same absolute confirmation falls in prior local year")
  let dstNow=ResetNoticeFeed.date("2027-03-15T07:00:00Z")!
  let dstStart=event("reset-dst-in","automatic_global","2027-02-14T08:00:00Z","https://x.com/thsottiaux/status/21","source-21")
  let dstOutside=event("reset-dst-out","automatic_global","2027-02-14T07:59:59Z","https://x.com/thsottiaux/status/22","source-22")
  let dstFeed=feed([dstStart,dstOutside],asOf:"2027-03-15T07:00:00Z",clock:dstNow)!
  let dstStats=ResetNoticeStatisticsSnapshot(asOf:dstFeed.asOf,records:dstFeed.records)
  precondition(dstStats.report(now:dstNow,calendar:local)?.recentCount.total==1,"calendar-day window across DST, not 30×86400 seconds")
  func pending(_ stage:String,_ offset:Double?)->ResetNotice {
      ResetNotice(id:"reset-countdown",revision:1,kind:"automatic_global",stage:stage,post:"https://x.com/thsottiaux/status/20",published:now,expected:offset.map{now.addingTimeInterval($0)},plans:[])
  }
  precondition(ResetNoticePresentation.expectedCountdown(pending("announced",8100),now:now)=="还有 2 小时 15 分")
  precondition(ResetNoticePresentation.expectedCountdown(pending("scheduled",20),now:now)=="还有 20 秒")
  precondition(ResetNoticePresentation.expectedCountdown(pending("rolling_out",0.2),now:now)=="还有 1 秒")
  precondition(ResetNoticePresentation.expectedCountdown(pending("rollout",0),now:now)=="等待确认")
  precondition(ResetNoticePresentation.expectedCountdown(pending("announced",-120),now:now)=="等待确认")
  precondition(ResetNoticePresentation.expectedCountdown(pending("confirmed",7200),now:now)==nil)
  precondition(ResetNoticePresentation.expectedCountdown(pending("confirmed",-5),now:now)==nil)
  precondition(ResetNoticePresentation.expectedCountdown(pending("announced",nil),now:now)==nil)
  precondition(ResetNoticePresentation.expectedCountdown(pending("expired_unconfirmed",1),now:now)==nil)
  print("PASS public reset statistics: local year, cross-year 30 days, DST, typed source dedup, revisions, cached/empty outcomes")
  print("PASS reset notices: baseline, quiet, stage deduplication and persisted restart")
 }
}
