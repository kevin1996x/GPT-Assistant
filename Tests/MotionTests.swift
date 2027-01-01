import Foundation

@main struct MotionTests {
 static func main() throws {
    guard CommandLine.arguments.count == 2 else {throw CocoaError(.fileReadNoSuchFile)}
    let url=URL(fileURLWithPath:CommandLine.arguments[1])
    let sheet=try Rhythm(url)
    var clock=MotionClock(sheet,greet:true)
    func row(_ t:Double,_ visible:Bool=true)->Int? {clock.frame(t,visible:visible)?.row}
    precondition(row(0,false)==nil && row(10)==nil && row(10.9)==nil && row(11)==3)
    precondition(row(13)==3 && row(13,false)==nil && row(40)==3 && row(44.849)==3 && row(44.851)==nil)
    precondition(row(60)==nil)
    clock=MotionClock(sheet,greet:false)
    precondition(row(0)==nil)
    clock.receive(.start("a"),at:1)
    precondition(row(1)==7 && row(9.33)==8 && row(11.22)==7)
    clock.receive(.ask("a"),at:12)
    precondition(row(12)==6 && clock.frame(18.62,visible:true)?.column==4 && row(30)==6)
    clock.receive(.reply("a"),at:31)
    precondition(row(31)==7)
    clock.receive(.end("a",false),at:32)
    precondition(row(32)==4 && row(36.719)==4 && row(36.721)==nil)
    clock.receive(.end("a",false),at:37)
    precondition(row(37)==nil)
    clock.receive(.start("b"),at:38)
    clock.receive(.end("b",true),at:39)
    precondition(row(39)==5 && row(44.789)==5 && row(44.791)==nil)
    clock.receive(.start("c"),at:45)
    clock.receive(.start("d"),at:46)
    clock.receive(.ask("c"),at:47)
    clock.receive(.end("d",false),at:48)
    precondition(row(48)==6)
    clock.receive(.cancel("c"),at:55)
    precondition(row(55)==nil)
    clock.receive(.start("e"),at:56)
    precondition(row(56)==7 && row(3700)==nil)
    var interrupted=MotionClock(sheet,greet:true)
    _=interrupted.frame(0,visible:true)
    precondition(interrupted.frame(1,visible:true)?.row==3)
    let greeted=interrupted.greeting
    interrupted.receive(.end("done",false),at:1.5)
    let remembers = !interrupted.greeting && !greeted
    var many=MotionClock(sheet,greet:false)
    for n in 0...130 {many.receive(.end(String(n),false),at:1)}
    many.receive(.end("0",false),at:100)
    let stale=many.frame(100,visible:true) != nil
    print("PASS visible greeting, full cycles, waiting hold, answer, overlap, cancellation, expiry")
    var r=MotionReader()
    func input(_ body:String,_ type:String="event_msg",_ t:Double=1)->[Signal] {
        let data=Data("{\"type\":\"\(type)\",\"payload\":{\(body)}}".utf8)
        return r.parse(data,stamp:t,since:0).map{[$0]} ?? []
    }
    let start=#""type":"task_started","turn_id":"t","root_turn_id":"t""#
    precondition(input(start,"event_msg",-1).isEmpty)
    precondition(input(#""type":"task_started","turn_id":"s","root_turn_id":"t""#).isEmpty)
    precondition(input(start)==[.start("t")])
    precondition(input(#""type":"function_call","name":"request_user_input_async","call_id":"q""#,"response_item")==[.ask("t")])
    precondition(input(#""type":"function_call_output","output":"accepted","call_id":"q""#,"response_item").isEmpty)
    _=input(#""type":"exec_approval_request","call_id":"perm""#)
    let premature = !input(#""type":"approval_response","call_id":"perm""#).isEmpty
    precondition(input(#""type":"message","role":"user","content":[{"text":"<send_user_message_question_reply>"}]"#,"response_item")==[.reply("t")])
    precondition(input(#""type":"item_completed","item":{"status":"failed"}"#).isEmpty)
    precondition(input(#""type":"task_complete","turn_id":"t","error":{"message":"test"}"#)==[.end("t",true)])
    precondition(input(#""type":"task_complete","turn_id":"x","root_turn_id":"t""#).isEmpty)
    precondition(input(#""type":"task_complete","turn_id":"v","error":null"#)==[.end("v",false)])
    precondition(input(#""type":"turn_aborted","turn_id":"z""#)==[.cancel("z")])
    let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer{try? FileManager.default.removeItem(at:file)}
    var tail=MotionReader()
    func rowBytes(_ name:String,_ stamp:Int)->Data{
        Data("{\"timestamp\":\"\(stamp)\",\"type\":\"event_msg\",\"payload\":{\"type\":\"\(name)\",\"turn_id\":\"q\"}}\n".utf8)
    }
    func read()->[Signal] {tail.read(file,since:2,time:{Double($0) ?? 0})}
    try rowBytes("task_started",1).write(to:file)
    precondition(read().isEmpty)
    let a=rowBytes("task_started",2), b=rowBytes("task_complete",3)
    try (a+b).write(to:file)
    let parsed=read()
    precondition(parsed==[.start("q"),.end("q",false)],"rewrite got \(parsed)")
    precondition(read().isEmpty)
    try (a+b+a.dropLast()).write(to:file)
    precondition(read().isEmpty)
    try (a+b+a).write(to:file)
    precondition(read()==[.start("q")])
    print("PASS replacement, incremental and split-line reads")
    precondition(remembers && !stale && !premature,"greet remembered=\(remembers) replayed=\(stale) premature=\(premature)")
    print("PASS first visible greeting recorded, no old results after 130 tasks, overlapping approvals")
    print("PASS main-only events, async answer, failure vs tool error, stale exclusion")
 }
}
