import Foundation

@main struct DetailTests {
    static func main() {
        let a=TokenUsageCounts(input:1390310,output:12960,cached:1334416,reasoning:511)!
        let observation=TokenDetailEvent(session:"s",turn:"t",stamp:1001,cumulative:a,delta:a)
        var book=TokenDetailLedger()
        book.accept(observation);book.accept(observation)
        let summary=book.summary(from:1000,through:2000)
        precondition(summary.total==1403270 && summary.cached==1334416 && summary.uncached==55894 && summary.reasoning==511)
        precondition(abs(summary.cacheRatio!-1334416.0/1390310.0)<0.000001 && summary.requests==1)
        book.accept(TokenDetailEvent(session:"s2",turn:"t2",stamp:1002,cumulative:.zero,delta:.zero))
        precondition(book.summary(from:1002,through:1002).total==0)
        precondition(book.summary(from:1200,through:1201).total==nil)
        let missing=TokenUsageCounts(input:50,output:20)!
        book.accept(TokenDetailEvent(session:"s2",turn:"t2",stamp:1003,cumulative:missing,delta:missing))
        precondition(book.summary(from:1000,through:2000).cached==nil && book.summary(from:1000,through:2000).total==1403340)
        precondition(TokenDetailLedger.union([TokenTimeSpan(start:0,end:10),TokenTimeSpan(start:5,end:20),TokenTimeSpan(start:22,end:23)])==21)
        let account=String(repeating:"a",count:64),other=String(repeating:"b",count:64)
        var meter=PlusWindowMeter()
        precondition(meter.observe(account:account,plan:"plus",minutes:300,used:100,reset:19000,now:1000)==nil)
        meter=PlusWindowMeter()
        precondition(meter.observe(account:account,plan:"plus",minutes:300,used:10,reset:19000,now:1001)==nil)
        let event=TokenDetailEvent(session:"s",turn:"t",stamp:1002,cumulative:a,delta:a)
        meter.accept(event,at:1002);meter.accept(event,at:1002)
        let hit=meter.observe(account:account,plan:"plus",minutes:300,used:100,reset:19000,now:1003)
        precondition(hit?.knownTokens==1403270 && hit?.windowStart==1000 && hit?.exhaustedAt==1003)
        precondition(meter.observe(account:account,plan:"plus",minutes:300,used:100,reset:19000,now:1004)==nil)
        precondition(meter.observe(account:account,plan:"plus",minutes:300,used:5,reset:37000,now:19001)==nil)
        meter.accept(TokenDetailEvent(session:"s",turn:"t3",stamp:19002,cumulative:.zero,delta:.zero),at:19002)
        let second=meter.observe(account:account,plan:"plus",minutes:300,used:100,reset:37000,now:19003)
        precondition(second?.knownTokens==0)
        precondition(meter.observe(account:account,plan:"plus",minutes:300,used:10,reset:55000,now:37001)==nil)
        precondition(meter.observe(account:other,plan:"plus",minutes:300,used:100,reset:55000,now:37002)==nil)
        precondition(meter.observe(account:other,plan:"pro",minutes:300,used:100,reset:55000,now:37003)==nil)
        func row(_ n:Double,_ type:String,_ payload:[String:Any])->Data {
            try! JSONSerialization.data(withJSONObject:["timestamp":String(n),"type":type,"payload":payload])
        }
        var tracker=TokenUsageTracker(detailEnabled:true)
        let source:[String:Any]=["source":"vscode","originator":"Codex Desktop","thread_source":"agent_created_thread","id":"sid","session_id":"sid"]
        let records=[row(1000,"session_meta",source),
            row(1001,"event_msg",["type":"task_started","turn_id":"local","root_turn_id":"outer"]),
            row(1002,"turn_context",["turn_id":"local","root_turn_id":"outer","model":"m"]),
            row(1003,"response_item",["type":"function_call","call_id":"a"]),
            row(1004,"response_item",["type":"function_call","call_id":"b"]),
            row(1005,"response_item",["type":"function_call_output","call_id":"a"]),
            row(1006,"response_item",["type":"function_call_output","call_id":"b"]),
            row(1007,"event_msg",["type":"token_count","info":["total_token_usage":["input_tokens":1390310,"output_tokens":12960,"total_tokens":1403270,"cached_input_tokens":1334416,"reasoning_output_tokens":511],"last_token_usage":["input_tokens":1390310,"output_tokens":12960,"total_tokens":1403270,"cached_input_tokens":1334416,"reasoning_output_tokens":511]]]),
            row(1008,"event_msg",["type":"task_complete","turn_id":"local","root_turn_id":"outer"])]
        var seen:[TokenDetailEvent]=[],last:TokenTaskReport?
        for record in records {
            if let report=tracker.ingest(record,since:0,now:2000,time:{Double($0) ?? 0}).last {last=report}
            if let event=tracker.detailEvent {seen.append(event)}
        }
        precondition(seen.count==1 && seen[0].delta.cached==1334416 && seen[0].turn=="local")
        precondition(last?.efficiency?.toolCount==2 && TokenDetailLedger.union(last!.efficiency!.toolIntervals)==3)
        var disabled=TokenUsageTracker()
        for record in records {_=disabled.ingest(record,since:0,now:2000,time:{Double($0) ?? 0});precondition(disabled.detailEvent==nil)}
        var collection=TokenDetailCollection()
        let name1="合成会话 👩‍💻"
        let time=1700000000.0
        var one=TokenTaskReport(key:UUID(),start:time,lastAt:time+60,end:time+60,knownTotal:1,partial:false,phase:.finished,estimate:nil,sessionID:"s1",turnID:"t1")
        one.generation=GenerationTotals(output:65,seconds:2,incomplete:true)
        let two=TokenTaskReport(key:UUID(),start:time+120,lastAt:time+180,end:time+180,knownTotal:0,partial:false,phase:.finished,estimate:nil,sessionID:"s1",turnID:"t2")
        let three=TokenTaskReport(key:UUID(),start:time+240,lastAt:time+250,end:time+250,knownTotal:nil,partial:true,phase:.finished,estimate:nil,sessionID:"private-id",turnID:"t3",timingKnown:false)
        for r in [one,two,three]{collection.ingest(r,nil)}
        let rows=collection.rollup(.today,now:Date(timeIntervalSince1970:time+300),calendar:Calendar(identifier:.gregorian)).rows
        precondition(rows.count==3 && rows[0].title(["s1":name1])==name1 && rows[1].title(["s1":name1])==name1)
        precondition(rows[0].subtitle() != rows[1].subtitle())
        precondition(rows[2].title([:]).hasPrefix("未命名会话 · ") && !rows[2].title([:]).contains("private-id") && rows[2].subtitle().hasPrefix("记录 "))
        let allScopes=TokenDetailScope.allCases.map(\.label)
        precondition(allScopes==["会话与任务","今天","近7天","近30天"],"one combined session/task scope")
        let now=Date(timeIntervalSince1970:time+300)
        let small=TokenUsageCounts(input:2,output:3,cached:1,reasoning:0)!
        collection.ingest(one,TokenDetailEvent(session:"s1",turn:"t1",stamp:time+20,cumulative:small,delta:small))
        collection.ingest(two,TokenDetailEvent(session:"s1",turn:"t2",stamp:time+130,cumulative:.zero,delta:.zero))
        var selection=TokenDetailSelection()
        let catalog=collection.sessionChoices(now:now)
        precondition(catalog.count==2 && catalog.first?.session=="private-id")
        selection.reconcile(catalog)
        precondition(selection.session=="private-id" && selection.turn=="t3")
        selection.choose(session:"s1",catalog:catalog)
        precondition(selection.turn=="t2" && collection.rollup(.conversation,now:now,selection:selection).composition.total==0)
        selection.choose(turn:"t1")
        let selectedRow=collection.rollup(.conversation,now:now,selection:selection).rows.first!
        precondition(selectedRow.composition.total==5 && selectedRow.cacheHitText=="50%" && selectedRow.outputSpeedText=="≈32.5*")
        selection.choose(turn:"t2")
        let zeroRow=collection.rollup(.conversation,now:now,selection:selection).rows.first!
        precondition(zeroRow.composition.total==0 && zeroRow.cacheHitText=="—" && zeroRow.outputSpeedText=="—")
        let knownNoCache=TokenUsageCounts(input:4,output:1,cached:0,reasoning:0)!
        var missingMetrics=TokenDetailCollection()
        missingMetrics.ingest(one,TokenDetailEvent(session:"s1",turn:"t1",stamp:time+25,cumulative:knownNoCache,delta:knownNoCache))
        selection.choose(turn:"t1")
        precondition(missingMetrics.rollup(.conversation,now:now,selection:selection).rows.first?.cacheHitText=="0%")
        precondition(collection.rollup(.conversation,now:now,selection:selection).rows.first?.outputSpeedText=="≈32.5*")

        selection.choose(turn:nil)
        let accumulated=collection.rollup(.conversation,now:now,selection:selection)
        precondition(accumulated.rows.count==2 && accumulated.composition.total==5 && accumulated.partial)
        selection.choose(turn:"t1")
        selection.reconcile(Array(catalog.reversed()))
        precondition(selection.session=="s1" && selection.turn=="t1")
        let absent=TokenDetailCollection()
        selection.reconcile(absent.sessionChoices(now:now))
        precondition(selection.session=="s1" && selection.turn=="t1")
        precondition(absent.rollup(.conversation,now:now,selection:selection).rows.isEmpty && absent.rollup(.conversation,now:now,selection:selection).composition.total==nil)
        precondition(collection.rollup(.today,now:now,selection:selection).rows.count==3)
        // Stress the existing bounded maximum: 1,024 turns, 8,192 events.
        var bounded=TokenDetailCollection()
        let unit=TokenUsageCounts(input:1,output:0,cached:0,reasoning:0)!
        for k in 0..<1024 {
            let t="turn-"+String(k),start=time+Double(k*10)
            var r=TokenTaskReport(key:UUID(),start:start,lastAt:start+9,end:start+9,knownTotal:8,partial:false,phase:.finished,estimate:nil,sessionID:"bounded",turnID:t)
            r.efficiency=TokenEfficiencyObservation()
            for i in 1...8 {
                let c=TokenUsageCounts(input:Int64(i),output:0,cached:0,reasoning:0)!
                let e=TokenDetailEvent(session:"bounded",turn:t,stamp:start+Double(i),cumulative:c,delta:unit)
                bounded.ingest(r,e)
            }
        }
        let before=Date()
        let stress=bounded.rollup(.thirty,now:Date(timeIntervalSince1970:time+11000))
        precondition(stress.rows.count==1024 && stress.composition.total==8192 && stress.rows.allSatisfy{$0.composition.total==8 && $0.composition.cached==0 && $0.composition.requests==8})
        print("PASS 1024-turn / 8192-event bounded rollup, all exact rows: "+String(format:"%.3fs",Date().timeIntervalSince(before)))
        print("PASS unified session/task selection, stable refresh, exact per-task/accumulated totals, missing and independent history")
        print("PASS detail composition, missing vs true zero, duplicate, union, local-only Plus window transition and account isolation")
    }
}
