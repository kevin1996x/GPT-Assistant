// Appended to the production Observer and time parser by scripts/test.sh.
// No NSApplication, window, real account or OS event stream needed.
let root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
defer {try? FileManager.default.removeItem(at:root)}
var failures=0
func check(_ ok:Bool,_ name:String) {
    if !ok {failures+=1;print("FAIL",name)}
}
func waitFor(_ condition:()->Bool) {
    let deadline=Date().addingTimeInterval(3)
    while !condition() && Date()<deadline {RunLoop.main.run(until:Date().addingTimeInterval(0.05))}
}
func row(_ stamp:Double,_ type:String,_ fields:[String:Any])->Data {
    let date=iso.string(from:Date(timeIntervalSince1970:stamp))
    return try! JSONSerialization.data(withJSONObject:["timestamp":date,"type":type,"payload":fields])+Data([10])
}
func start(_ t:Double,_ session:String)->Data {
    row(t,"session_meta",["source":"cli","id":session]) +
    row(t,"event_msg",["type":"task_started","turn_id":"turn","root_turn_id":"turn"]) +
    row(t,"turn_context",["model":"m","turn_id":"turn"])
}
func usage(_ t:Double,_ n:Int)->Data {
    let last=["input_tokens":80,"output_tokens":20]
    return row(t,"event_msg",["type":"token_count","info":["total_token_usage":last.mapValues{$0*n},"last_token_usage":last]])
}
func finish(_ t:Double)->Data {row(t,"event_msg",["type":"task_complete","turn_id":"turn"])}
func rollout(_ id:String)->URL {root.appendingPathComponent("rollout-"+id+".jsonl")}
let observer=Observer(root)
defer {observer.stop()}
var displayed=TokenBatchSnapshot.empty
observer.tokenChanged={_ in displayed=observer.tokenSnapshot()}
observer.setTokenEnabled(true)
let t=Date().timeIntervalSince1970+0.01
let a=rollout("a"),b=rollout("b"),copy=rollout("copy")
for (file,id) in [(a,"a"),(b,"b"),(copy,"a")] {
    try start(t,id).write(to:file)
    observer.changed(file.path)
}
waitFor {displayed.details.count==2}
check(displayed.details.count==2 && displayed.knownTotal==nil,"start delivered, duplicate root excluded")
let writer=try FileHandle(forWritingTo:a)
defer {try? writer.close()}
try writer.seekToEnd()
// A writer can hold its fd open: deliberately deliver no subsequent changed().
let first=usage(t+0.4,1)
try writer.write(contentsOf:first.dropLast())
let writerB=try FileHandle(forWritingTo:b)
try writerB.seekToEnd()
try writerB.write(contentsOf:usage(t+0.4,1))
waitFor {displayed.knownTotal != nil}
check(displayed.knownTotal==100 && displayed.partial,"one complete snapshot, other newline pending")
try writer.write(contentsOf:first.suffix(1))
waitFor {displayed.knownTotal==200}
check(displayed.knownTotal==200 && displayed.conversationTotal==200 && !displayed.partial,"missed append recovered once")
try writer.write(contentsOf:row(t+0.5,"event_msg",["type":"exec_approval_request","call_id":"x"]))
try writerB.write(contentsOf:finish(t+0.5))
try writerB.close()
waitFor {displayed.phaseLabel=="暂停"}
check(displayed.phaseLabel=="暂停" && displayed.aggregateRate==nil && displayed.details.allSatisfy{$0.rate==nil} && displayed.knownTotal==200 && displayed.conversationTotal==200,"paused/finished details and totals")
try writer.write(contentsOf:finish(t+0.6))
waitFor {displayed.phaseLabel=="已完成"}
check(displayed.phaseLabel=="已完成" && displayed.knownTotal==200 && displayed.conversationTotal==200 && abs((displayed.aggregateRate ?? 0)-50)<0.2,"completion without notify")
observer.setTokenEnabled(false)
check(displayed.details.isEmpty && displayed.aggregateRate==nil,"revoke clears synchronously")
try writer.write(contentsOf:start(t+1,"a")+usage(t+1.5,1))
observer.changed(a.path)
RunLoop.main.run(until:Date().addingTimeInterval(1.25))
check(observer.tokenSnapshot().details.isEmpty,"no meter while disabled")
observer.setTokenEnabled(true)
let old=rollout("old")
try (start(t-100,"old")+usage(t-99,1)+finish(t-98)).write(to:old)
observer.changed(old.path)
RunLoop.main.run(until:Date().addingTimeInterval(0.6))
check(observer.tokenSnapshot().details.isEmpty,"no pre-consent completed task replay")

// Large, valid metadata-only records must not break the turn. Split just
// before the newline, and check a re-read cannot count any usage twice.
for size in [70_000,1_100_000] {
    let file=rollout("large-\(size)")
    var reader=MotionReader(),book=TokenBatchBook()
    func consume(){
        _=reader.read(file,root:root,since:t-1,collectTokens:true,time:timeOf)
        for report in reader.drainTokenReports(){book.accept(report)}
    }
    try start(t,"large").write(to:file);consume()
    var large=row(t+0.2,"response_item",["type":"reasoning"])
    large.insert(contentsOf:Data(repeating:32,count:size),at:1)
    let h=try FileHandle(forWritingTo:file);try h.seekToEnd()
    try h.write(contentsOf:large.dropLast());consume()
    try h.write(contentsOf:Data([10])+usage(t+1,1));consume();consume()
    try h.close()
    let s=book.snapshot(at:t+1.01)
    check(s.knownTotal==100 && s.conversationTotal==100 && !s.partial && s.aggregateRate != nil,"large split record \(size)")
}
// A second file for the same root may only have a partial snapshot. Its
// later pause or completion must not erase already observed counts.
var mirrored=TokenBatchBook()
let complete=TokenTaskReport(key:UUID(),start:t,lastAt:t+1,end:nil,knownTotal:100,partial:false,phase:.generating,
                             estimate:TokenRateEstimate(output:20,start:t,end:t+1,observed:t+1),
                             sessionID:"s",turnID:"same",conversationTotal:500)
var partial=TokenTaskReport(key:UUID(),start:t,lastAt:t+2,end:nil,knownTotal:nil,partial:true,phase:.paused,
                            estimate:nil,sessionID:"s",turnID:"same")
mirrored.accept(complete);mirrored.accept(partial)
let paused=mirrored.snapshot(at:t+2)
check(paused.details.count==1 && paused.knownTotal==100 && paused.conversationTotal==500 && paused.partial && paused.conversationPartial && paused.aggregateRate==nil,"partial duplicate pause")
partial.end=t+3;partial.lastAt=t+3;partial.phase = .finished
mirrored.accept(partial);mirrored.accept(complete)
let done=mirrored.snapshot(at:t+3)
check(done.knownTotal==100 && done.conversationTotal==500 && done.phaseLabel=="已完成" && done.aggregateRate==nil,"partial duplicate completion")

check(done.details.first?.text([.conversationTotal]).contains("≥500")==true,"detail marks incomplete cumulative")
var boundary=TokenUsageTracker(),boundaryBook=TokenBatchBook()
for bytes in [start(t,"boundary"),usage(t+1,1),row(t+2,"response_item",["type":"message","role":"user"])] {
    for line in bytes.split(separator:10) {
        for report in boundary.ingest(line,since:t-1,now:t+3,time:timeOf){boundaryBook.accept(report)}
    }
}
let invalid=boundaryBook.snapshot(at:t+2)
check(invalid.knownTotal==100 && invalid.conversationTotal==100 && invalid.aggregateRate==nil,"unknown user boundary cannot sustain speed")

let desktopFile=root.appendingPathComponent("rollout-desktop.jsonl")
let desktopMeta=row(t,"session_meta",["source":"vscode","originator":"Codex Desktop","thread_source":"agent_created_thread","id":"s","session_id":"s"])
let desktopStart=row(t,"event_msg",["type":"task_started","turn_id":"local","root_turn_id":"outer"])
let desktopContext=row(t+1,"turn_context",["turn_id":"local","root_turn_id":"outer","model":"m"])
let desktopDone=row(t+2,"event_msg",["type":"task_complete","turn_id":"local","root_turn_id":"outer"])
let desktopBytes=desktopMeta+desktopStart+desktopContext+desktopDone
try desktopBytes.write(to:desktopFile)
var desktopReader=MotionReader()
check(desktopReader.read(desktopFile,root:root,since:t-1,time:timeOf)==[.start("local"),.end("local",false)],"Desktop motion without metric consent")
check(readCompletion(desktopFile,root:root,since:t-1)?.id=="local","Desktop completion")
try (desktopMeta+desktopDone).write(to:desktopFile)
check(readCompletion(desktopFile,root:root,since:t-1)==nil,"unbound Desktop completion")
if failures>0 {exit(1)}
print("PASS observer missed appends, split and large rows, concurrent roots, pauses, completion and consent")
