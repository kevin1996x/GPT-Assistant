import Foundation

@main struct PlusExhaustionTests {
    static func main() throws {
        let directory=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("remimate-plus-fixture-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);defer{try? FileManager.default.removeItem(at:directory)}
        let file=directory.appendingPathComponent("plus-exhaustion.json")
        var calendar=Calendar(identifier:.gregorian);calendar.timeZone=TimeZone(secondsFromGMT:8*3600)!
        func utc(_ day:Int,_ hour:Int,_ minute:Int=0)->Double {calendar.date(from:DateComponents(year:2027,month:1,day:day,hour:hour,minute:minute))!.timeIntervalSince1970}
        let start=utc(1,23,30), reset=start+3600
        let tracker=PlusExhaustionStore(fileURL:file,calendar:calendar)
        let accountA=String(repeating:"a",count:64),accountB=String(repeating:"b",count:64)
        @discardableResult func observe(_ store:PlusExhaustionStore,_ pct:Double?,_ time:Double,_ end:Double?,plan:String?="plus",minutes:Int?=300,live:Bool=true,authorized:Bool=true,account:String?=String(repeating:"a",count:64))->Bool {
            store.observe(plan:plan,windowMinutes:minutes,usedPercent:pct,resetAt:end,now:time,live:live,authorized:authorized,accountKey:account)
        }
        func summary(_ store:PlusExhaustionStore,_ days:Int,_ now:Double,authorized:Bool=true,account:String?=String(repeating:"a",count:64))->PlusExhaustionSummary? {store.summary(days:days,now:now,authorized:authorized,accountKey:account)}
        @discardableResult func observe(_ pct:Double?,_ time:Double,_ end:Double?,plan:String?="plus",minutes:Int?=300,live:Bool=true,authorized:Bool=true)->Bool {observe(tracker,pct,time,end,plan:plan,minutes:minutes,live:live,authorized:authorized)}
        func summary(_ days:Int,_ now:Double,authorized:Bool=true)->PlusExhaustionSummary? {summary(tracker,days,now,authorized:authorized)}
        precondition(summary(7,start)?.observedDailyAverage==nil)
        precondition(summary(7,start)?.knownTotal==nil,"unobserved days must not be zero")
        precondition(!observe(100,start,reset,plan:"pro"));precondition(!observe(100,start,reset,minutes:10080));precondition(!observe(100,start,reset,live:false));precondition(!observe(100,start,reset,authorized:false));precondition(!observe(100,start,reset-7200));precondition(!observe(nil,start,reset));precondition(!observe(100,start,nil));precondition(!observe(100,start,start+36000));precondition(!observe(.nan,start,reset))
        precondition(!FileManager.default.fileExists(atPath:file.path),"untrusted samples must not persist")
        precondition(!observe(99.5,start,reset));precondition(summary(1,start)?.knownTotal==0 && summary(1,start)?.observedDailyAverage==0)
        precondition(observe(100,start+1,reset),"raw 100 qualifies")
        precondition(!observe(100,start+2,reset));precondition(!observe(99,start+3,reset));precondition(!observe(100,start+4,reset+90));precondition(!observe(100,start+5,reset+300))
        precondition(summary(7,start+5)?.knownTotal==1 && summary(7,start+5)?.observedDays==1)
        let reopened=PlusExhaustionStore(fileURL:file,calendar:calendar)
        precondition(!observe(reopened,100,start+6,reset),"restart dedup")
        precondition(!observe(reopened,100,start-10,reset+18000),"clock rollback does not count")
        precondition(summary(reopened,1,start-10)==nil,"rolled-back clock hides uncertain dates")
        precondition(!observe(reopened,100,utc(2,0,10),reset),"same 5h window after midnight remains deduped")
        precondition(summary(reopened,1,utc(2,0,10))?.knownTotal==0,"exhaustion assigned to first observed date")
        precondition(!observe(reopened,100,reset+10,reset+400),"early reset jitter does not become another window")
        let newTime=reset+18000, newReset=newTime+18000
        precondition(observe(reopened,100,newTime,newReset),"valid new 5h window counts again")
        precondition(summary(reopened,1,newTime)?.knownTotal==1 && summary(reopened,7,newTime)?.knownTotal==2 && summary(reopened,7,newTime)?.observedDays==2)
        precondition(summary(reopened,7,newTime)?.observedDailyAverage==1)
        precondition(summary(reopened,7,newTime,authorized:false)==nil)
        precondition(!observe(reopened,100,newReset+18000,newReset+36000,authorized:false));precondition(summary(reopened,7,newTime)?.knownTotal==2)
        let day7=calendar.date(byAdding:.day,value:6,to:Date(timeIntervalSince1970:start))!.timeIntervalSince1970
        precondition(summary(reopened,7,day7)?.knownTotal==2)
        let day8=calendar.date(byAdding:.day,value:7,to:Date(timeIntervalSince1970:start))!.timeIntervalSince1970
        precondition(summary(reopened,7,day8)?.knownTotal==1)
        let day31=calendar.date(byAdding:.day,value:30,to:Date(timeIntervalSince1970:start))!.timeIntervalSince1970
        precondition(summary(reopened,30,day31)?.knownTotal==1)
        precondition(reopened.clear());precondition(summary(reopened,30,newTime)?.knownTotal==nil && !FileManager.default.fileExists(atPath:file.path))
        let morning=utc(2,8), firstEnd=utc(2,10)
        precondition(observe(reopened,100,morning,firstEnd));precondition(!observe(reopened,100,morning+1,firstEnd))
        let afternoon=utc(2,13), secondEnd=utc(2,15)
        precondition(observe(reopened,100,afternoon,secondEnd));precondition(summary(reopened,1,afternoon)?.knownTotal==2 && summary(reopened,7,afternoon)?.knownTotal==2 && summary(reopened,30,afternoon)?.knownTotal==2)
        precondition(summary(reopened,7,afternoon)?.observedDailyAverage==2)
        precondition(reopened.clear())
        precondition(observe(reopened,100,morning,firstEnd))
        let day60=calendar.date(byAdding:.day,value:59,to:Date(timeIntervalSince1970:morning))!.timeIntervalSince1970
        precondition(summary(reopened,60,day60)?.knownTotal==1)
        let day61=calendar.date(byAdding:.day,value:60,to:Date(timeIntervalSince1970:morning))!.timeIntervalSince1970
        precondition(summary(reopened,60,day61)?.knownTotal==nil && summary(reopened,90,day61)?.knownTotal==1)
        let day90=calendar.date(byAdding:.day,value:89,to:Date(timeIntervalSince1970:morning))!.timeIntervalSince1970
        precondition(summary(reopened,90,day90)?.knownTotal==1)
        let later=calendar.date(byAdding:.day,value:90,to:Date(timeIntervalSince1970:morning))!.timeIntervalSince1970
        precondition(summary(reopened,90,later)?.knownTotal==nil)
        let stored=try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any]
        precondition((stored?["windows"] as? [[String:Any]])?.isEmpty==true && (stored?["observedDays"] as? [Int])?.isEmpty==true,"authorized read prunes expired data")
        precondition(reopened.clear())
        try Data(repeating:0,count:70000).write(to:file);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
        precondition(summary(reopened,1,morning)==nil && !observe(reopened,100,morning,firstEnd),"corrupt/oversized file fails closed")
        precondition(reopened.clear(),"explicit clear recovers oversized private regular store")
        var pacific=Calendar(identifier:.gregorian);pacific.timeZone=TimeZone(identifier:"America/Los_Angeles")!
        let dst=PlusExhaustionStore(fileURL:directory.appendingPathComponent("dst.json"),calendar:pacific)
        let before=pacific.date(from:DateComponents(year:2027,month:3,day:13,hour:23,minute:30))!.timeIntervalSince1970
        let end=before+3600
        precondition(observe(dst,100,before,end));precondition(!observe(dst,100,before+2400,end))
        let next=end+18000
        precondition(observe(dst,100,next,next+18000))
        let daily=summary(dst,2,next)!
        precondition(daily.days.map(\.count)==[1,1] && daily.knownTotal==2,"calendar day grouping across DST transition")
        precondition(dst.clear())
        let identities=PlusExhaustionStore(fileURL:directory.appendingPathComponent("identities.json"),calendar:calendar)
        precondition(!observe(identities,100,morning,firstEnd,account:nil))
        precondition(summary(identities,1,morning,account:nil)==nil)
        precondition(observe(identities,100,morning,firstEnd,account:accountA))
        precondition(summary(identities,1,morning,account:accountB)?.knownTotal==nil,"never display another account's data")
        precondition(!observe(identities,100,morning+1,firstEnd,plan:"pro",account:accountA),"Pro never records")
        precondition(summary(identities,1,morning,account:accountA)?.knownTotal==1,"plan change does not destroy same-account history")
        precondition(observe(identities,100,morning+2,firstEnd,account:accountB),"new verified account starts independent epoch")
        precondition(summary(identities,1,morning+2,account:accountA)?.knownTotal==nil && summary(identities,1,morning+2,account:accountB)?.knownTotal==1)
        var scope=PlusAccountObservation()
        scope.accept(plan:"plus",accountKey:accountA,at:morning)
        precondition(scope.current(now:morning+1,authorized:true)==accountA && scope.current(now:morning+301,authorized:true)==nil)
        scope.accept(plan:"pro",accountKey:accountA,at:morning+2)
        precondition(scope.current(now:morning+3,authorized:true)==nil)
        scope.accept(plan:nil,accountKey:nil,at:morning+3)
        precondition(scope.current(now:morning+4,authorized:true)==nil)
        scope.accept(plan:"plus",accountKey:accountB,at:morning+4)
        precondition(scope.current(now:morning+5,authorized:true)==accountB && scope.current(now:morning+5,authorized:false)==nil)
        scope.clear();precondition(scope.current(now:morning+5,authorized:true)==nil)
        let usageFile=directory.appendingPathComponent("window-usage.json")
        let usageStore=PlusExhaustionStore(fileURL:usageFile,calendar:calendar,usageOnly:true)
        let sample1=PlusWindowSample(account:accountA,resetAt:firstEnd,windowStart:firstEnd-18000,observedFrom:morning-60,exhaustedAt:morning,knownTokens:0,partial:true)
        let sample2=PlusWindowSample(account:accountA,resetAt:secondEnd,windowStart:secondEnd-18000,observedFrom:afternoon-60,exhaustedAt:afternoon,knownTokens:nil,partial:true)
        precondition(usageStore.recordUsage(sample1,authorized:true,accountKey:accountA))
        precondition(!usageStore.recordUsage(sample1,authorized:true,accountKey:accountA))
        precondition(usageStore.recordUsage(sample2,authorized:true,accountKey:accountA))
        let usageRestart=PlusExhaustionStore(fileURL:usageFile,calendar:calendar,usageOnly:true)
        precondition(!usageRestart.recordUsage(sample2,authorized:true,accountKey:accountA))
        precondition(usageRestart.usageSamples(days:7,now:afternoon,authorized:true,accountKey:accountA)?.map(\.knownTokens)==[0,nil])
        precondition(usageRestart.usageSamples(days:7,now:afternoon,authorized:true,accountKey:accountB)?.isEmpty==true)
        precondition(usageRestart.usageSamples(days:7,now:afternoon,authorized:false,accountKey:accountA)==nil)
        precondition(usageRestart.clear())
        let outside=directory.appendingPathComponent("outside.json"),link=directory.appendingPathComponent("link.json")
        try Data("untouched".utf8).write(to:outside)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:outside)
        let symlink=PlusExhaustionStore(fileURL:link,calendar:calendar)
        precondition(!observe(symlink,100,morning,firstEnd) && !symlink.clear() && summary(symlink,1,morning)==nil)
        precondition(try! Data(contentsOf:outside)==Data("untouched".utf8),"never touch linked target")
        print("PASS Plus local observations: authorized live raw quota, duplicate/restart/reset/clock/date/rolling windows, clear")
    }
}
