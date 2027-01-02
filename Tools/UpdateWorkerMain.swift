import Foundation

@main struct UpdateWorkerMain {
    static func main() {
        // Never permit a runtime trust-anchor override or execute unsigned input.
        guard UpdateManifest.pinnedKey.count==65 else{fputs("No production update key.\n",stderr);exit(2)}
        let args=CommandLine.arguments,home=FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        guard args.count==5,let current=ReleaseVersion(args[2]),let build=Int(args[3]),let target=ReleaseVersion(args[4]),target>current else{exit(2)}
        let stage=URL(fileURLWithPath:args[1],isDirectory:true),lock=MacUpdateJob.root(home:home).appendingPathComponent(".lock")
        guard let label=try? MacUpdateJob.validate(stage,home:home),
              let owner=try? MacUpdateTransaction.safeFile(lock.appendingPathComponent("owner"),max:64),
              String(data:owner,encoding:.utf8)==stage.lastPathComponent else{exit(2)}
        let fm=FileManager.default
        var code:Int32=1
        do {
            try MacUpdateTransaction.execute(stage:stage,home:home,current:current,currentBuild:build,target:target,key:UpdateManifest.pinnedKey)
            code=0
        } catch {fputs("Authenticated update transaction failed: \(error)\n",stderr)}
        try? Data((code==0 ? "success":"failure").utf8).write(to:stage.appendingPathComponent("result"),options:.atomic)
        // Keep transaction logs/result for diagnosing failure; do not retain a
        // large authenticated download after the transaction has ended.
        try? fm.removeItem(at:stage.appendingPathComponent("verified"))
        try? fm.removeItem(at:lock)
        _=MacUpdateTransaction.process(URL(fileURLWithPath:"/bin/launchctl"),["bootout","gui/\(getuid())/"+label],home)
        exit(code)
    }
}
