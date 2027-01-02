import Foundation

@main struct TokenUsageTests {
    static func main()throws {
        var assertions=0
        func check(_ value:@autoclosure()->Bool,_ message:String) {
            assertions+=1;precondition(value(),message)
        }
        func row(_ at:Double,_ type:String,_ fields:[String:Any])->Data {
            try! JSONSerialization.data(withJSONObject:["timestamp":String(at),"type":type,"payload":fields])
        }
        func counts(_ input:Int64,_ output:Int64,_ reasoning:Int64=0,_ cached:Int64=0)->[String:Any] {
            ["input_tokens":input,"output_tokens":output,"reasoning_output_tokens":reasoning,"cached_input_tokens":cached,"total_tokens":input+output]
        }
        func event(_ at:Double,_ kind:String,_ fields:[String:Any]=[:])->Data {
            row(at,"event_msg",fields.merging(["type":kind]){a,_ in a})
        }
        func usage(_ at:Double,_ total:[String:Any],_ last:[String:Any])->Data {
            event(at,"token_count",["info":["total_token_usage":total,"last_token_usage":last]])
        }
        func context(_ at:Double,_ id:String,_ model:String="model-a")->Data {row(at,"turn_context",["turn_id":id,"model":model])}
        func item(_ at:Double,_ kind:String,_ fields:[String:Any]=[:])->Data {
            row(at,"response_item",fields.merging(["type":kind]){a,_ in a})
        }
        var tracker=TokenUsageTracker()
        var book=TokenBatchBook()
        let parse:(String)->Double={Double($0) ?? 0}
        func feed(_ d:Data,now:Double=1100) {
            for report in tracker.ingest(d,since:1000,now:now,time:parse) {book.accept(report)}
        }
        for (value,expected) in [(0,"0"),
            (9999,"9,999"),
            (20000000,"20,000,000（约2千万）"),
            (22584724,"22,584,724（约2.3千万）"),
            (22500000,"22,500,000（约2.3千万）"),
            (22499999,"22,499,999（约2.2千万）"),
            (1790500,"1,790,500（约179.1万）"),
            (9999499,"9,999,499（约999.9万）"),
            (9999500,"9,999,500（约1千万）"),
            (9223372036854775807,"9,223,372,036,854,775,807（约92233720368.5亿）"),
            (10000,"10,000（约1万）"),
            (9999999,"9,999,999（约1千万）"),
            (12229897,"12,229,897（约1.2千万）"),
            (60000000,"60,000,000（约6千万）"),
            (99499999,"99,499,999（约9.9千万）"),
            (99500000,"99,500,000（约1亿）"),
            (99950000,"99,950,000（约1亿）"),
            (120000000,"120,000,000（约1.2亿）"),
            (4540000000,"4,540,000,000（约45.4亿）")] {
            if let suffix=expected.components(separatedBy:"（约").dropFirst().first {
                check(TokenBatchSnapshot.short(Int64(value))==String(suffix.dropLast()),"chart and total agree")
            }
            check(TokenBatchSnapshot.number(Int64(value))==expected,"Chinese exact total and rounding")
        }
        // Baseline from old historical cumulative metadata; do not count the old turn.
        feed(usage(999,counts(1000,100,40,500),counts(100,10)),now:1100)
        feed(event(1000,"task_started",["turn_id":"a","root_turn_id":"a"]))
        feed(context(1001,"a"))
        feed(item(1005,"custom_tool_call",["call_id":"tool"]))
        check(book.snapshot(at:1005).phaseLabel=="暂停","tool execution must pause")
        feed(item(1010,"custom_tool_call_output",["call_id":"tool"]))
        feed(usage(1010.1,counts(1400,300,90,600),counts(400,200,50,100)))
        let first=book.snapshot(at:1010.1)
        check(first.knownTotal==600 && !first.partial,"cached/reasoning not added twice")
        check(abs((first.details.first?.rate?.value ?? 0)-50)<0.001,"model segment duration excludes tool execution")
        feed(usage(1011,counts(1400,300,90,600),counts(400,200,50,100))) // duplicate
        check(book.snapshot(at:1011).knownTotal==600,"same cumulative snapshot deduplicates")
        feed(item(1014,"message",["role":"assistant"]))
        feed(usage(1014.1,counts(1800,420,100,700),counts(400,120,10,100)))
        check(book.snapshot(at:1014.1).knownTotal==1120,"sum current task deltas")
        feed(event(1015,"task_complete",["turn_id":"a","root_turn_id":"a"]))
        let finished=book.snapshot(at:1015)
        check(finished.knownTotal==1120 && abs((finished.aggregateRate ?? 0)-320/7.9)<0.001,"completed weighted output excludes tool time")
        check(book.snapshot(at:2000).details.isEmpty,"old results expire")
        check(book.snapshot(at:1615).aggregateRate != nil && book.snapshot(at:1615.01).aggregateRate==nil,"600s retention")
        check(finished.details[0].text([.speed]).contains("平均 ≈41 tok/s") && !finished.explanation([.duration]).contains("平均"),"detail and opt-out")
        // New file with no baseline: first cumulative is not treated as current task.
        tracker=TokenUsageTracker();book=TokenBatchBook()
        feed(event(1001,"task_started",["turn_id":"b","root_turn_id":"b"]));feed(context(1002,"b"))
        feed(usage(1003,counts(1000,100),counts(1000,100)))
        check(book.snapshot(at:1003).knownTotal==nil,"unknown first cumulative not task total")
        feed(item(1005,"message",["role":"assistant"]))
        feed(usage(1006,counts(1200,160),counts(200,60)))
        check(book.snapshot(at:1006).knownTotal==260 && book.snapshot(at:1006).partial,"known partial after unknown baseline")
        feed(usage(1007,counts(10,1),counts(10,1)))
        check(book.snapshot(at:1007).knownTotal==260 && book.snapshot(at:1007).partial && book.snapshot(at:1007).aggregateRate==nil,"reset preserves partial, no invented delta")
        // Fresh root file permits zero baseline only when the first model usage agrees.
        tracker=TokenUsageTracker();book=TokenBatchBook()
        feed(row(1000,"session_meta",["source":"cli"]));feed(event(1001,"task_started",["turn_id":"c","root_turn_id":"c"]));feed(context(1002,"c"))
        feed(usage(1003,counts(0,0),counts(0,0)))
        check(book.snapshot(at:1003).knownTotal==0,"explicit zero task observation")
        feed(item(1004,"message",["role":"assistant"]));feed(usage(1005,counts(40,20,5,10),counts(40,20,5,10)))
        check(book.snapshot(at:1005).knownTotal==60 && !book.snapshot(at:1005).partial,"fresh root initial usage")
        feed(context(1006,"c","different-model"))
        check(book.snapshot(at:1006).partial && book.snapshot(at:1006).aggregateRate==nil,"model transition disables estimate")
        tracker=TokenUsageTracker();book=TokenBatchBook()
        feed(row(1000,"session_meta",["source":["subagent":"fixture"]]));feed(event(1001,"task_started",["turn_id":"child","root_turn_id":"child"]));feed(context(1002,"child"));feed(usage(1003,counts(10,5),counts(10,5)))
        check(book.snapshot(at:1003).details.isEmpty,"subagent source excluded")
        // Multiple tools count valid total but cannot time a single generation interval.
        tracker=TokenUsageTracker();book=TokenBatchBook()
        feed(usage(999,counts(100,10),counts(100,10)))
        feed(event(1000,"task_started",["turn_id":"p","root_turn_id":"p"]));feed(context(1001,"p"))
        feed(item(1004,"function_call",["call_id":"x"]));feed(item(1005,"custom_tool_call",["call_id":"y"]))
        feed(item(1006,"function_call_output",["call_id":"x"]));feed(item(1007,"custom_tool_call_output",["call_id":"y"]))
        feed(usage(1008,counts(200,60),counts(100,50)))
        check(book.snapshot(at:1008).knownTotal==150 && book.snapshot(at:1008).aggregateRate==nil,"multiple tools total yes, ambiguous rate no")
        feed(event(1009,"exec_approval_request",["call_id":"a"]));feed(event(1010,"request_permissions",["call_id":"b"]))
        feed(event(1011,"approval_response",["call_id":"a"]))
        check(book.snapshot(at:1011).phaseLabel=="暂停","remaining approval blocks")
        feed(event(1012,"request_resolved",["call_id":"b"]));feed(usage(1013,counts(250,70),counts(50,10)))
        check(book.snapshot(at:1013).knownTotal==210,"approval interval not treated as generation speed")
        var untimed=book,endingTracker=tracker
        for r in endingTracker.ingest(event(1014,"task_complete",["turn_id":"p"]),since:1000,now:1100,time:parse){untimed.accept(r)}
        check(untimed.snapshot(at:1014).metricText(.speed)=="— tok/s","no timed output")
        // Delayed historical snapshot after current task cannot become baseline.
        feed(usage(999,counts(100,10),counts(100,10)))
        check(book.snapshot(at:1014).partial && book.snapshot(at:1014).aggregateRate==nil,"out of order history fails closed")
        // Opt-in while a verified root turn is running. Never import old usage.
        tracker=TokenUsageTracker();book=TokenBatchBook()
        feed(event(980,"task_started",["turn_id":"mid","root_turn_id":"mid"]))
        feed(context(981,"mid"));feed(usage(995,counts(80,20),counts(80,20)))
        check(book.snapshot(at:1000).details.isEmpty,"no pre-opt-in activity")
        feed(usage(1002,counts(100,30),counts(20,10)))
        check(book.snapshot(at:1002).knownTotal==nil,"first crossing snapshot is baseline only")
        feed(item(1005,"custom_tool_call",["call_id":"one"]))
        feed(item(1011,"custom_tool_call_output",["call_id":"one"]))
        feed(usage(1011,counts(110,90),counts(10,60)))
        let resumed=book.snapshot(at:1011)
        check(resumed.knownTotal==70 && resumed.partial && resumed.aggregateRate==20,"mid-turn observer must resume and exclude tool time")
        feed(item(1015,"message",["role":"assistant"]));feed(usage(1015,counts(130,130),counts(20,40)))
        check(book.snapshot(at:1015).aggregateRate==10,"successive segment refresh")
        check(book.snapshot(at:1040).details.first?.rate==nil,"expired detail speed")
        check(book.snapshot(at:1035).aggregateRate==10 && book.snapshot(at:1035.01).aggregateRate==nil,"20s freshness")
        feed(event(1041,"task_complete",["turn_id":"mid"]))
        let subset=book.snapshot(at:1041)
        check(subset.explanation([.speed]).contains("部分平均：只有有效生成区间"),"partial coverage in tooltip")
        check(subset.cardMetric(.speed)=="均* ≈14 tok/s" && finished.cardMetric(.speed)=="均 ≈41 tok/s","card averages")
        check(book.snapshot(at:1041).metricText(.speed)=="部分平均 ≈14 tok/s","mid-turn weighted subset 100/7")
        // New client logs may contain consecutive token snapshots without an
        // explicit assistant-message terminal; only uninterrupted generation
        // with a known boundary may produce the approximate rate.
        tracker=TokenUsageTracker();book=TokenBatchBook()
        feed(row(1000,"session_meta",["source":"cli"]))
        feed(event(1001,"task_started",["turn_id":"stream","root_turn_id":"stream"]))
        feed(context(1002,"stream"))
        feed(usage(1004,counts(40,20),counts(40,20)))
        check(book.snapshot(at:1004).aggregateRate==10,"uninterrupted token snapshot estimates generation")
        feed(usage(1006,counts(60,60),counts(20,40)))
        check(book.snapshot(at:1006).aggregateRate==20,"consecutive token snapshots refresh rate")
        let speed = book.snapshot(at:1006)
        check(speed.metricText(.speed)=="≈20 tok/s" && speed.metricText(.speed,short:true)=="≈20 /s" && speed.compact.hasSuffix("·≈20 tok/s"),"speed unit spacing")
        check(finished.metricText(.speed)=="平均 ≈41 tok/s" && finished.metricText(.speed,short:true)=="均 ≈41 /s","unknown speed units")
        feed(event(1007,"exec_approval_request",["call_id":"wait"]))
        check(book.snapshot(at:1007).aggregateRate==nil,"approval does not show active generation rate")
        feed(usage(1010,counts(70,70),counts(10,10)))
        check(book.snapshot(at:1010).aggregateRate==nil,"approval wait is excluded from rate")
        check(TokenBatchSnapshot.short(4_540_000_000)=="45.4亿" && TokenBatchSnapshot.short(60_000_000)=="6千万","compact totals use Chinese units")
        feed(event(1011,"turn_aborted",["turn_id":"stream"]))
        check(book.snapshot(at:1011).metricText(.speed)=="部分平均 ≈15 tok/s" && book.snapshot(at:1011).details[0].rate==nil,"abort freezes valid subset only")
        // A string-form subagent source must not be counted as another root,
        // even if it emits a self-consistent child turn ID.
        tracker=TokenUsageTracker();book=TokenBatchBook()
        feed(row(1000,"session_meta",["source":"subagent"]))
        feed(event(1001,"task_started",["turn_id":"child","root_turn_id":"child"]))
        feed(context(1002,"child"));feed(usage(1004,counts(15,5),counts(15,5)))
        check(book.snapshot(at:1004).details.isEmpty,"string-form subagent excluded")
        tracker=TokenUsageTracker();book=TokenBatchBook()
        feed(row(1000,"session_meta",["source":"cli"]))
        feed(event(1001,"task_started",["turn_id":"stream","root_turn_id":"stream"]));feed(context(1002,"stream"))
        feed(usage(1004,counts(40,20),counts(40,20)))
        feed(Data("malformed record".utf8))
        check(book.snapshot(at:1005).aggregateRate==nil && book.snapshot(at:1005).partial,"unparseable record cannot sustain an active estimate")
        // Concurrent batches use interval overlap; completed task remains until batch ends.
        func report(_ key:UUID,_ start:Double,_ end:Double?,_ total:Int64?,_ rate:TokenRateEstimate?,_ phase:TokenTaskPhase)->TokenTaskReport {
            TokenTaskReport(key:key,start:start,lastAt:end ?? rate?.observed ?? start,end:end,knownTotal:total,partial:total==nil,phase:phase,estimate:rate)
        }
        let a=UUID(),b=UUID(),c=UUID()
        var concurrent=TokenBatchBook()
        concurrent.accept(report(a,1000,nil,100,TokenRateEstimate(output:100,start:1010,end:1015,observed:1015),.generating))
        concurrent.accept(report(b,1005,nil,200,TokenRateEstimate(output:90,start:1012,end:1015,observed:1015),.generating))
        check(concurrent.snapshot(at:1020).knownTotal==300,"concurrent task sum")
        check(abs((concurrent.snapshot(at:1020).aggregateRate ?? 0)-50)<0.001,"sum common overlapping estimates")
        concurrent.accept(report(b,1005,nil,200,TokenRateEstimate(output:90,start:1016,end:1019,observed:1019),.generating))
        check(concurrent.snapshot(at:1020).aggregateRate==nil,"never add disjoint estimates")
        concurrent.accept(report(a,1000,1018,100,nil,.finished))
        check(concurrent.snapshot(at:1020).knownTotal==300 && concurrent.snapshot(at:1020).details.count==2,"finished member retained in active batch")
        concurrent.accept(report(b,1005,1021,200,nil,.finished))
        check(concurrent.snapshot(at:1021).knownTotal==300 && concurrent.snapshot(at:1021).aggregateRate==nil,"finished batch has no generation rate")
        concurrent.accept(report(c,1022,nil,nil,nil,.calculating))
        check(concurrent.snapshot(at:1023).details.count==1 && concurrent.snapshot(at:1023).partial,"new disjoint batch resets total")
        // A late completion proves two sessions were disjoint; recompute grouping.
        var reordered=TokenBatchBook()
        reordered.accept(report(a,1000,nil,100,nil,.generating))
        reordered.accept(report(b,1010,nil,200,nil,.generating))
        reordered.accept(report(a,1000,1008,100,nil,.finished))
        check(reordered.snapshot(at:1020).details.count==1 && reordered.snapshot(at:1020).knownTotal==200,"late completion corrects batch overlap")
        reordered.clear();check(reordered.snapshot(at:1020).details.isEmpty,"revocation/restart clears private usage")
        tracker=TokenUsageTracker();book=TokenBatchBook()
        feed(row(1000,"session_meta",["source":"cli","id":"session-1"]))
        feed(event(1001,"task_started",["turn_id":"one","root_turn_id":"one"]))
        feed(context(1002,"one"));feed(usage(1004,counts(40,20,5,10),counts(40,20,5,10)))
        check(book.snapshot(at:1005).conversationTotal==60 && book.snapshot(at:1005).elapsed==4,"authoritative session total and genuine start")
        feed(item(1006,"custom_tool_call",["call_id":"wait"]))
        check(book.snapshot(at:1061).elapsed==60,"duration includes tool wait")
        feed(event(1062,"task_complete",["turn_id":"one"]))
        check(book.snapshot(at:1080).elapsed==61,"completed duration frozen")
        feed(event(1063,"task_started",["turn_id":"two"]))
        feed(context(1064,"two"));feed(usage(1065,counts(70,40,5,10),counts(30,20,0,0)))
        check(book.snapshot(at:1066).knownTotal==50 && book.snapshot(at:1066).conversationTotal==110,"conversation cumulative not current turn")
        var totalBook=TokenBatchBook()
        var firstSession=report(UUID(),1000,nil,100,nil,.generating)
        firstSession.sessionID="A";firstSession.turnID="a";firstSession.conversationTotal=500
        var duplicate=report(UUID(),1000,nil,100,nil,.generating)
        duplicate.sessionID="A";duplicate.turnID="a";duplicate.conversationTotal=500
        var secondSession=report(UUID(),1010,nil,200,nil,.generating)
        secondSession.sessionID="B";secondSession.turnID="b";secondSession.conversationTotal=800
        totalBook.accept(firstSession);totalBook.accept(duplicate);totalBook.accept(secondSession)
        let metrics=totalBook.snapshot(at:1030)
        check(metrics.knownTotal==300 && metrics.conversationTotal==1300 && metrics.elapsed==30 && metrics.details.count==2,"duplicate root dedup and distinct session totals, batch duration not sum")
        check(metrics.explanation([.duration]).contains("运行") && !metrics.details[0].text([.duration]).contains("本次"),"only enabled detail fields")
        check(TokenBatchSnapshot.timeText(61)=="1分1秒" && TokenBatchSnapshot.timeText(nil)=="—","duration formatting")
        tracker=TokenUsageTracker();book=TokenBatchBook()
        feed(row(980,"session_meta",["source":"cli","id":"resume-session"]))
        feed(event(981,"task_started",["turn_id":"resume","root_turn_id":"resume"]))
        feed(context(982,"resume"));feed(usage(995,counts(80,20),counts(80,20)))
        feed(usage(1002,counts(100,30),counts(20,10)))
        check(book.snapshot(at:1003).elapsed==nil && book.snapshot(at:1003).knownTotal==nil && book.snapshot(at:1003).conversationTotal==130,"midturn: verified cumulative only, no invented start or usage")
        book.clear();check(book.snapshot(at:1004).conversationTotal==nil && book.snapshot(at:1004).elapsed==nil,"clear private cumulative and time")
        var parallel=TokenBatchBook()
        firstSession.generation=GenerationTotals(output:100,seconds:5)
        firstSession.end=1014;firstSession.lastAt=1014;firstSession.phase = .finished
        secondSession.phase = .paused
        parallel.accept(firstSession);parallel.accept(secondSession)
        check(parallel.snapshot(at:1015).details.allSatisfy{$0.averageLabel==nil} && parallel.snapshot(at:1015).aggregateRate==nil,"no average while paused")
        secondSession.end=1016;secondSession.lastAt=1016;secondSession.phase = .finished
        secondSession.generation=GenerationTotals(output:80,seconds:1)
        parallel.accept(secondSession);parallel.accept(secondSession)
        check(parallel.snapshot(at:1016).metricText(.speed)=="平均 ≈30 tok/s","concurrent 180/6")
        duplicate.end=1017;duplicate.lastAt=1017;duplicate.partial=true;duplicate.phase = .finished
        parallel.accept(duplicate)
        check(parallel.snapshot(at:1017).metricText(.speed)=="部分平均 ≈30 tok/s","mirror replacement does not double or drop totals")
        parallel.accept(report(c,1018,nil,nil,nil,.calculating))
        check(parallel.snapshot(at:1019).metricText(.speed)=="— tok/s","next turn clears average")
        var overflowBook=TokenBatchBook()
        firstSession.knownTotal=Int64.max;firstSession.conversationTotal=Int64.max
        overflowBook.accept(firstSession);overflowBook.accept(secondSession)
        let overflow=overflowBook.snapshot(at:1020)
        check(overflow.knownTotal==nil && overflow.conversationTotal==nil && overflow.ratePartial,"bounded sums cannot overflow")
        var gap=TokenBatchBook()
        gap.accept(secondSession);gap.noteGap()
        check(gap.snapshot(at:1017).metricText(.speed,short:true)=="均* ≈80 /s","log gap marks subset")
        check(GenerationTotals(output:1,seconds:120).average.map{GenerationTotals.label($0,partial:false)}=="平均 <1 tok/s","no rounded zero")
        let desktop:[String:Any]=["source":"vscode","originator":"Codex Desktop","thread_source":"agent_created_thread","session_id":"s","id":"s"]
        func replayDesktop(_ changes:[String:Any]=[:],local:String="local",outer:String="outer") {
            tracker=TokenUsageTracker()
            feed(row(1000,"session_meta",desktop.merging(changes){_,new in new}))
            feed(event(1001,"task_started",["turn_id":"local","root_turn_id":"outer"]))
            feed(row(1002,"turn_context",["turn_id":local,"root_turn_id":outer,"model":"m"]))
            feed(item(1004,"message",["role":"assistant"]))
            feed(usage(1005,counts(80,20),counts(80,20)))
            feed(event(1006,"task_complete",["turn_id":"local","root_turn_id":"outer"]))
        }
        book=TokenBatchBook()
        replayDesktop();replayDesktop(["source":"root"])
        let paired=book.snapshot(at:1006)
        check(paired.details.count==1 && paired.knownTotal==100 && paired.aggregateRate==10 && paired.phaseLabel=="已完成","Desktop local identity, outer id and mirror")
        for change:[String:Any] in [["source":"unknown"],["originator":"other"],["thread_source":"unknown"],["session_id":"other"],
            ["parent_thread_id":"parent"],["forked_from_id":"fork"],["source":["subagent":"guardian_review"],"parent_thread_id":"parent"]] {
            book=TokenBatchBook();replayDesktop(change)
            check(book.snapshot(at:1006).details.isEmpty,"unverified Desktop or child")
        }
        for (local,outer) in [("local","other"),("other","outer"),("local","local")] {
            book=TokenBatchBook();replayDesktop(local:local,outer:outer)
            let rejected=book.snapshot(at:1006)
            check(rejected.aggregateRate==nil && rejected.knownTotal==nil && rejected.phaseLabel != "已完成","conflicting Desktop pair")
        }
        if CommandLine.arguments.count==2 {
            // Optional local sanitized fixture. Never search user session directories.
            let data=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
            let iso=ISO8601DateFormatter();iso.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
            tracker=TokenUsageTracker();book=TokenBatchBook()
            var last=0.0
            for line in data.split(separator:10) {
                for r in tracker.ingest(Data(line),since:0,now:2e9,time:{iso.date(from:$0)?.timeIntervalSince1970 ?? 0}) {
                    last=r.lastAt;book.accept(r)
                    if r.end != nil {check(r.generation.output==10533 && abs(r.generation.seconds-281.416)<0.001,"sanitized valid stages")}
                }
            }
            let replay=book.snapshot(at:last)
            check(replay.phaseLabel=="已完成" && replay.knownTotal==1631287 && replay.metricText(.speed)=="部分平均 ≈37 tok/s","sanitized completion")
        }
        print("PASS \(assertions) token accounting/phase/batch assertions")
    }
}
