import Foundation
import Darwin
@main struct SessionSafetyTests {
    static func main() throws {
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("session-safety-"+UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        defer {try? fm.removeItem(at:dir)}
        let sessions=dir.appendingPathComponent("sessions")
        try fm.createDirectory(at:sessions,withIntermediateDirectories:false)
        let valid=sessions.appendingPathComponent("rollout-safe.jsonl")
        try Data("fixture".utf8).write(to:valid)
        guard let handle=SessionFile.open(valid,root:sessions) else{fatalError("valid fixture refused")}
        let contents=try handle.read(upToCount:7)
        precondition(contents==Data("fixture".utf8));try handle.close()
        let outside=dir.appendingPathComponent("rollout-outside.jsonl")
        try Data("private fixture".utf8).write(to:outside)
        precondition(SessionFile.open(outside,root:sessions)==nil)
        let symlink=sessions.appendingPathComponent("rollout-link.jsonl")
        try fm.createSymbolicLink(at:symlink,withDestinationURL:outside)
        precondition(SessionFile.open(symlink,root:sessions)==nil)
        let alias=sessions.appendingPathComponent("alias")
        try fm.createSymbolicLink(at:alias,withDestinationURL:dir)
        precondition(SessionFile.open(alias.appendingPathComponent(outside.lastPathComponent),root:sessions)==nil)
        let fifo=sessions.appendingPathComponent("rollout-fifo.jsonl")
        precondition(mkfifo(fifo.path,0o600)==0)
        precondition(SessionFile.open(fifo,root:sessions)==nil)
        let hard=sessions.appendingPathComponent("rollout-hard.jsonl")
        try fm.linkItem(at:outside,to:hard)
        precondition(SessionFile.open(hard,root:sessions)==nil)
        print("PASS regular owner fixture, outside path, file/directory symlink, FIFO, hardlink")
    }
}
