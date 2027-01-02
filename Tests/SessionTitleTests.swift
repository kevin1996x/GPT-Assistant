import Foundation

@main struct SessionTitleTests {
    static func main() throws {
        func row(_ id:String,_ title:String,_ when:String)->String {
            let data=try! JSONSerialization.data(withJSONObject:["id":id,"thread_name":title,"updated_at":when,"content":"IGNORE"])
            return String(decoding:data,as:UTF8.self)
        }
        let rows=[row("a","旧标题","2027-01-02T01:00:00Z"),
                  row("a","修订后的标题 👩‍💻","2027-01-02T01:00:01.001Z"),
                  row("a","旧记录不可覆盖","2027-01-02T00:59:00Z"),
                  row("b","重复标题","2027-01-02T02:00:00Z"),
                  row("c","重复标题","2027-01-02T02:00:00Z"),
                  row("bad","不合法日期","not-time"),
                  row("empty"," \t\n ","2027-01-02T02:00:00Z"),
                  row("unsafe","讨论\u{202E}标题\n第二行","2027-01-02T02:00:00Z"),
                  row("long",String(repeating:"长👩‍💻",count:260),"2027-01-02T02:00:00Z"),
                  row("unrelated","其他会话不可获取","2027-01-02T02:00:00Z")]
        let data=Data((rows.joined(separator:"\n")+"\n").utf8)
        let needed:Set<String>=["a","b","c","bad","empty","unsafe","long","missing"]
        let titles=SessionTitleIndex.parse(data,requested:needed,cancelled:{false})
        precondition(titles["a"]=="修订后的标题 👩‍💻" && titles["b"]=="重复标题" && titles["c"]==titles["b"])
        precondition(titles["bad"]==nil && titles["empty"]==nil && titles["missing"]==nil && titles["unrelated"]==nil)
        precondition(titles["unsafe"]=="讨论标题 第二行")
        precondition(titles["long"]!.utf8.count<=512 && titles["long"]!.count<=256 && titles["long"]!.hasSuffix("…"))
        precondition(SessionTitleIndex.parse(data,requested:[],cancelled:{false}).isEmpty)
        precondition(SessionTitleIndex.parse(data,requested:needed,cancelled:{true}).isEmpty)
        precondition(SessionTitleIndex.parse(Data(count:1_048_577),requested:needed,cancelled:{false}).isEmpty)
        let tmp=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("title-fixture-"+UUID().uuidString,isDirectory:true)
        defer{try? FileManager.default.removeItem(at:tmp)}
        let codex=tmp.appendingPathComponent(".codex",isDirectory:true),sessions=codex.appendingPathComponent("sessions",isDirectory:true)
        try FileManager.default.createDirectory(at:sessions,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let index=codex.appendingPathComponent("session_index.jsonl")
        precondition(SessionTitleIndex.read(sessionsRoot:sessions,requested:needed,authorized:true,cancelled:{false}).isEmpty)
        try data.write(to:index)
        precondition(SessionTitleIndex.read(sessionsRoot:sessions,requested:needed,authorized:true,cancelled:{false})==titles)
        precondition(SessionTitleIndex.read(sessionsRoot:sessions,requested:needed,authorized:false,cancelled:{false}).isEmpty)
        precondition(SessionTitleIndex.read(sessionsRoot:sessions,requested:needed,authorized:true,cancelled:{true}).isEmpty)
        let outside=tmp.appendingPathComponent("outside.jsonl");try data.write(to:outside);try FileManager.default.removeItem(at:index)
        try FileManager.default.createSymbolicLink(at:index,withDestinationURL:outside)
        precondition(SessionTitleIndex.read(sessionsRoot:sessions,requested:needed,authorized:true,cancelled:{false}).isEmpty)
        try FileManager.default.removeItem(at:index);try FileManager.default.linkItem(at:outside,to:index)
        precondition(SessionTitleIndex.read(sessionsRoot:sessions,requested:needed,authorized:true,cancelled:{false}).isEmpty)
        try FileManager.default.removeItem(at:index)
        // A symlinked sessions directory cannot be used to authorize a sibling index.
        try data.write(to:index)
        try FileManager.default.removeItem(at:sessions)
        let redirectedSessions=tmp.appendingPathComponent("redirected-sessions",isDirectory:true)
        try FileManager.default.createDirectory(at:redirectedSessions,withIntermediateDirectories:false)
        try FileManager.default.createSymbolicLink(at:sessions,withDestinationURL:redirectedSessions)
        precondition(SessionTitleIndex.read(sessionsRoot:sessions,requested:needed,authorized:true,cancelled:{false}).isEmpty)
        try FileManager.default.removeItem(at:index)
        try FileManager.default.removeItem(at:sessions);try FileManager.default.removeItem(at:codex)
        let externalDir=tmp.appendingPathComponent("redirect",isDirectory:true)
        try FileManager.default.createDirectory(at:externalDir.appendingPathComponent("sessions"),withIntermediateDirectories:true)
        try data.write(to:externalDir.appendingPathComponent("session_index.jsonl"))
        try FileManager.default.createSymbolicLink(at:codex,withDestinationURL:externalDir)
        precondition(SessionTitleIndex.read(sessionsRoot:sessions,requested:needed,authorized:true,cancelled:{false}).isEmpty)
        print("PASS title index exact IDs, duplicate timestamps, long/emoji/CJK, unknown/cancelled, absent and path/symlink/hardlink rejection")
    }
}
