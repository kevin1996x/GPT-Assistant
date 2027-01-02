import Foundation

/// Does not launch the current application; only an independently authenticated
/// release installer may perform replacement, backup, launchd and rollback.
enum MacUpdateTransaction {
    typealias Runner=(URL,[String],URL)->Int32
    static func process(_ executable:URL,_ arguments:[String],_ home:URL)->Int32 {
        let p=Process();p.executableURL=executable;p.arguments=arguments
        p.environment=["HOME":home.path,"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LANG":"en_US.UTF-8"]
        do {try p.run();p.waitUntilExit();return p.terminationStatus} catch{return 127}
    }
    static func safeFile(_ url:URL,max:Int)throws->Data {
        let i=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard i.isRegularFile==true,i.isSymbolicLink != true,(1...max).contains(i.fileSize ?? 0),
              url.standardizedFileURL.path==url.resolvingSymlinksInPath().path else{throw UpdateError.invalidAsset}
        let data=try Data(contentsOf:url)
        guard data.count<=max else{throw UpdateError.invalidAsset}
        return data
    }
    static func info(_ app:URL)throws->[String:Any] {
        let raw=try safeFile(app.appendingPathComponent("Contents/Info.plist"),max:65536)
        guard let info=try PropertyListSerialization.propertyList(from:raw,format:nil) as? [String:Any],
              info["CFBundleIdentifier"] as? String=="local.remielle.usage",
              info["CFBundleExecutable"] as? String=="RemielleUsage",
              info["GPTAssistantDemo"] as? Bool==false else{throw UpdateError.invalidAsset}
        return info
    }
    private static func validateArchiveContents(_ archive:URL,out:URL,home:URL,target:ReleaseVersion,build:Int,
                                                requireGatekeeper:Bool,runner:Runner)throws->URL {
        let fm=FileManager.default
        try MacUpdateArchive.preflight(archive,version:target)
        guard runner(URL(fileURLWithPath:"/usr/bin/ditto"),["-x","-k",archive.path,out.path],home)==0 else{throw UpdateError.invalidAsset}
        var error=false,total=0,count=0
        guard let contents=fm.enumerator(at:out,includingPropertiesForKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey],errorHandler:{_,_ in error=true;return false}) else{throw UpdateError.invalidAsset}
        for case let file as URL in contents {
            let i=try file.resourceValues(forKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey])
            guard i.isSymbolicLink != true,(i.isRegularFile==true || i.isDirectory==true),
                  file.resolvingSymlinksInPath().path.hasPrefix(out.path+"/") else{throw UpdateError.invalidAsset}
            if i.isRegularFile==true {
                let attrs=try fm.attributesOfItem(atPath:file.path)
                guard (attrs[.referenceCount] as? NSNumber)?.intValue==1 else{throw UpdateError.invalidAsset}
                total+=i.fileSize ?? 0
            }
            count+=1;guard count<=10000,total<=2*1024*1024*1024 else{throw UpdateError.invalidAsset}
        }
        guard !error else{throw UpdateError.invalidAsset}
        let package=out.appendingPathComponent("GPT-Assistant-\(target)"),app=package.appendingPathComponent("RemielleUsage.app")
        let metadata=try info(app)
        guard metadata["CFBundleShortVersionString"] as? String==target.description,
              metadata["CFBundleVersion"] as? String==String(build),
              metadata["GPTAssistantPrivateLumen"] as? Bool==false,
              metadata["GPTAssistantPrivateAppIcon"] as? Bool==false,
              metadata["CFBundleIconFile"]==nil,metadata["CFBundleIconName"]==nil,
              !fm.fileExists(atPath:app.appendingPathComponent("Contents/Resources/Remielle-AppIcon.icns").path),
              runner(URL(fileURLWithPath:"/usr/bin/codesign"),["--verify","--deep","--strict",app.path],home)==0,
              runner(URL(fileURLWithPath:"/usr/bin/codesign"),["--verify","--strict",app.appendingPathComponent("Contents/Helpers/GPTAssistantUpdateWorker").path],home)==0,
              runner(URL(fileURLWithPath:"/usr/bin/lipo"),["-verify_arch","arm64",app.appendingPathComponent("Contents/MacOS/RemielleUsage").path],home)==0,
              runner(URL(fileURLWithPath:"/usr/bin/lipo"),["-verify_arch","arm64",app.appendingPathComponent("Contents/Helpers/GPTAssistantUpdateWorker").path],home)==0 else{throw UpdateError.invalidAsset}
        if requireGatekeeper {
            guard runner(URL(fileURLWithPath:"/usr/sbin/spctl"),["--assess","--type","execute",app.path],home)==0 else{throw UpdateError.invalidAsset}
        }
        _=try safeFile(package.appendingPathComponent("scripts/install.sh"),max:1024*1024)
        return package

    }

    static func validateManualDownload(archive:URL,stage:URL,home:URL,current:ReleaseVersion,currentBuild:Int,target:ReleaseVersion,
                                       key:Data,runner:Runner=process)throws {
        guard key.count==65,stage.standardizedFileURL.path==stage.resolvingSymlinksInPath().path else{throw UpdateError.invalidAsset}
        let fm=FileManager.default,verified=stage.appendingPathComponent("verified")
        let manifest=try safeFile(verified.appendingPathComponent("update-manifest.json"),max:65536)
        let signature=try safeFile(verified.appendingPathComponent("update-manifest.sig"),max:144)
        guard let asset=UpdateManifest.verify(manifest,signature:signature,key:key,release:target,current:current,currentBuild:currentBuild,platform:.mac),
              archive.standardizedFileURL.path==verified.appendingPathComponent(asset.filename).standardizedFileURL.path else{throw UpdateError.invalidAsset}
        let work=stage.appendingPathComponent("manual-check-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:work,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);defer{try? fm.removeItem(at:work)}
        let copy=work.appendingPathComponent("validated",isDirectory:true),out=work.appendingPathComponent("extracted",isDirectory:true)
        for dir in [copy,out] {try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}
        let exact=try asset.verifiedCopy(from:archive,into:copy)
        _=try validateArchiveContents(exact,out:out,home:home,target:target,build:asset.build,requireGatekeeper:false,runner:runner)
        // No installer execution and no change to macOS security policy.
    }
    static func execute(stage:URL,home:URL,current:ReleaseVersion,currentBuild:Int,target:ReleaseVersion,key:Data,
                        runner:Runner=process)throws {
        guard key.count==65,stage.standardizedFileURL.path==stage.resolvingSymlinksInPath().path else{throw UpdateError.invalidAsset}
        let fm=FileManager.default,verified=stage.appendingPathComponent("verified")
        let manifest=try safeFile(verified.appendingPathComponent("update-manifest.json"),max:65536)
        let signature=try safeFile(verified.appendingPathComponent("update-manifest.sig"),max:144)
        guard let asset=UpdateManifest.verify(manifest,signature:signature,key:key,release:target,current:current,currentBuild:currentBuild,platform:.mac) else{throw UpdateError.invalidAsset}
        let work=stage.appendingPathComponent("transaction-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:work,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);defer{try? fm.removeItem(at:work)}
        let copy=work.appendingPathComponent("validated",isDirectory:true),out=work.appendingPathComponent("extracted",isDirectory:true)
        for dir in [copy,out] {try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])}
        let archive=try asset.verifiedCopy(from:verified.appendingPathComponent(asset.filename),into:copy)
        let package=try validateArchiveContents(archive,out:out,home:home,target:target,build:asset.build,requireGatekeeper:true,runner:runner)
        let installed=home.appendingPathComponent("Applications/RemielleUsage.app")
        let old=try info(installed)
        guard old["CFBundleShortVersionString"] as? String==current.description,
              old["CFBundleVersion"] as? String==String(currentBuild),
              runner(URL(fileURLWithPath:"/usr/bin/codesign"),["--verify","--deep","--strict",installed.path],home)==0 else{throw UpdateError.invalidAsset}
        let installer=package.appendingPathComponent("scripts/install.sh")
        _=try safeFile(installer,max:1024*1024)
        guard runner(URL(fileURLWithPath:"/bin/bash"),[installer.path,"--update-from",current.description,String(currentBuild)],home)==0 else{throw UpdateError.invalidResponse}
    }
}
