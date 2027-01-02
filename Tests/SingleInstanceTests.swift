import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct SingleInstanceTests {
    static func main() throws {
        let args=CommandLine.arguments
        if args.count==3 && args[1]=="--race" {
            _=FileHandle.standardInput.readData(ofLength:1)
            switch HelperInstanceLock.acquire(home:URL(fileURLWithPath:args[2])) {
            case .acquired(let lock):
                FileHandle.standardOutput.write(Data("A".utf8))
                // Hold the descriptor until killed or the race parent signals.
                withExtendedLifetime(lock){_=FileHandle.standardInput.readData(ofLength:1)}
                exit(0)
            case .occupied:
                FileHandle.standardOutput.write(Data("B".utf8));exit(3)
            case .unsafe:
                FileHandle.standardOutput.write(Data("U".utf8));exit(4)
            }
        }
        let root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("remimate-instance-fixture-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:root)}
        func home(_ name:String)->URL {
            let path=root.appendingPathComponent(name,isDirectory:true)
            try! FileManager.default.createDirectory(at:path,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            return path
        }
        func runtime(_ home:URL)->URL {home.appendingPathComponent("Library/Application Support/GPT Assistant/Runtime",isDirectory:true)}
        func acquire(_ home:URL)->Bool {
            if case .acquired(let held)=HelperInstanceLock.acquire(home:home){withExtendedLifetime(held){};return true}
            return false
        }
        func unsafe(_ home:URL)->Bool {if case .unsafe=HelperInstanceLock.acquire(home:home){return true};return false}
        let race=home("race")
        func launch(_ target:URL=race)->(Process,Pipe,Pipe) {
            let process=Process(),input=Pipe(),output=Pipe()
            process.executableURL=URL(fileURLWithPath:args[0]).standardizedFileURL
            process.arguments=["--race",target.path];process.standardInput=input;process.standardOutput=output
            try! process.run();return(process,input,output)
        }
        let first=launch(),second=launch()
        defer {
            for (process,input,_) in [first,second] {
                try? input.fileHandleForWriting.close()
                if process.isRunning {process.terminate();process.waitUntilExit()}
            }
        }
        first.1.fileHandleForWriting.write(Data([1]));second.1.fileHandleForWriting.write(Data([1]))
        let a=String(data:first.2.fileHandleForReading.readData(ofLength:1),encoding:.utf8)
        let b=String(data:second.2.fileHandleForReading.readData(ofLength:1),encoding:.utf8)
        precondition((a=="A" && b=="B") || (a=="B" && b=="A"),"exactly one separate process wins")
        let winner=a=="A" ? first:second,loser=a=="A" ? second:first
        loser.0.waitUntilExit();precondition(loser.0.terminationStatus==3)
        if case .occupied=HelperInstanceLock.acquire(home:race) {}else{fatalError("active process lock not enforced")}
        precondition(kill(winner.0.processIdentifier,SIGKILL)==0)
        winner.0.waitUntilExit()
        precondition(acquire(race),"process death automatically releases the lock")
        for trial in 0..<12 {
            let target=home("contention-\(trial)")
            let left=launch(target),right=launch(target)
            left.1.fileHandleForWriting.write(Data([1]));right.1.fileHandleForWriting.write(Data([1]))
            let l=String(data:left.2.fileHandleForReading.readData(ofLength:1),encoding:.utf8)
            let r=String(data:right.2.fileHandleForReading.readData(ofLength:1),encoding:.utf8)
            // Release the winner only after both outcomes have arrived.
            for (process,input,_) in [left,right] {
                try? input.fileHandleForWriting.close()
                process.waitUntilExit()
            }
            precondition((l=="A" && r=="B") || (l=="B" && r=="A"),"fresh inode creation race \(trial)")
            precondition(acquire(target))
        }
        let locked=runtime(race).appendingPathComponent("helper-instance.lock")
        precondition(FileManager.default.fileExists(atPath:locked.path),"do not unlink inode on release")
        try FileManager.default.setAttributes([.posixPermissions:0o644],ofItemAtPath:locked.path)
        precondition(unsafe(race),"nonprivate lock file is rejected")
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:locked.path)
        let outside=root.appendingPathComponent("outside")
        try Data("untouched".utf8).write(to:outside)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:outside.path)
        try FileManager.default.removeItem(at:locked)
        try FileManager.default.createSymbolicLink(at:locked,withDestinationURL:outside)
        precondition(unsafe(race),"symbolic lock not traversed")
        precondition(try! Data(contentsOf:outside)==Data("untouched".utf8))
        try FileManager.default.removeItem(at:locked)
        try FileManager.default.linkItem(at:outside,to:locked)
        precondition(unsafe(race),"hard-linked lock not used")
        try FileManager.default.removeItem(at:locked)
        try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:runtime(race).path)
        precondition(unsafe(race),"Runtime directory must be private")
        try FileManager.default.removeItem(at:runtime(race))
        try FileManager.default.createSymbolicLink(at:runtime(race),withDestinationURL:root)
        precondition(unsafe(race),"Runtime symlink not traversed")
        let other=home("other")
        try FileManager.default.createSymbolicLink(at:other.appendingPathComponent("Library"),withDestinationURL:root)
        precondition(unsafe(other),"parent symlink not traversed")
        print("PASS independent process race, SIGKILL release, inode stability, permissions, symlinks and hard links")
    }
}
