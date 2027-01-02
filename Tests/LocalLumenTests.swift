import Foundation
@main struct Tests {
    static func main() throws {
        let fm=FileManager.default
        let fixture=URL(fileURLWithPath:CommandLine.arguments[1])
        let root=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("gpt-lumen-test-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer{try? fm.removeItem(at:root)}
        let dest=root.appendingPathComponent("Library/Application Support/GPT Assistant/Local Artwork/lumen.png")
        try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
        precondition(LocalLumen.load(home:root)==nil)
        try fm.copyItem(at:fixture.appendingPathComponent("lumen.png"),to:dest)
        let original=LocalLumen.load(home:root)
        precondition(original?.size.width==64 && original?.size.height==64)
        try fm.removeItem(at:dest)
        try fm.createSymbolicLink(at:dest,withDestinationURL:fixture.appendingPathComponent("lumen.png"))
        precondition(LocalLumen.load(home:root)==nil)
        try fm.removeItem(at:dest)
        try fm.copyItem(at:fixture.appendingPathComponent("remielle/atlas.png"),to:dest)
        precondition(LocalLumen.load(home:root)==nil)
        try fm.removeItem(at:dest)
        try Data("not PNG".utf8).write(to:dest)
        precondition(LocalLumen.load(home:root)==nil)
        print("PASS local artwork only: bounded PNG, no symbolic links, no invalid image")
    }
}
