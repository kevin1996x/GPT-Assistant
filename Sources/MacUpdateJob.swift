import Foundation

enum MacUpdateJob {
    static let supportPath="Library/Application Support/GPT Assistant/Updates"
    static func root(home:URL)->URL {home.appendingPathComponent(supportPath,isDirectory:true)}
    static func createStage(home:URL)throws->URL {
        guard UpdateManifest.pinnedKey.count==65 else{throw UpdateError.invalidAsset}
        let fm=FileManager.default
        let base=root(home:home)
        var dir=home
        for component in ["Library","Application Support","GPT Assistant","Updates"] {
            dir.appendPathComponent(component,isDirectory:true)
            if !fm.fileExists(atPath:dir.path) {
                try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            }
            let attrs=try fm.attributesOfItem(atPath:dir.path)
            guard dir.resolvingSymlinksInPath().path==dir.path,
                  (attrs[.ownerAccountID] as? NSNumber)?.uint32Value==getuid(),
                  ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 511) & 0o022 == 0 else{throw UpdateError.invalidAsset}
        }
        let stage=base.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return stage
    }
    static func validate(_ stage:URL,home:URL)throws->String {
        let fm=FileManager.default
        guard UUID(uuidString:stage.lastPathComponent)?.uuidString==stage.lastPathComponent,
              stage.deletingLastPathComponent().path==root(home:home).path,
              stage.resolvingSymlinksInPath().path==stage.path else{throw UpdateError.invalidAsset}
        let attrs=try fm.attributesOfItem(atPath:stage.path)
        guard (attrs[.ownerAccountID] as? NSNumber)?.uint32Value==getuid(),
              (attrs[.posixPermissions] as? NSNumber)?.intValue==0o700 else{throw UpdateError.invalidAsset}
        return "local.remielle.usage.update."+stage.lastPathComponent
    }
    static func launch(stage:URL,home:URL,app:URL,current:ReleaseVersion,currentBuild:Int,target:ReleaseVersion)throws {
        guard UpdateManifest.pinnedKey.count==65,app.path==home.appendingPathComponent("Applications/RemielleUsage.app").path else{throw UpdateError.invalidAsset}
        let label=try validate(stage,home:home),fm=FileManager.default
        let lock=root(home:home).appendingPathComponent(".lock",isDirectory:true)
        try fm.createDirectory(at:lock,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        var armed=false
        defer{if !armed {try? fm.removeItem(at:lock)}}
        try Data(stage.lastPathComponent.utf8).write(to:lock.appendingPathComponent("owner"),options:.atomic)
        guard MacUpdateTransaction.process(URL(fileURLWithPath:"/usr/bin/codesign"),["--verify","--deep","--strict",app.path],home)==0 else{throw UpdateError.invalidAsset}
        let original=app.appendingPathComponent("Contents/Helpers/GPTAssistantUpdateWorker")
        let worker=stage.appendingPathComponent("GPTAssistantUpdateWorker")
        guard original.resolvingSymlinksInPath().path==original.path else{throw UpdateError.invalidAsset}
        try fm.copyItem(at:original,to:worker)
        guard MacUpdateTransaction.process(URL(fileURLWithPath:"/usr/bin/codesign"),["--verify","--strict",worker.path],home)==0 else{throw UpdateError.invalidAsset}
        let plist=stage.appendingPathComponent("worker.plist")
        let rule:[String:Any]=["Label":label,"ProgramArguments":[worker.path,stage.path,current.description,String(currentBuild),target.description],
            "RunAtLoad":true,"StandardOutPath":stage.appendingPathComponent("worker.stdout").path,
            "StandardErrorPath":stage.appendingPathComponent("worker.stderr").path,"LimitLoadToSessionType":"Aqua"]
        try PropertyListSerialization.data(fromPropertyList:rule,format:.xml,options:0).write(to:plist,options:.atomic)
        try Task.checkCancellation()
        guard MacUpdateTransaction.process(URL(fileURLWithPath:"/bin/launchctl"),["bootstrap","gui/\(getuid())",plist.path],home)==0 else {
            _=MacUpdateTransaction.process(URL(fileURLWithPath:"/bin/launchctl"),["bootout","gui/\(getuid())/"+label],home)
            throw UpdateError.invalidResponse
        }
        armed=true
    }
}
