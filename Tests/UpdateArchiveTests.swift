import Foundation

private extension Data {
    mutating func word(_ n:UInt16){append(UInt8(n & 255));append(UInt8(n >> 8))}
    mutating func dword(_ n:UInt32){word(UInt16(n & 65535));word(UInt16(n >> 16))}
}
private struct Entry {
    let name:String
    var localName:String?=nil
    var mode:UInt16=0x81a4
    var flags:UInt16=0
    var extra=Data()
}
private func zip(_ entries:[Entry],hidden:Bool=false)->Data {
    var file=Data(),central=Data()
    for entry in entries {
        let name=Data(entry.name.utf8),localName=Data((entry.localName ?? entry.name).utf8),offset=UInt32(file.count)
        file.dword(0x04034b50);file.word(20);file.word(entry.flags);file.word(0);file.word(0);file.word(0)
        file.dword(0);file.dword(0);file.dword(0);file.word(UInt16(localName.count));file.word(UInt16(entry.extra.count));file+=localName;file+=entry.extra
        central.dword(0x02014b50);central.word(0x0314);central.word(20);central.word(entry.flags);central.word(0)
        central.word(0);central.word(0);central.dword(0);central.dword(0);central.dword(0)
        central.word(UInt16(name.count));central.word(UInt16(entry.extra.count));central.word(0);central.word(0);central.word(0)
        central.dword(UInt32(entry.mode)<<16);central.dword(offset);central+=name;central+=entry.extra
    }
    if hidden {file+=Data([0x50,0x4b,0x03,0x04])}
    let start=UInt32(file.count);file+=central
    file.dword(0x06054b50);file.word(0);file.word(0);file.word(UInt16(entries.count));file.word(UInt16(entries.count))
    file.dword(UInt32(central.count));file.dword(start);file.word(0)
    return file
}
@main struct Tests {
    static func main()throws {
        let fm=FileManager.default
        let root=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("gpt-zip-preflight-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false);defer{try? fm.removeItem(at:root)}
        let version=ReleaseVersion("1.3.0")!,prefix="GPT-Assistant-1.3.0/"
        let entries=[Entry(name:prefix+"RemielleUsage.app/Contents/Info.plist"),
                     Entry(name:prefix+"RemielleUsage.app/Contents/MacOS/RemielleUsage"),
                     Entry(name:prefix+"RemielleUsage.app/Contents/Helpers/GPTAssistantUpdateWorker"),
                     Entry(name:prefix+"scripts/install.sh")]
        let file=root.appendingPathComponent("archive.zip")
        func check(_ data:Data,_ valid:Bool,_ name:String)throws {
            try data.write(to:file)
            let accepted=(try? MacUpdateArchive.preflight(file,version:version)) != nil
            precondition(accepted==valid,name)
        }
        try check(zip(entries),true,"valid stored ZIP structure")
        for bad in ["../escape","/absolute",prefix+"../../escape",prefix+"a\\..\\escape",prefix+"a:stream","OTHER/file",
                    prefix+"name\nnewline",prefix+"scripts/../escape"] {
            try check(zip(entries+[Entry(name:bad)]),false,"unsafe path "+bad)
        }
        try check(zip(entries+[Entry(name:prefix+"a",mode:0xa1ff)]),false,"symlink")
        try check(zip(entries+[Entry(name:prefix+"Scripts/INSTALL.SH")]),false,"case-insensitive duplicate")
        try check(zip(entries+[Entry(name:prefix+"scripts")]),false,"file ancestor")
        try check(zip(entries+[Entry(name:prefix+"clean",localName:"../escape")]),false,"mismatched local header")
        try check(zip(entries+[Entry(name:prefix+"encrypted",flags:1)]),false,"encrypted data")
        try check(zip(entries+[Entry(name:prefix+"unicode",extra:Data([0x75,0x70,0,0]))]),false,"alternate unicode path")
        try check(zip(entries,hidden:true),false,"hidden/unreferenced local content")
        try check(zip(Array(entries.dropLast())),false,"missing installer")
        print("PASS ZIP local/central preflight: version root, paths, types, duplicate, encrypted, hidden entries")
        if CommandLine.arguments.count>1 {
            let actual=URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
            try MacUpdateArchive.preflight(actual,version:version)
            print("PASS actual public development ZIP preflight")
        }
    }
}
