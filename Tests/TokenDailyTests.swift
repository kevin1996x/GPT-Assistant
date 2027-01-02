import Foundation

private func instant(_ value:String)->Date {
    ISO8601DateFormatter().date(from:value)!
}
private func counts(_ input:Int64,_ output:Int64)->DailyTokenCounts {
    DailyTokenCounts(input:input,output:output,total:input+output)!
}
private func check(_ condition:@autoclosure ()->Bool,_ message:String){
    if !condition(){fatalError(message)}
}
@main struct TokenDailyTests {
    static func main() throws {
        var cal=Calendar(identifier:.gregorian)
        cal.timeZone=TimeZone(identifier:"America/Los_Angeles")!
        let now=instant("2026-11-03T12:00:00Z")
        let before=instant("2026-11-01T06:50:00Z") // Oct 31 locally
        let after=instant("2026-11-01T07:10:00Z") // Nov 1 locally
        var accumulator=DailyTokenAccumulator(calendar:cal,days:7,now:now)
        var cursor=DailyTokenCursor()
        cursor.startFreshRoot()
        cursor.startTurn("root")
        cursor.bindModel("model",turn:"root")
        accumulator.ingest(cursor:&cursor,date:before,cumulative:counts(100,20),last:counts(100,20))
        accumulator.ingest(cursor:&cursor,date:before,cumulative:counts(100,20),last:counts(100,20)) // duplicate rate-limit event
        accumulator.ingest(cursor:&cursor,date:after,cumulative:counts(160,40),last:counts(60,20))
        let report=accumulator.report
        check(report.days.count==7,"7 local dates expected (DST)")
        check(report.knownTotal==200,"first fresh delta + second delta once")
        check(report.days.first(where:{$0.date==cal.startOfDay(for:before)})?.knownTokens==120,"prior local date correctly bucketed")
        check(report.days.first(where:{$0.date==cal.startOfDay(for:after)})?.knownTokens==80,"later event belongs to next local date")
        check(report.days.first(where:{$0.date==cal.startOfDay(for:now)})?.knownTokens==nil,"no data must not become zero")

        var explicitZero=DailyTokenAccumulator(calendar:cal,days:7,now:now)
        var zero=DailyTokenCursor()
        zero.startFreshRoot();zero.startTurn("zero");zero.bindModel("model",turn:"zero")
        explicitZero.ingest(cursor:&zero,date:before,cumulative:counts(0,0),last:counts(0,0))
        check(explicitZero.report.knownTotal==0,"explicit zero is known (not missing)")
        check(explicitZero.report.days.first(where:{$0.date==cal.startOfDay(for:before)})?.knownTokens==0,"explicit zero bucket")
        check(explicitZero.report.days.first(where:{$0.date==cal.startOfDay(for:now)})?.knownTokens==nil,"unobserved bucket distinct from explicit zero")

        var partial=DailyTokenAccumulator(calendar:cal,days:30,now:now)
        var tail=DailyTokenCursor()
        tail.startRootTail()
        tail.startTurn("root")
        tail.bindModel("model",turn:"root")
        partial.ingest(cursor:&tail,date:before,cumulative:counts(1000,500),last:counts(1000,500))
        partial.ingest(cursor:&tail,date:after,cumulative:counts(1060,520),last:counts(60,20))
        check(partial.report.knownTotal==80,"midfile first snapshot cannot count old totals")
        partial.ingest(cursor:&tail,date:after.addingTimeInterval(1),cumulative:counts(20,5),last:counts(20,5))
        partial.ingest(cursor:&tail,date:after.addingTimeInterval(2),cumulative:counts(30,10),last:counts(10,5))
        check(partial.report.knownTotal==95,"counter reset is not counted; later confirmed delta is")
        partial.ingest(cursor:&tail,date:before,cumulative:counts(100,100),last:counts(70,90))
        check(partial.report.knownTotal==95,"out-of-order record ignored")
        partial.ingest(cursor:&tail,date:now.addingTimeInterval(60),cumulative:counts(200,200),last:counts(170,190))
        check(partial.report.knownTotal==95,"future record ignored")
        check(partial.report.days.count==30,"30 days including DST transitions")

        var noLifecycle=DailyTokenCursor()
        noLifecycle.startRootTail()
        partial.ingest(cursor:&noLifecycle,date:before,cumulative:counts(1000,500),last:nil)
        partial.ingest(cursor:&noLifecycle,date:after,cumulative:counts(1010,510),last:counts(10,10))
        check(partial.report.knownTotal==115,"known root tail allows exact checked subsequent daily delta without replaying old turn")
        partial.ingest(cursor:&noLifecycle,date:after.addingTimeInterval(1),cumulative:counts(1020,520),last:nil)
        check(partial.report.knownTotal==115,"tail with no task context and no last increment remains unknown")
        noLifecycle.invalidateLifecycle()
        partial.ingest(cursor:&noLifecycle,date:after.addingTimeInterval(2),cumulative:counts(1030,530),last:counts(10,10))
        partial.ingest(cursor:&noLifecycle,date:after.addingTimeInterval(3),cumulative:counts(1040,540),last:counts(10,10))
        check(partial.report.knownTotal==115,"explicit ambiguous lifecycle does not admit root-tail estimates")
        var another=DailyTokenCursor()
        another.startFreshRoot(); another.startTurn("independent"); another.bindModel("model",turn:"independent")
        partial.ingest(cursor:&another,date:after,cumulative:counts(10,5),last:counts(10,5))
        check(partial.report.knownTotal==130,"parallel root contributes its own independent cumulative delta")
        var sub=DailyTokenCursor()
        sub.startSubagent()
        sub.startTurn("sub")
        sub.bindModel("model",turn:"sub")
        partial.ingest(cursor:&sub,date:after,cumulative:counts(1000,500),last:counts(1000,500))
        check(partial.report.knownTotal==130,"explicit subagent excluded, never double counted")
        check(DailyTokenCounts(input:1,output:2,total:4)==nil,"reject inconsistent total")
        check(DailyTokenCounts(input:1,output:2,total:3,cached:2)==nil,"reject cached input above input")
        check(DailyTokenCounts(input:1,output:2,total:3,reasoning:3)==nil,"reject reasoning above output")

        // 90-day range and Monday-based weekly buckets use local calendar dates,
        // retain partial interval edges, and never interpret unobserved days as 0.
        let yearEnd=instant("2027-01-05T12:00:00Z")
        let ninety=DailyTokenAccumulator(calendar:cal,days:90,now:yearEnd).report
        check(ninety.days.count==90 && ninety.knownTotal==nil,"90-day range all unknown")
        let crossDays=(0..<8).map { i in
            DailyTokenDay(date:cal.date(byAdding:.day,value:i,to:cal.startOfDay(for:instant("2026-12-29T18:00:00Z")))!,knownTokens:[nil,10,0,nil,5,nil,100,nil][i])
        }
        let cross=DailyTokenReport(days:crossDays,calendar:cal,knownTotal:115,filesRead:1,boundedOrIncomplete:true)
        let weeks=cross.buckets(.weekly)
        check(weeks.count==2 && weeks[0].dayCount==6 && weeks[0].observedDays==3 && weeks[0].knownTokens==15,"week sums only known interval dates; ISO Monday, year transition")
        check(weeks[1].dayCount==2 && weeks[1].observedDays==1 && weeks[1].knownTokens==100,"partial following week")
        let daily=cross.buckets(.daily)
        check(daily[0].knownTokens==nil && daily[2].knownTokens==0,"daily unknown and observed zero distinguished")
        check(TokenHistoryBucket.lineRuns(daily)==[[1,2],[4],[6]],"line never draws across missing data; explicit 0 is part of known run")
        let emptyWeek=ninety.buckets(.weekly)
        check(emptyWeek.count>=13 && emptyWeek.allSatisfy{$0.knownTokens==nil && $0.observedDays==0},"90-day missing weeks remain unknown")
        let allZero=DailyTokenReport(days:crossDays.map{DailyTokenDay(date:$0.date,knownTokens:0)},calendar:cal,knownTotal:0,filesRead:1,boundedOrIncomplete:false)
        check(allZero.buckets(.weekly).allSatisfy{$0.knownTokens==0 && $0.observedDays==$0.dayCount},"observed zero-week is not missing")
        check(TokenChartMode.allCases.count==3 && TokenChartGranularity.allCases.count==2 && TokenHistoryPeriod.allCases.map(\.days)==[7,30,90],"chart options and supported durations")

        let base=FileManager.default.temporaryDirectory.appendingPathComponent("token-daily-test-"+UUID().uuidString,isDirectory:true)
        defer {try? FileManager.default.removeItem(at:base)}
        let dir=base.appendingPathComponent("2026/11/01",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let path=dir.appendingPathComponent("rollout-test.jsonl")
        let records = [
            #"{"type":"session_meta","timestamp":"2026-11-01T00:00:00Z","payload":{"id":"a","source":"cli"}}"#,
            #"{"type":"event_msg","timestamp":"2026-11-01T06:40:00Z","payload":{"type":"task_started","turn_id":"r","root_turn_id":"r"}}"#,
            #"{"type":"turn_context","timestamp":"2026-11-01T06:41:00Z","payload":{"turn_id":"r","model":"m"}}"#,
            #"{"type":"event_msg","timestamp":"2026-11-01T06:50:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120},"last_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120}}}}"#,
            #"{"type":"event_msg","timestamp":"2026-11-01T07:10:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":160,"output_tokens":40,"total_tokens":200},"last_token_usage":{"input_tokens":60,"output_tokens":20,"total_tokens":80}}}}"#
        ]
        try Data((records.joined(separator:"\n")+"\n").utf8).write(to:path)
        let scanned=TokenDailyHistory.scan(root:base,days:7,calendar:cal,now:now,cancelled:{false})
        check(scanned?.knownTotal==200,"safe fixture scanner returns daily deltas")
        let scanned90=TokenDailyHistory.scan(root:base,days:90,calendar:cal,now:now,cancelled:{false})
        check(scanned90?.days.count==90 && scanned90?.knownTotal==200 && scanned90?.filesRead==1,"90-day range preserves capped local fixture reading")
        let duplicate=dir.appendingPathComponent("rollout-duplicate.jsonl")
        try FileManager.default.copyItem(at:path,to:duplicate)
        let restarted=TokenDailyHistory.scan(root:base,days:7,calendar:cal,now:now,cancelled:{false})
        check(restarted?.knownTotal==200,"duplicate session and repeat scans never double count")
        let detail=TokenDailyHistory.detailCollection(root:base,days:7,calendar:cal,now:now,cancelled:{false})
        let detailRange=detail?.rollup(.seven,now:now,calendar:cal)
        check(detailRange?.composition.total==200 && detailRange?.composition.cached==nil && detailRange?.rows.count==1,"new details use verified cumulative delta, mirror dedup and unknown cached split")
        check(detail?.rollup(.thirty,now:now,calendar:cal).composition.total==200,"larger range never double counts")
        check(TokenDailyHistory.detailCollection(root:base,days:7,calendar:cal,now:now,cancelled:{true})==nil,"detail scan revocation stops")

        try FileManager.default.removeItem(at:path)
        try FileManager.default.removeItem(at:duplicate)
        let empty=TokenDailyHistory.scan(root:base,days:7,calendar:cal,now:now,cancelled:{false})
        check(empty?.knownTotal==nil,"deleted history no longer displayed")
        var desktop=records
        desktop[0]=#"{"type":"session_meta","payload":{"id":"s","session_id":"s","source":"vscode","originator":"Codex Desktop","thread_source":"agent_created_thread"}}"#
        desktop[1]=desktop[1].replacingOccurrences(of:#""root_turn_id":"r""#,with:#""root_turn_id":"outer""#)
        desktop[2]=desktop[2].replacingOccurrences(of:#""model":"m""#,with:#""model":"m","root_turn_id":"outer""#)
        try Data((desktop.joined(separator:"\n")+"\n").utf8).write(to:path)
        check(TokenDailyHistory.scan(root:base,days:7,calendar:cal,now:now,cancelled:{false})?.knownTotal==200,"Desktop daily count")
        try FileManager.default.removeItem(at:path)
        let outside=base.appendingPathComponent("outside.jsonl")
        try Data((records.joined(separator:"\n")+"\n").utf8).write(to:outside)
        try FileManager.default.createSymbolicLink(at:path,withDestinationURL:outside)
        check(TokenDailyHistory.scan(root:base,days:7,calendar:cal,now:now,cancelled:{false})?.knownTotal==nil,"symlink record refused")
        check(TokenDailyHistory.scan(root:base,days:7,calendar:cal,now:now,cancelled:{true})==nil,"revocation/cancellation immediately halts scan")
        print("PASS daily token accounting: duplicate, partial, resets, local DST/day, parallel roots, explicit subagent exclusion, strict arithmetic, bounded authorised fixture scan")
    }
}
