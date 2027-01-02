import Foundation
import CryptoKit

@main struct MacUpdateTransactionTests {
    static func main()throws {
        let fm=FileManager.default
        let root=fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("gpt-upgrade-fixture-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);defer{try? fm.removeItem(at:root)}
        let home=root.appendingPathComponent("home"),package=root.appendingPathComponent("GPT-Assistant-1.3.1")
        let installed=home.appendingPathComponent("Applications/RemielleUsage.app"),candidate=package.appendingPathComponent("RemielleUsage.app")
        func fixture(_ app:URL,_ version:String,_ build:String)throws {
            let bin=app.appendingPathComponent("Contents/MacOS");try fm.createDirectory(at:bin,withIntermediateDirectories:true)
            try Data("not a real executable".utf8).write(to:bin.appendingPathComponent("RemielleUsage"))
            let helpers=app.appendingPathComponent("Contents/Helpers");try fm.createDirectory(at:helpers,withIntermediateDirectories:true)
            try Data("not a real worker".utf8).write(to:helpers.appendingPathComponent("GPTAssistantUpdateWorker"))
            let info:[String:Any]=["CFBundleIdentifier":"local.remielle.usage","CFBundleExecutable":"RemielleUsage","CFBundleShortVersionString":version,"CFBundleVersion":build,"GPTAssistantDemo":false,"GPTAssistantPrivateLumen":false,"GPTAssistantPrivateAppIcon":false]
            try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0).write(to:app.appendingPathComponent("Contents/Info.plist"))
        }
        try fixture(installed,"1.3.0","28");try fixture(candidate,"1.3.1","29")
        let scripts=package.appendingPathComponent("scripts");try fm.createDirectory(at:scripts,withIntermediateDirectories:false)
        try Data("#!/bin/bash\n[[ \"$1\" == --update-from && \"$2\" == 1.3.0 && \"$3\" == 28 ]] || exit 42\n/usr/bin/touch \"$HOME/fixture-only-marker\"\n".utf8).write(to:scripts.appendingPathComponent("install.sh"))
        let old=ReleaseVersion("1.3.0")!,target=ReleaseVersion("1.3.1")!,stage=root.appendingPathComponent("stage"),verified=stage.appendingPathComponent("verified")
        try fm.createDirectory(at:verified,withIntermediateDirectories:true)
        let archive=verified.appendingPathComponent(UpdatePlatform.mac.filename(target))
        precondition(MacUpdateTransaction.process(URL(fileURLWithPath:"/usr/bin/ditto"),["-c","-k","--keepParent",package.path,archive.path],home)==0)
        let bytes=try Data(contentsOf:archive),sha=SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
        let document:[String:Any]=["schema":1,"repository":UpdateRelease.repository,"version":target.description,"build":29,"assets":[["platform":UpdatePlatform.mac.rawValue,"filename":archive.lastPathComponent,"bytes":bytes.count,"sha256":sha]]]
        let manifest=try JSONSerialization.data(withJSONObject:document,options:[.sortedKeys])
        let key=P256.Signing.PrivateKey(),proof=try key.signature(for:manifest).derRepresentation
        try manifest.write(to:verified.appendingPathComponent("update-manifest.json"))
        let signature=verified.appendingPathComponent("update-manifest.sig");try proof.write(to:signature)
        let marker=home.appendingPathComponent("fixture-only-marker")
        var installs=0,gatekeeper=0,forceFailure=false,wrongArchitecture=false
        let runner:MacUpdateTransaction.Runner={exe,args,fixtureHome in
            precondition(fixtureHome==home)
            if exe.path=="/usr/bin/lipo" && wrongArchitecture {return 1}
            if exe.path=="/usr/sbin/spctl" {gatekeeper+=1}
            if ["/usr/bin/codesign","/usr/bin/lipo","/usr/sbin/spctl"].contains(exe.path) {return 0} // synthetic app only; real codesign separately verified on dev bundle
            if exe.path=="/bin/bash" {installs+=1;if forceFailure{return 1}}
            return MacUpdateTransaction.process(exe,args,fixtureHome)
        }
        func run()throws {try MacUpdateTransaction.execute(stage:stage,home:home,current:old,currentBuild:28,target:target,key:key.publicKey.x963Representation,runner:runner)}
        func manual()throws {try MacUpdateTransaction.validateManualDownload(archive:archive,stage:stage,home:home,current:old,currentBuild:28,target:target,key:key.publicKey.x963Representation,runner:runner)}
        try Data([1,2,3]).write(to:signature)
        do{try run();fatalError("bad signature executed")}catch{}
        do{try manual();fatalError("bad signature manually exposed")}catch{}
        precondition(installs==0 && !fm.fileExists(atPath:marker.path))
        try proof.write(to:signature)
        var broken=bytes;broken[0]^=1;try broken.write(to:archive)
        do{try run();fatalError("bad hash executed")}catch{}
        do{try manual();fatalError("bad hash manually exposed")}catch{}
        precondition(installs==0)
        try bytes.write(to:archive)
        wrongArchitecture=true;do{try manual();fatalError("wrong architecture manually exposed")}catch{}
        wrongArchitecture=false
        try manual();precondition(installs==0 && gatekeeper==0 && !fm.fileExists(atPath:marker.path))
        let manualRemaining=try fm.contentsOfDirectory(atPath:stage.path);precondition(manualRemaining==["verified"])
        try run();precondition(installs==1 && fm.fileExists(atPath:marker.path))
        forceFailure=true;do{try run();fatalError("installer failure ignored")}catch{}
        precondition(installs==2)
        let remaining=try fm.contentsOfDirectory(atPath:stage.path);precondition(remaining==["verified"])
        print("PASS signed Mac transaction and manual download: ephemeral key, actual ditto, synthetic HOME, wrong architecture rejected, manual never launches installer/Gatekeeper, worker failure/cleanup")
    }
}
