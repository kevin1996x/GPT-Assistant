import AppKit
import Foundation

// Main-thread controller, created only for a real installed helper. This
// Release 1.3 checks versions and prepares signed downloads only. The
// installer is explicitly opened by the user under normal OS security.
final class UpdateController: @unchecked Sendable { // all mutable state is accessed on the main queue
    private let current:ReleaseVersion
    private let preferences:UserDefaults
    private let currentBuild:Int
    private var preparation:Task<Void,Never>?
    private var request:UpdateCheckRequest?
    private var timer:Timer?
    private var generation=0
    private var manualPending=false
    private var available:ReleaseVersion?
    private var failed=false
    init(current:ReleaseVersion,currentBuild:Int,preferences:UserDefaults = .standard){self.current=current;self.currentBuild=currentBuild;self.preferences=preferences}
    var statusTitle:String? {
        if preparation != nil{return "准备签名更新"}
        if request != nil{return "正在检查"}
        if failed{return "上次更新失败"}
        if let version=available{return "发现 v\(version)"}
        return nil
    }
    private var enabled:Bool {preferences.bool(forKey:UpdateCheckPolicy.enabledKey)}
    func resume() {
        timer?.invalidate();timer=nil
        guard enabled else{return}
        check(manual:false)
        let t=Timer(timeInterval:1800,repeats:true){[weak self] _ in self?.check(manual:false)}
        timer=t;RunLoop.main.add(t,forMode:.common)
    }
    func suspend(){
        timer?.invalidate();timer=nil
        generation+=1;request?.cancel();request=nil;manualPending=false;preparation?.cancel();preparation=nil
    }
    func toggleAutomatic(){
        if enabled {
            preferences.set(false,forKey:UpdateCheckPolicy.enabledKey)
            preparation?.cancel()
            timer?.invalidate();timer=nil
            if !manualPending {generation+=1;request?.cancel();request=nil}
            return
        }
        let alert=NSAlert()
        alert.messageText="启用自动检查更新？"
        alert.informativeText="每日最多一次连接 GitHub 官方项目，检查稳定版版本号。不发送会话、额度或账号数据。发现新版后，需手动验签下载并打开安装包。你可随时关闭。"
        alert.addButton(withTitle:"同意并启用");alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        preferences.set(true,forKey:UpdateCheckPolicy.enabledKey);resume()
    }
    func check(manual:Bool){
        let now=Date().timeIntervalSince1970
        if !manual && !UpdateCheckPolicy.shouldCheck(enabled:enabled,last:preferences.double(forKey:UpdateCheckPolicy.lastKey),now:now){return}
        if preparation != nil{return}
        if request != nil {if manual {manualPending=true};return}
        preferences.set(now,forKey:UpdateCheckPolicy.lastKey)
        manualPending=manual;failed=false
        let token=generation
        let next=UpdateCheckRequest();request=next
        next.start{[weak self] result in DispatchQueue.main.async {
            guard let self=self,self.generation==token else{return}
            self.request=nil
            let show=self.manualPending;self.manualPending=false
            switch result {
            case .success(let body):
                if let version=UpdateRelease.stable(body) {
                    self.available=version>self.current ? version:nil
                    self.failed=false
                } else {self.failed=true}
            case .failure:self.failed=true
            }
            if show {self.presentResult()}
        }}
    }
    private func presentResult(){
        let alert=NSAlert()
        if failed {
            alert.messageText="暂时无法检查更新"
            alert.informativeText="请稍后重试，或手动前往 GitHub 官方发布页。现有功能不受影响。"
        } else if let version=available {
            alert.messageText="发现新版本 v\(version)"
            #if arch(arm64)
            if UpdateManifest.pinnedKey.count==65 {
                alert.informativeText="当前版本 v\(current)。验签下载后打开 ZIP 并双击 install.command；保留设置和旧版备份。系统要求的安全确认仍需你完成。"
                alert.addButton(withTitle:"验签下载");alert.addButton(withTitle:"取消")
                if alert.runModal() == .alertFirstButtonReturn {download(version)}
                return
            }
            #endif
            alert.informativeText="当前版本 v\(current)。当前构建暂不可进行已验证下载，请前往官方发布页核对。"
        } else {
            alert.messageText="未发现更高稳定版"
            alert.informativeText="当前版本 v\(current)。"
            alert.addButton(withTitle:"好");alert.runModal();return
        }
        alert.addButton(withTitle:"打开官方发布页");alert.addButton(withTitle:"取消")
        if alert.runModal() == .alertFirstButtonReturn {NSWorkspace.shared.open(UpdateRelease.web)}
    }
    private func download(_ version:ReleaseVersion){
        #if arch(arm64)
        guard preparation==nil,UpdateManifest.pinnedKey.count==65 else{return}
        let current=self.current,build=currentBuild,home=FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath(),token=generation
        preparation=Task.detached{[weak self] in
            var stage:URL?,selected:URL?
            do {
                let folder=try MacUpdateJob.createStage(home:home);stage=folder
                let ready=try await UpdatePreparation.prepareOfficial(release:version,current:current,currentBuild:build,platform:.mac,stage:folder)
                try Task.checkCancellation()
                try MacUpdateTransaction.validateManualDownload(archive:ready,stage:folder,home:home,current:current,currentBuild:build,target:version,key:UpdateManifest.pinnedKey)
                try Task.checkCancellation()
                // Mark the archive as downloaded; do not clear quarantine or
                // start any installer/worker. Only a later explicit click opens ZIP.
                let quarantine="0081;"+String(Int(Date().timeIntervalSince1970),radix:16)+";RemiMate;"
                guard MacUpdateTransaction.process(URL(fileURLWithPath:"/usr/bin/xattr"),["-w","com.apple.quarantine",quarantine,ready.path],home)==0 else{throw UpdateError.invalidAsset}
                try Task.checkCancellation()
                selected=ready
            } catch {}
            if selected==nil,let stage {try? FileManager.default.removeItem(at:stage)}
            let result=selected,cleanup=stage
            DispatchQueue.main.async {
                guard let self=self,self.generation==token else{if let cleanup {try? FileManager.default.removeItem(at:cleanup)};return}
                self.preparation=nil
                guard let result else {
                    self.failed=true
                    let alert=NSAlert();alert.messageText="无法验证或下载更新包"
                    alert.informativeText="未安装任何文件。请稍后重试，或在官方发布页核对。"
                    alert.addButton(withTitle:"好");alert.runModal();return
                }
                let alert=NSAlert();alert.messageText="更新包已验签"
                alert.informativeText="已验证发布签名、SHA-256、Apple Silicon 应用及代码签名。打开 ZIP 后双击 install.command，保留设置并备份旧版；如系统提示请按正常安全确认。"
                alert.addButton(withTitle:"打开安装包");alert.addButton(withTitle:"在 Finder 查看")
                if alert.runModal() == .alertFirstButtonReturn {
                    if !NSWorkspace.shared.open(result) {NSWorkspace.shared.activateFileViewerSelecting([result])}
                } else {NSWorkspace.shared.activateFileViewerSelecting([result])}
            }
        }
        #endif
    }
}
