import AppKit
import CoreServices
import Foundation

// Parse quota/lifecycle fields from bounded local session records; the raw records may contain conversation text. No conversation text is retained or uploaded.
struct WindowQuota: Decodable {
    let used_percent: Double?
    let window_minutes: Int?
    let resets_at: Double?
    func valid(at now: Double) -> Bool {
        guard let p = used_percent, p.isFinite, p >= 0 else { return false }
        return (resets_at ?? .infinity) > now
    }
    func estimated(at now:Double)->Bool {
        guard let t=resets_at,t.isFinite,t>0 else{return false}
        return t<=now
    }
    func remaining(at now:Double)->Int? {
        if estimated(at:now) {return 100}
        guard valid(at:now),let value=used_percent else{return nil}
        return 100-Int(min(100,value).rounded())
    }
    func balanceLabel(at now:Double,delayed:Bool)->String {
        if estimated(at:now) {
            if delayed {return "余量待确认"}
            if now-(resets_at ?? 0)>120 {return "正在同步"}
            return "预计剩余 100%"
        }
        if let value=remaining(at:now) {return "剩余 \(value)%"}
        return "本次未返回用量"
    }
    var label: String {
        switch window_minutes {
        case 300: return "5 小时"
        case 10080: return "7 天"
        case let m? where m > 0: return m % 60 == 0 ? "\(m/60) 小时" : "\(m) 分钟"
        default: return "额度"
        }
    }
    func resetTime(at now:Double)->String {
        guard let stamp=resets_at,stamp.isFinite else{return ""}
        let fmt=DateFormatter()
        fmt.locale=Locale(identifier:"zh_CN")
        let date=Date(timeIntervalSince1970:stamp)
        let today=Calendar.current.isDate(date,inSameDayAs:Date(timeIntervalSince1970:now))
        fmt.dateFormat=today ? "'今天' HH:mm" : "M月d日 HH:mm"
        return fmt.string(from:date)
    }
    func countdown(at now:Double)->String {
        guard let stamp=resets_at,stamp.isFinite else{return "下次重置时间待定"}
        let seconds=stamp-now
        guard seconds>0 else{return "已重置"}
        if seconds<60 {return "\(Int(ceil(seconds)))秒后重置"}
        guard let total=Int(exactly:(seconds/60).rounded()) else{return "下次重置时间待定"}
        let days=total/1440,hours=total/60%24,minutes=total%60
        var parts=[String]()
        if days>0 {parts.append("\(days)天")}
        if hours>0 {parts.append("\(hours)小时")}
        if minutes>0 {parts.append("\(minutes)"+(parts.isEmpty ? "分钟":"分"))}
        return parts.joined()+"后重置"
    }
}
struct Limits: Decodable {
    let limit_id, plan_type: String?
    let primary, secondary: WindowQuota?
}
func usageTitle(_ planType:String?)->String {
    guard let plan=planType?.trimmingCharacters(in:.whitespacesAndNewlines),
          !plan.isEmpty,plan.lowercased() != "unknown" else{return "套餐未知"}
    if plan.lowercased()=="plus" {return "Plus套餐"}
    return plan.replacingOccurrences(of:"_",with:" ").capitalized
}
struct Event: Decodable {
    struct Body: Decodable {
        let type: String
        let turn_id, root_turn_id: String?
        let started_at, completed_at: Double?
        let rate_limits: Limits?
    }
    let timestamp: String
    let type: String
    let payload: Body
}
struct Sample {
    let stamp: Double
    let quota: Limits?
    let id: String
    let finished: Double
    var live=false
}
let iso = ISO8601DateFormatter()
iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
let simpleISO = ISO8601DateFormatter()
func timeOf(_ s:String)->Double {
    (iso.date(from:s) ?? simpleISO.date(from:s))?.timeIntervalSince1970 ?? 0
}
func recordTail(_ url:URL,root:URL?=nil,requireCompletion:Bool) -> Data? {
    guard url.lastPathComponent.hasPrefix("rollout-"),url.pathExtension=="jsonl",let f=SessionFile.open(url,root:root) else{return nil}
    defer {try? f.close()}
    guard let end=try? f.seekToEnd(),end>0 else{return nil}
    // Bounded tail read. Back up only if the completion or quota straddles a block.
    let length=min(end,1024*1024)
    let small=min(length,32768)
    guard (try? f.seek(toOffset:end-small)) != nil else{return nil}
    guard var tail=try? f.read(upToCount:Int(small)) else{return nil}
    let done=Data("\"task_complete\"".utf8)
    if requireCompletion && tail.range(of:done)==nil {return nil}
    if length>small {
        guard (try? f.seek(toOffset:end-length)) != nil else{return nil}
        if let more=try? f.read(upToCount:Int(length-small)){tail=more+tail}
    }
    return tail
}

func sessionFiles(in folder:URL,after cutoff:Double)->[(URL,Double)] {
    let keys:[URLResourceKey]=[.isRegularFileKey,.isSymbolicLinkKey,.contentModificationDateKey]
    guard let files=FileManager.default.enumerator(at:folder,includingPropertiesForKeys:keys,
                options:[.skipsHiddenFiles,.skipsPackageDescendants]) else{return []}
    var recent=[(URL,Double)]()
    var visited=0
    for case let url as URL in files {
        visited+=1; if visited>20000 {break}
        if (try? url.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink)==true {files.skipDescendants();continue}
        guard url.lastPathComponent.hasPrefix("rollout-"),url.pathExtension=="jsonl",
              let attrs=try? url.resourceValues(forKeys:Set(keys)),attrs.isRegularFile==true,
              attrs.isSymbolicLink != true,let mtime=attrs.contentModificationDate?.timeIntervalSince1970,
              mtime>=cutoff else{continue}
        recent.append((url,mtime))
        recent.sort(by:{$0.1>$1.1});if recent.count>12 {recent.removeLast()}
    }
    return Array(recent.sorted(by:{$0.1>$1.1}).prefix(12))
}

func recentQuota(in folder:URL,now:Double=Date().timeIntervalSince1970)->Sample? {
    let cutoff=now-7*86400
    let marker=Data("\"token_count\"".utf8)
    let decoder=JSONDecoder()
    var best:Sample?
    for (url,mtime) in sessionFiles(in:folder,after:cutoff) {
        if let best=best,mtime<best.stamp-1 {break}
        guard let tail=recordTail(url,root:folder,requireCompletion:false) else{continue}
        var limit=tail.endIndex
        while let match=tail.range(of:marker,options:.backwards,in:tail.startIndex..<limit) {
            let start=tail[..<match.lowerBound].lastIndex(of:10).map{$0+1} ?? tail.startIndex
            let end=tail[match.upperBound..<limit].firstIndex(of:10) ?? limit
            limit=start
            guard end-start<65536,let event=try? decoder.decode(Event.self,from:tail[start..<end]),
                  event.type=="event_msg",event.payload.type=="token_count",
                  let q=event.payload.rate_limits,q.limit_id==nil || q.limit_id=="codex",
                  q.primary?.used_percent != nil || q.secondary?.used_percent != nil else{continue}
            let stamp=timeOf(event.timestamp)
            guard stamp>=cutoff,stamp<=now+5 else{continue}
            if stamp>(best?.stamp ?? 0) {best=Sample(stamp:stamp,quota:q,id:"",finished:0)}
            break
        }
    }
    return best
}

func readCompletion(_ url:URL, root:URL?=nil,since:Double) -> Sample? {
    guard let tail=recordTail(url,root:root,requireCompletion:true) else{return nil}
    let decoder=JSONDecoder()
    var finish:Event.Body?, completed=0.0
    let markers=["\"task_complete\"","\"token_count\"","\"task_started\"","\"turn_aborted\""].map{Data($0.utf8)}
    for line in tail.split(separator:10).reversed() {
        // JSON object order is unspecified. The type can follow the quota fields.
        guard line.count<65536,markers.contains(where:{line.range(of:$0) != nil}),
              let event=try? decoder.decode(Event.self,from:line),event.type=="event_msg" else{continue}
        let p=event.payload
        if p.type=="task_started" || p.type=="turn_aborted" {break}
        if p.type=="task_complete" {
            guard finish==nil else {break}
            guard let turn=p.turn_id,!turn.isEmpty,p.root_turn_id==nil || p.root_turn_id==turn else{return nil}
            completed=timeOf(event.timestamp)
            guard completed>=since else{return nil}
            finish=p
        } else if let final=finish, p.type=="token_count", let q=p.rate_limits,
                  q.limit_id==nil || q.limit_id=="codex" {
            let t=timeOf(event.timestamp)
            guard t>0,t >= (final.started_at ?? 0),abs(completed-t) <= 120 else{break}
            return Sample(stamp:t,quota:q,id:final.turn_id!,finished:completed)
        }
    }
    guard let final=finish else{return nil}
    return Sample(stamp:completed,quota:nil,id:final.turn_id!,finished:completed)
}

final class Observer {
    private var stream:FSEventStreamRef?
    let folder: URL
    let start=Date().timeIntervalSince1970
    private var pending=[String:DispatchWorkItem]()
    private var generation=0
    private var seen=[String]()
    var completed: ((Sample)->Void)?
    var motion: ((Signal)->Void)?
    private var readers=[String:MotionReader]()
    init(_ directory:URL){folder=directory.standardizedFileURL}
    func begin()->Bool {
        var ctx=FSEventStreamContext(version:0,info:Unmanaged.passUnretained(self).toOpaque(),retain:nil,release:nil,copyDescription:nil)
        let callback:FSEventStreamCallback = {_,info,count,paths,_,_ in
            guard let info=info else{return}
            let me=Unmanaged<Observer>.fromOpaque(info).takeUnretainedValue()
            let names=paths.assumingMemoryBound(to:UnsafePointer<CChar>.self)
            for i in 0..<count {
                let p=String(cString:names[i])
                if p.hasSuffix(".jsonl") {me.changed(p)}
            }
        }
        let flags=FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let s=FSEventStreamCreate(nil,callback,&ctx,[folder.path] as CFArray,FSEventStreamEventId(kFSEventStreamEventIdSinceNow),0.32,flags) else{return false}
        stream=s
        FSEventStreamSetDispatchQueue(s,DispatchQueue.main)
        return FSEventStreamStart(s)
    }
    func changed(_ path:String) {
        let file=URL(fileURLWithPath:path).standardizedFileURL
        guard file.path.hasPrefix(folder.path+"/"),file.lastPathComponent.hasPrefix("rollout-") else{return}
        if pending[path] != nil || pending.count>=128 {return}
        let token=generation
        let work=DispatchWorkItem { [weak self] in
            guard let self=self,self.generation==token else{return}
            self.pending[path]=nil
            if self.motion != nil {
                if self.readers.count>=128,self.readers[path]==nil,let old=self.readers.keys.first {
                    self.readers[old]=nil
                }
                let signals=self.readers[path,default:MotionReader()].read(file,root:self.folder,since:max(self.start,Date().timeIntervalSince1970-30),time:timeOf)
                for signal in signals {self.motion?(signal)}
            }
            guard let sample=readCompletion(file,root:self.folder,since:max(self.start,Date().timeIntervalSince1970-30)),!self.seen.contains(sample.id) else{return}
            self.seen.append(sample.id)
            if self.seen.count>100 {self.seen.removeFirst()}
            self.completed?(sample)
        }
        pending[path]=work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.38,execute:work)
    }
    func stop(){
        generation+=1
        for work in pending.values {work.cancel()}; pending.removeAll();readers.removeAll();seen.removeAll()
        if let s=stream {FSEventStreamStop(s);FSEventStreamInvalidate(s);FSEventStreamRelease(s)}
        stream=nil
    }
    deinit {stop()}
}

func color(_ rgb:Int)->NSColor {
    NSColor(srgbRed:CGFloat((rgb>>16)&255)/255,green:CGFloat((rgb>>8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1)
}
let width:CGFloat=272, height:CGFloat=148, tip:CGFloat=9, sideHeight:CGFloat=126
let compactHeight:CGFloat=76

enum QuotaTint {
    case green, yellow, red
    static func forRemaining(_ percent:Int)->QuotaTint {
        if percent<20 {return .red}
        if percent<40 {return .yellow}
        return .green
    }
}

struct Placement:Equatable {
    let frame:NSRect
    let below:Bool
    let pointer:CGFloat?
    // Negative on the left of the pet, positive on the right, zero for a vertical bubble.
    var side:Int=0
    static func nextTo(_ center:NSPoint,visible:NSRect,display:NSRect?=nil,
                       dockAt:(NSPoint)->Bool={_ in true})->Placement {
        let safe=visible.insetBy(dx:7,dy:7)
        let w=width+tip,h=sideHeight
        let left=center.x>=safe.midX
        let available=left ? center.x-safe.minX:safe.maxX-center.x
        guard available>=w+73 else {
            // A narrow display cannot fit a side card. Leave the controls free.
            let x=min(max(center.x-width/2,safe.minX),safe.maxX-width)
            let y=center.y-height-139
            if y>=safe.minY {
                return Placement(frame:NSRect(x:x,y:y,width:width,height:height),below:true,
                                 pointer:min(width-25,max(25,center.x-x)))
            }
            return layout(center:center,visible:visible)
        }
        func sideCard(y:CGFloat,cardHeight:CGFloat=sideHeight)->Placement {
            let x=left ? center.x-73-w:center.x+73
            let point=min(cardHeight-25,max(25,y+cardHeight-center.y))
            return Placement(frame:NSRect(x:x,y:y,width:w,height:cardHeight),below:false,pointer:point,side:left ? -1:1)
        }
        let ideal=min(floor(center.y+60-h),safe.maxY-h)
        let y=max(ideal,safe.minY)
        guard y+h>center.y+64 else{return sideCard(y:y)}

        // visibleFrame reserves a full strip even beside a short, centered Dock.
        // Test the edge nearest the Dock at a height below the card itself.
        if let display=display,visible.minY>display.minY {
            let lower=max(ideal,display.minY+7)
            if lower+h<=center.y+64 {
                let card=sideCard(y:lower)
                let probeX=min(max(display.midX,card.frame.minX-7),card.frame.maxX+7)
                let probeY=display.minY+min(5,(visible.minY-display.minY)/2)
                if !dockAt(NSPoint(x:probeX,y:probeY)){return card}
            }
        }
        // Keep the same side and tip distance across the Dock boundary. Two
        // columns fit between the Dock and the notification on a low drag.
        let desired=max(safe.minY,floor(center.y-compactHeight/2))
        let ceiling=floor(center.y+64)-compactHeight
        let floorY=(display ?? visible).minY+7
        return sideCard(y:max(floorY,min(desired,ceiling)),cardHeight:compactHeight)
    }
    static func layout(center:NSPoint?,visible:NSRect)->Placement {
        let safe=visible.insetBy(dx:7,dy:7)
        let x=min(max(((center?.x ?? safe.midX)-width/2).rounded(),safe.minX),safe.maxX-width)
        // Visible head is ~63 pt above the sprite center. Leave a small gap.
        let radius:CGFloat=71
        let below=center.map{$0.y+radius+height>safe.maxY} ?? false
        let y=center.map{below ? $0.y-radius-height : $0.y+radius} ?? (safe.minY+14)
        let frame=NSRect(x:x,y:min(max(y.rounded(),safe.minY),safe.maxY-height),width:width,height:height)
        return Placement(frame:frame,below:below,pointer:center.map{min(width-25,max(25,$0.x-x))})
    }
}
func appKitRect(_ info:[String:Any],desktopTop:CGFloat)->NSRect? {
    guard let b=info[kCGWindowBounds as String] as? [String:NSNumber],
          let x=b["X"],let y=b["Y"],let w=b["Width"],let h=b["Height"] else{return nil}
    return NSRect(x:x.doubleValue,y:desktopTop-y.doubleValue-h.doubleValue,width:w.doubleValue,height:h.doubleValue)
}
struct PetAnchor {
    var windowID:CGWindowID?
    var motionCenter:NSPoint?
    private static func dockAt(_ point:NSPoint)->Bool {
        let number=NSWindow.windowNumber(at:point,belowWindowWithWindowNumber:0)
        guard number>0 else{return false}
        let info=CGWindowListCopyWindowInfo(.optionIncludingWindow,CGWindowID(number)) as? [[String:Any]]
        guard let layer=info?.first?[kCGWindowLayer as String] as? Int else{return true}
        return layer==Int(CGWindowLevelForKey(.dockWindow))
    }
    // The native Quick Chat canvas includes a transparent accessory region.
    // The supplied 2x reference measures 334 px right and 68 px down from
    // its center. Keep the correction relative to the moving canvas.
    static func isQuickChat(_ canvas:NSRect)->Bool {
        abs(canvas.width-1138)<2 && canvas.height>1500
    }
    static func spriteCenter(_ canvas:NSRect)->NSPoint {
        let delta=isQuickChat(canvas) ? NSPoint(x:167,y:-34) : .zero
        return NSPoint(x:canvas.midX+delta.x,y:canvas.midY+delta.y)
    }
    mutating func placement(occupied:Bool=false)->Placement? {
        motionCenter=nil
        if demoBundle {windowID=nil;return nil}
        let screens=NSScreen.screens
        guard let main=screens.first else{return nil}
        let owners=NSRunningApplication.runningApplications(withBundleIdentifier:host).map{$0.processIdentifier}
        func find(_ id:CGWindowID)->[String:Any]? {
            let options:CGWindowListOption = id==0 ? [.optionOnScreenOnly,.excludeDesktopElements] : .optionIncludingWindow
            let list=CGWindowListCopyWindowInfo(options,id) as? [[String:Any]] ?? []
            return list.filter{isPetPanel($0,owners:owners) && ($0[kCGWindowIsOnscreen as String] as? Bool != false)}
                .max{a,b in
                    func area(_ info:[String:Any])->CGFloat {
                        guard let r=appKitRect(info,desktopTop:main.frame.maxY) else{return 0}
                        return r.width*r.height
                    }
                    return area(a)<area(b)
                }
        }
        guard let panel=windowID.flatMap(find) ?? find(0),
              let canvas=appKitRect(panel,desktopTop:main.frame.maxY) else {
            windowID=nil
            return nil
        }
        windowID=panel[kCGWindowNumber as String] as? CGWindowID
        guard !screens.contains(where:{$0.frame.equalTo(canvas)}) else{return nil}
        let center=Self.spriteCenter(canvas)
        guard let screen=screens.first(where:{$0.frame.contains(center)}) else{return nil}
        if Self.isQuickChat(canvas){
            motionCenter=center
            if occupied {return Placement.nextTo(center,visible:screen.visibleFrame,display:screen.frame,dockAt:Self.dockAt)}
        }
        return Placement.layout(center:center,visible:screen.visibleFrame)
    }
}

enum AppearanceMode:String,CaseIterable {
    case system, light, dark
    static let key="bubbleAppearance"
    var label:String {
        switch self {
        case .system:return "跟随系统"
        case .light:return "樱花白"
        case .dark:return "月夜蓝"
        }
    }
    static func read(_ prefs:UserDefaults)->Self {
        prefs.string(forKey:key).flatMap(Self.init(rawValue:)) ?? .system
    }
    func style(for appearance:NSAppearance)->BubbleStyle {
        switch self {
        case .system:return appearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? .lunar:.blossom
        case .light:return .blossom
        case .dark:return .lunar
        }
    }
}

enum PrivacyFeature:String,CaseIterable {
    case sessions="privacy.sessions.v1", online="privacy.online.v1", mouse="privacy.mouse.v1", screen="privacy.screen.v1"
    var label:String {
        switch self {
        case .sessions:return "本地任务状态与历史额度"
        case .online:return "联网查询 Codex 额度"
        case .mouse:return "全局鼠标点击联动"
        case .screen:return "消息避让（屏幕检测）"
        }
    }
    var explanation:String {
        switch self {
        case .sessions:return "读取 ~/.codex/sessions 中有限的日志片段，可能包含会话内容；只提取任务状态和额度，用于自动动作联动；不保存或上传会话正文。本地历史额度不确认属于当前账户。"
        case .online:return "通过经签名验证的已安装 Codex CLI，使用现有登录状态联网查询额度，不读取令牌、不发送会话。可随时停止自动查询。"
        case .mouse:return "被动监听全局鼠标左键按下、拖动和松开，仅检查桌宠窗口命中，不监听键盘、不保存点击记录。"
        case .screen:return "macOS 屏幕录制授权范围较广；本助手仅对已验证桌宠窗口局部进行透明度检测，不保存图像、不采集声音。关闭后立即停止检测。"
        }
    }
    func allowed(_ prefs:UserDefaults)->Bool {prefs.bool(forKey:rawValue)}
}
final class Card:NSView {
    override var isFlipped:Bool {true}
    var dismiss:(()->Void)?
    var profileChanged:((PetProfile)->Void)?
    var profile:PetProfile {PetProfile.read(preferences)}
    var presentationChanged:(()->Void)?
    var privacyChanged:((PrivacyFeature,Bool)->Void)?
    // Test fixtures supply a simulated consent decision; production always presents the alert.
    var consentPrompt:((PrivacyFeature)->Bool)?
    var menuTracking:((Bool)->Void)?
    var preferences:UserDefaults = .standard
    private(set) var mode:AppearanceMode = .system
    private var sample:Sample?
    private var delayed=false
    func replaceQuota(_ value:Sample?,delayed:Bool){
        sample=value
        self.delayed=delayed
        updateTime()
        needsDisplay=true
    }
    private var placement:Placement?
    var style:BubbleStyle {profile.theme(mode,for:effectiveAppearance)}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override func mouseDown(with event:NSEvent){
        if event.modifierFlags.contains(.control) {openMenu(event)} else {dismiss?()}
    }
    override func rightMouseDown(with event:NSEvent){openMenu(event)}
    func appearanceMenu()->NSMenu {
        let menu=NSMenu(title:"气泡外观")
        menu.autoenablesItems=false
        for option in AppearanceMode.allCases {
            let label = option == .system || profile == .remielle ? option.label:profile.theme(option,for:effectiveAppearance).name
            let entry=menu.addItem(withTitle:label,action:#selector(selectMode(_:)),keyEquivalent:"")
            entry.target=self
            entry.representedObject=option.rawValue
            entry.state=option==mode ? .on:.off
        }
        menu.addItem(.separator())
        let profiles=NSMenu(title:"匹配桌宠")
        profiles.autoenablesItems=false
        func addProfile(_ pet:PetProfile,to items:NSMenu){
            let item=items.addItem(withTitle:pet.label,action:#selector(selectPet(_:)),keyEquivalent:"")
            item.representedObject=pet.rawValue;item.target=self
            item.state=profile==pet ? .on:.off
        }
        addProfile(.remielle,to:profiles)
        // Xiaobai A/B/C use one color palette. Their distinct motion atlases and
        // hit masks still require an exact match, so collapse them into one group.
        let white=NSMenu(title:"小白")
        white.autoenablesItems=false
        for pet in PetProfile.allCases where pet != .remielle {addProfile(pet,to:white)}
        let family=profiles.addItem(withTitle:white.title,action:nil,keyEquivalent:"")
        family.submenu=white
        family.state=(profile != .remielle && profile != .unavailable) ? .on:.off
        menu.addItem(withTitle:profiles.title,action:nil,keyEquivalent:"").submenu=profiles
        let privacy=NSMenu(title:"数据与隐私")
        privacy.autoenablesItems=false
        func addPrivacy(_ feature:PrivacyFeature,to items:NSMenu){
            let item=items.addItem(withTitle:feature.label,action:#selector(togglePrivacy(_:)),keyEquivalent:"")
            item.target=self;item.representedObject=feature.rawValue
            item.state=feature.allowed(preferences) ? .on:.off
        }
        // Separate scopes still require their own consent. Mouse consent is
        // integrated with the click trigger; screen detection is optional.
        addPrivacy(.online,to:privacy)
        addPrivacy(.sessions,to:privacy)
        addPrivacy(.screen,to:privacy)
        menu.addItem(withTitle:privacy.title,action:nil,keyEquivalent:"").submenu=privacy
        let display=NSMenu(title:"用量卡弹出方式")
        display.autoenablesItems=false
        let settings=CardPresentationSettings.read(preferences)
        let mouseGranted=PrivacyFeature.mouse.allowed(preferences)
        for (key,label,enabled) in [
            ("completion","任务完成时",settings.completion),
            ("click",mouseGranted ? "点击桌宠时":"点击桌宠时（需授权）",settings.click && mouseGranted),
            ("periodic","按时间间隔",settings.periodic)] {
            let item=display.addItem(withTitle:label,action:#selector(togglePresentation(_:)),keyEquivalent:"")
            item.target=self;item.representedObject=key;item.state=enabled ? .on:.off
        }
        let intervals=NSMenu(title:"定时间隔")
        intervals.autoenablesItems=false
        for minutes in CardPresentationSettings.presets {
            let item=intervals.addItem(withTitle:"\(minutes) 分钟",action:#selector(selectInterval(_:)),keyEquivalent:"")
            item.target=self;item.representedObject=minutes;item.state=settings.intervalMinutes==minutes ? .on:.off
        }
        let custom=intervals.addItem(withTitle:"自定义（\(settings.intervalMinutes) 分钟）…",action:#selector(customInterval),keyEquivalent:"")
        custom.target=self;custom.state=CardPresentationSettings.presets.contains(settings.intervalMinutes) ? .off:.on
        display.addItem(withTitle:intervals.title,action:nil,keyEquivalent:"").submenu=intervals
        menu.addItem(withTitle:display.title,action:nil,keyEquivalent:"").submenu=display
        return menu
    }
    @objc private func selectPet(_ sender:NSMenuItem){
        guard let name=sender.representedObject as? String,let pet=PetProfile(rawValue:name),pet != profile else{return}
        preferences.set(name,forKey:PetProfile.key)
        profileChanged?(pet)
        needsDisplay=true
    }
    private func requestConsent(_ feature:PrivacyFeature)->Bool {
        if let decision=consentPrompt {return decision(feature)}
        let alert=NSAlert();alert.messageText="启用"+feature.label+"？"
        alert.informativeText=feature.explanation
        alert.addButton(withTitle:"同意并启用");alert.addButton(withTitle:"取消")
        return alert.runModal() == .alertFirstButtonReturn
    }
    @objc private func togglePrivacy(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let feature=PrivacyFeature(rawValue:raw),feature != .mouse else{return}
        let enabling = !feature.allowed(preferences)
        if enabling && !requestConsent(feature) {return}
        preferences.set(enabling,forKey:feature.rawValue)
        privacyChanged?(feature,enabling)
    }
    @objc private func togglePresentation(_ sender:NSMenuItem){
        guard let key=sender.representedObject as? String else{return}
        var settings=CardPresentationSettings.read(preferences)
        switch key {
        case "completion":settings.completion.toggle()
        case "click":
            let granted=PrivacyFeature.mouse.allowed(preferences)
            let enabled = !(settings.click && granted)
            // Click setting owns its permission, so a user never sees a checked
            // but nonfunctional click trigger and disabling stops mouse monitoring.
            if enabled && !granted && !requestConsent(.mouse) {return}
            settings.click=enabled
            settings.save(preferences)
            preferences.set(enabled,forKey:PrivacyFeature.mouse.rawValue)
            privacyChanged?(.mouse,enabled)
            presentationChanged?()
            return
        case "periodic":settings.periodic.toggle()
        default:return
        }
        settings.save(preferences);presentationChanged?()
    }
    private func setInterval(_ minutes:Int){
        guard CardPresentationSettings.customRange.contains(minutes) else{return}
        var settings=CardPresentationSettings.read(preferences)
        settings.intervalMinutes=minutes;settings.save(preferences);presentationChanged?()
    }
    @objc private func selectInterval(_ sender:NSMenuItem){
        guard let minutes=sender.representedObject as? Int else{return}
        setInterval(minutes)
    }
    @objc private func customInterval(){
        let alert=NSAlert();alert.messageText="自定义定时间隔"
        alert.informativeText="请输入 1–1440 分钟。修改间隔不会自动开启定时弹卡。"
        let field=NSTextField(frame:NSRect(x:0,y:0,width:150,height:24))
        field.stringValue=String(CardPresentationSettings.read(preferences).intervalMinutes)
        alert.accessoryView=field
        alert.addButton(withTitle:"保存");alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn else{return}
        guard let minutes=Int(field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)),
              CardPresentationSettings.customRange.contains(minutes) else{
            let error=NSAlert();error.messageText="请输入 1–1440 之间的整数";error.runModal();return
        }
        setInterval(minutes)
    }
    private func openMenu(_ event:NSEvent){
        menuTracking?(true)
        defer {menuTracking?(false)}
        NSMenu.popUpContextMenu(appearanceMenu(),with:event,for:self)
    }
    @objc private func selectMode(_ sender:NSMenuItem){
        guard let text=sender.representedObject as? String,let next=AppearanceMode(rawValue:text) else{return}
        mode=next
        preferences.set(next.rawValue,forKey:AppearanceMode.key)
        needsDisplay=true
    }
    override func viewDidChangeEffectiveAppearance(){
        super.viewDidChangeEffectiveAppearance()
        needsDisplay=true
    }
    func place(_ p:Placement){placement=p;needsDisplay=true}
    func configure(_ snapshot:Sample?,placement:Placement) {
        mode=AppearanceMode.read(preferences)
        sample=snapshot
        place(placement)
        toolTip="本地历史记录不确认当前账号；联网额度显示最近一次成功查询结果。右键选择额度来源、点击卡片触发方式与隐私权限。"
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityHelp("右键单击匹配桌宠或切换气泡外观，左键单击关闭")
        updateTime()
    }
    func updateTime(){
        let now=Date().timeIntervalSince1970
        let snapshot=sample
        var summary=[usageTitle(snapshot?.quota?.plan_type)]
        if let snapshot=snapshot {summary.append(snapshot.live ? "最近联网查询":"本地记录，账户未确认")}
        for q in [snapshot?.quota?.primary,snapshot?.quota?.secondary].compactMap({$0}){
            if q.valid(at:now),let used=q.used_percent {
                summary.append("\(q.label)剩余 \(100-Int(min(100,used).rounded()))%，\(q.countdown(at:now))，\(q.resetTime(at:now))")
            } else if q.estimated(at:now) {
                summary.append("\(q.label)已重置，\(q.balanceLabel(at:now,delayed:delayed))，\(delayed ? "稍后自动重试":"正在同步")")
            }
        }
        let label=summary.joined(separator:"，")
        if label != accessibilityLabel() {
            setAccessibilityLabel(label)
            needsDisplay=true
        }
    }
    override func draw(_ dirtyRect:NSRect){
        guard let p=placement else{return}
        NSColor.clear.setFill();bounds.fill(using:.copy)
        BubblePainter.draw(sample,style,below:p.below,pointer:p.pointer,side:p.side,compact:p.frame.height==compactHeight,delayed:delayed)
    }
}

let host="com.openai.codex"
func codexIsRunning()->Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier:host).contains{!$0.isTerminated}
}

// The transparent canvas can be larger than the display. Use the window
// receiving the event, never just a rectangle around the pointer.
func isPetPanel(_ info:[String:Any], owners:[pid_t])->Bool {
    guard let pid=info[kCGWindowOwnerPID as String] as? pid_t,owners.contains(pid),
          let level=info[kCGWindowLayer as String] as? Int,level==NSWindow.Level.floating.rawValue,
          let bounds=info[kCGWindowBounds as String] as? [String:NSNumber],
          let w=bounds["Width"],let h=bounds["Height"] else{return false}
    return w.doubleValue>=80 && h.doubleValue>=86
}
// Reuse the approved transparent pose, scaled to the measured 2x reference.
// All positions here use AppKit points (positive y is up), while the PNG
// starts at the top. Never infer a mascot position from an unverified click.
enum PetSilhouette {
    private static var masks=[PetProfile:NSBitmapImageRep]()
    static func contains(_ point:NSPoint,in canvas:NSRect,profile:PetProfile = .remielle)->Bool {
        guard PetAnchor.isQuickChat(canvas) else{return false}
        if masks[profile]==nil {
            guard let url=profile.asset("mask.png"),let bytes=try? Data(contentsOf:url),
                  let bitmap=NSBitmapImageRep(data:bytes),bitmap.hasAlpha else{return false}
            masks[profile]=bitmap
        }
        guard let bitmap=masks[profile] else{return false}
        let center=PetAnchor.spriteCenter(canvas)
        let dx=point.x-center.x,dy=point.y-center.y
        // The bottom grip and the Quick Chat / microphone row start below the feet.
        guard abs(dx)<60,abs(dy)<64 else{return false}
        let x=Int((dx/132+0.5)*CGFloat(bitmap.pixelsWide))
        let y=Int((0.5-dy/143)*CGFloat(bitmap.pixelsHigh))
        return (bitmap.colorAt(x:x,y:y)?.alphaComponent ?? 0) >= 0.5
    }
}
func targetsPet(_ cg:CGEvent?,windowNumber:Int,point:NSPoint,motion:MotionPanel?=nil)->Bool {
    // Global monitor events can carry a different target PID even when
    // both window numbers point to the pet. Trust the actual window owner.
    let target=cg?.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent) ?? 0
    let number=target>0 ? target : Int64(windowNumber)
    guard number>0,let id=CGWindowID(exactly:number) else{return false}
    guard let windows=CGWindowListCopyWindowInfo(.optionIncludingWindow,id) as? [[String:Any]],
          let info=windows.first,
          info[kCGWindowLayer as String] as? Int == NSWindow.Level.floating.rawValue else{return false}
    let owners=NSRunningApplication.runningApplications(withBundleIdentifier:host).map{$0.processIdentifier}
    guard isPetPanel(info,owners:owners),let top=NSScreen.screens.first?.frame.maxY,
          let canvas=appKitRect(info,desktopTop:top) else{return false}
    guard PetAnchor.isQuickChat(canvas) else{return false}
    return motion?.contains(point) ?? PetSilhouette.contains(point,in:canvas,profile:PetProfile.read(.standard))
}
struct PetClick {
    private(set) var pressedOnPet=false
    private var down:(point:CGPoint,time:TimeInterval)?
    mutating func handle(_ type:NSEvent.EventType,point:CGPoint,time:TimeInterval,
                         control:Bool,hit:@autoclosure ()->Bool)->Bool {
        if type == .leftMouseDown {
            pressedOnPet=hit()
            down = !control && pressedOnPet ? (point,time) : nil
            return false
        }
        if type == .leftMouseUp {pressedOnPet=false}
        guard let start=down else{return false}
        if control || time-start.time>0.8 || hypot(point.x-start.point.x,point.y-start.point.y)>4 {
            down=nil
            return false
        }
        guard type == .leftMouseUp else{return false}
        down=nil
        return hit()
    }
}
let demoBundle=(Bundle.main.object(forInfoDictionaryKey:"GPTAssistantDemo") as? Bool)==true
let cardRequest=Notification.Name("local.remielle.usage.show-card")
if CommandLine.arguments.dropFirst().first=="--show-card" {
    // The command process only posts a signal. It never attaches an observer.
    guard !demoBundle else{fputs("Demo bundle cannot contact the host.\n",stderr);exit(2)}
    DistributedNotificationCenter.default().postNotificationName(cardRequest,object:nil,userInfo:nil,deliverImmediately:true)
    exit(0)
}
let app=NSApplication.shared
let arguments=CommandLine.arguments
final class Agent:NSObject,NSApplicationDelegate {
    private var mouseMonitor:Any?
    private var click=PetClick()
    private var motion:MotionPanel?
    private let cardDuration:TimeInterval=5
    var panel:NSPanel?
    var observer:Observer?
    var snapshot:Sample?
    private var quotaTimer:Timer?
    private var presentation=CardPresentationPolicy()
    private var periodicTimer:Timer?
    private var sleeping=false
    private var schedule=QuotaSchedule()
    private var testFetch:((@escaping(Limits?)->Void)->Void)?
    private var syncAllowed:Bool {previewTest ? testFetch != nil : (PrivacyFeature.online.allowed(.standard) && !arguments.contains("--check-host"))}
    private var quotaGeneration=0
    private var quotaCancellation:QuotaCancellation?
    private func accept(_ value:Sample){
        guard let limits=value.quota,value.stamp >= (snapshot?.stamp ?? 0),
              value.live || snapshot?.live != true else{return}
        // Real responses are never combined across unverified account identities.
        let combined=previewTest ? limits.preservingValid(from:snapshot?.quota,at:Date().timeIntervalSince1970):limits
        snapshot=Sample(stamp:value.stamp,quota:combined,id:value.id,finished:value.finished,live:value.live)
    }
    @objc private func prepareForSleep(_ notification:Notification){
        sleeping=true;presentation.suspend()
        periodicTimer?.invalidate();periodicTimer=nil
        cancelQuota()
    }
    @objc private func refreshAfterWake(_ notification:Notification){
        sleeping=false
        presentation.resume(at:Date().timeIntervalSince1970)
        armPeriodicTimer()
        refreshQuota()
        scheduleQuota()
    }
    private func configurePresentation(){
        guard !previewTest,!arguments.contains("--check-host") else{return}
        presentation.configure(CardPresentationSettings.read(.standard),at:Date().timeIntervalSince1970)
        armPeriodicTimer()
    }
    private func armPeriodicTimer(){
        periodicTimer?.invalidate();periodicTimer=nil
        guard !sleeping,!previewTest,!arguments.contains("--check-host"),let next=presentation.nextPeriodic else{return}
        let timer=Timer(fire:Date(timeIntervalSince1970:next),interval:0,repeats:false){[weak self] _ in
            guard let self=self,!self.sleeping else{return}
            if self.presentation.periodicDue(at:Date().timeIntervalSince1970) {self.handleCardTrigger(.periodic)}
            self.armPeriodicTimer()
        }
        periodicTimer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    private func handleCardTrigger(_ trigger:CardPresentationTrigger){
        // Fixture mode can exercise this path only with an explicit mock fetch.
        guard !sleeping,(!previewTest && !demoBundle) || (previewTest && testFetch != nil) else{return}
        // Completion and timer refresh quota even if the card is hidden, disabled
        // or its menu is being used. Both local and online privacy gates remain.
        if trigger == .periodic {refreshQuota()}
        if trigger == .completion || trigger == .periodic {scheduleQuota(eventRefresh:true)}
        let shouldShow=presentation.shouldPresent(trigger,at:Date().timeIntervalSince1970,cardOpen:panel != nil,menuOpen:menuOpen)
        if shouldShow {
            presentCard(refresh:trigger == .click || trigger == .explicit)
        } else if trigger == .explicit && !menuOpen && panel?.isVisible==true {
            // An explicit menu/command invocation remains useful when a card is
            // already visible, without replacing its window or closing a menu.
            panel?.orderFrontRegardless();restartExpiry();refreshQuota();scheduleQuota(manual:true)
        }
    }
    private func scheduleQuota(manual:Bool=false,eventRefresh:Bool=false){
        guard syncAllowed,!sleeping else{
            (panel?.contentView as? Card)?.replaceQuota(snapshot,delayed:schedule.failures>0)
            return
        }
        if eventRefresh {schedule.requestRefresh()}
        quotaTimer?.invalidate();quotaTimer=nil
        let now=Date().timeIntervalSince1970
        let action=schedule.decide(previewTest || snapshot?.live==true ? snapshot:nil,at:now,manual:manual)
        (panel?.contentView as? Card)?.replaceQuota(snapshot,delayed:schedule.failures>0)
        switch action {
        case .idle:return
        case .wake(let stamp):
            let timer=Timer(fire:Date(timeIntervalSince1970:stamp),interval:0,repeats:false){[weak self] _ in
                self?.refreshQuota()
                self?.scheduleQuota()
            }
            quotaTimer=timer
            RunLoop.main.add(timer,forMode:.common)
        case .query:
            let generation=quotaGeneration
            let cancellation=QuotaCancellation();quotaCancellation=cancellation
            let done:(Limits?)->Void={ [weak self] limits in
                guard let self=self,self.quotaGeneration==generation,self.syncAllowed else{return}
                self.quotaCancellation=nil
                let finished=Date().timeIntervalSince1970
                // Never let an older in-flight reply undo a newer task snapshot.
                if let limits=limits {
                    self.accept(Sample(stamp:finished,quota:limits,id:"",finished:0,live:true))
                }
                let fresh=limits != nil && self.snapshot?.quota?.needsUpdate(at:finished)==false
                self.schedule.finish(success:fresh,at:finished)
                self.scheduleQuota()
            }
            if let mock=testFetch {mock(done);return}
            DispatchQueue.global(qos:.utility).async{
                let value=CodexQuota.read(cancellation:cancellation)
                DispatchQueue.main.async{done(value)}
            }
        }
    }
    var expiry:Timer?
    private var anchor=PetAnchor()
    private let probe=HeadProbe()
    private var headOccupied:Bool?
    private var showTimeout:Timer?
    private var nextAttempt=0.0
    private var menuOpen=false
    private var installed:Bool {
        Bundle.main.bundleURL.standardizedFileURL.path ==
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/RemielleUsage.app").path
    }
    private func recordStatus(_ status:String){
        guard installed,!previewTest,!arguments.contains("--check-host") else{return}
        UserDefaults.standard.set(status,forKey:"headAreaStatus")
    }
    private func checkPermission(request:Bool=false){
        guard installed,!previewTest,!arguments.contains("--check-host"),PrivacyFeature.screen.allowed(.standard) else{return}
        if CGPreflightScreenCaptureAccess(){recordStatus("ready");return}
        recordStatus("permissionNeeded")
        if request {recordStatus(CGRequestScreenCaptureAccess() ? "ready":"permissionNeeded")}
    }
    private func cancelQuota(){
        quotaGeneration+=1;quotaCancellation?.cancel();quotaCancellation=nil
        quotaTimer?.invalidate();quotaTimer=nil;schedule=QuotaSchedule()
    }
    private func applyPrivacy(_ feature:PrivacyFeature,enabled:Bool){
        guard !previewTest else{return}
        switch feature {
        case .sessions:
            if enabled {if motion==nil,let key=MotionPanel.hostKey(){motion=MotionPanel(key);motion?.refresh()};startSessions();refreshQuota()}
            else {observer?.stop();observer=nil;watching=false;motion?.stop();motion=nil;if snapshot?.live != true {snapshot=nil}}
        case .online:
            if enabled {scheduleQuota(manual:true)}
            else {cancelQuota();if snapshot?.live==true {snapshot=nil};refreshQuota()}
        case .mouse:
            if enabled {monitorClicks()}
            else {if let monitor=mouseMonitor {NSEvent.removeMonitor(monitor)};mouseMonitor=nil;click=PetClick();motion?.drag(false)}
        case .screen:
            if enabled {checkPermission(request:true)}
            else {probe.stop();headOccupied=nil;nextAttempt=0;recordStatus("disabled")}
        }
        (panel?.contentView as? Card)?.replaceQuota(snapshot,delayed:false)
    }
    private func bubblePlacement()->Placement? {
        anchor.placement(occupied:headOccupied == true)
    }
    private var follow:Timer?
    private var countdownTimer:Timer?
    var watching=false
    var previewTest=false
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        if installed && !previewTest && !demoBundle {handleCardTrigger(.explicit)}
        return false
    }
    @objc private func requestCard(_ notification:Notification) {
        handleCardTrigger(.explicit)
    }
    private func startSessions(){
        guard observer==nil,PrivacyFeature.sessions.allowed(.standard),!previewTest else{return}
        let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions",isDirectory:true)
        observer=Observer(root)
        observer?.motion={ [weak self] event in
            guard let self=self else{return}
            self.motion?.receive(event)
        }
        observer?.completed={ [weak self] sample in
            guard let self=self,codexIsRunning() else{return}
            if sample.quota != nil {self.accept(sample)}
            else if sample.quota==nil {self.refreshQuota()}
            self.handleCardTrigger(.completion)
        }
        watching=observer?.begin() ?? false
        if !watching {observer=nil}
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        if arguments.count>2 && arguments[1]=="--test" {
            previewTest=true
            let dir=URL(fileURLWithPath:arguments[2],isDirectory:true).resolvingSymlinksInPath()
            guard let entries=try? FileManager.default.contentsOfDirectory(atPath:dir.path),entries.isEmpty else{fputs("Test output directory must exist and be empty.\n",stderr);exit(2)}
            integrationTest(dir);return
        }
        guard !demoBundle else {print("Demo bundle: use --test with an isolated output directory.");app.terminate(nil);return}
        // A second copy launched from Downloads must not attach another observer.
        guard installed || arguments.contains("--check-host") else {
            print("请先按使用说明安装共用助手。");app.terminate(nil);return
        }
        if !codexIsRunning() {print("host inactive");app.terminate(nil);return}
        configurePresentation()
        if PrivacyFeature.sessions.allowed(.standard),!arguments.contains("--check-host"),let key=MotionPanel.hostKey() {
            motion=MotionPanel(key);motion?.refresh()
        }
        if PrivacyFeature.sessions.allowed(.standard) && !arguments.contains("--check-host") {startSessions()}
        if installed && !arguments.contains("--check-host"){
            DistributedNotificationCenter.default().addObserver(self,selector:#selector(requestCard(_:)),name:cardRequest,object:nil,suspensionBehavior:.deliverImmediately)
        }
        checkPermission()
        refreshQuota()
        scheduleQuota()
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(prepareForSleep(_:)),name:NSWorkspace.willSleepNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(refreshAfterWake(_:)),name:NSWorkspace.didWakeNotification,object:nil)
        if PrivacyFeature.mouse.allowed(.standard) && !arguments.contains("--check-host") {monitorClicks()}
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(quitCheck(_:)),name:NSWorkspace.didTerminateApplicationNotification,object:nil)
        // Also handles abrupt termination or a missed workspace notification.
        Timer.scheduledTimer(withTimeInterval:20,repeats:true){_ in if !codexIsRunning(){app.terminate(nil)} else {self.motion?.restartIfNeeded()}}
        if arguments.contains("--check-host"){
            let mode=AppearanceMode.read(.standard)
            print("Motion assets",Atlas() != nil,"enabled by session authorization",PrivacyFeature.sessions.allowed(.standard),"launch",MotionPanel.hostKey() != nil)
            print("Appearance",mode.label,mode.style(for:app.effectiveAppearance).name,"icon loaded",BubblePainter.lumen != nil)
            if let s=snapshot,let q=s.quota {
                let now=Date().timeIntervalSince1970
                print("Restored",usageTitle(q.plan_type), "age seconds",Int(now-s.stamp),
                      "valid buckets",[q.primary,q.secondary].compactMap{$0}.filter{$0.valid(at:now)}.count)
            } else {print("No local quota")}
            if let p=bubblePlacement() {print("Motion center",anchor.motionCenter as Any);print("Bubble",p.frame,"side",p.side,"pointer",p.pointer ?? -1)}
            if let p=anchor.placement(occupied:true){print("With message",p.frame,"side",p.side,"pointer",p.pointer ?? -1)}
            let owners=NSRunningApplication.runningApplications(withBundleIdentifier:host).map{$0.processIdentifier}
            let windows=CGWindowListCopyWindowInfo(.optionOnScreenOnly,kCGNullWindowID) as? [[String:Any]] ?? []
            let matches=windows.filter{isPetPanel($0,owners:owners)}
            var verified=0
            for panel in matches {
                guard let id=panel[kCGWindowNumber as String] as? Int,let event=CGEvent(mouseEventSource:nil,mouseType:.leftMouseDown,mouseCursorPosition:.zero,mouseButton:.left) else{continue}
                // Local object only. Never send events to the desktop.
                event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,value:Int64(id))
                event.setIntegerValueField(.eventTargetUnixProcessID,value:Int64(getpid()))
                guard let top=NSScreen.screens.first?.frame.maxY,let canvas=appKitRect(panel,desktopTop:top) else{continue}
                let center=PetAnchor.spriteCenter(canvas)
                func accepts(_ dx:CGFloat,_ dy:CGFloat)->Bool {
                    let point=NSPoint(x:center.x+dx,y:center.y+dy)
                    return targetsPet(event,windowNumber:0,point:point)
                }
                let face=accepts(0,0),chat=accepts(-85,-85),mic=accepts(20,-85)
                print("Window hit checks: face",face,"input",chat,"microphone",mic)
                if face && !chat && !mic && targetsPet(nil,windowNumber:id,point:center) {verified+=1}
            }
            print("host running, observer started, mouse monitor",mouseMonitor != nil,
                  "matching panels",matches.count,"verified despite differing target PID",verified,
                  "display seconds",cardDuration)
            app.terminate(nil)
        }
    }
    func monitorClicks(){
        guard mouseMonitor==nil,PrivacyFeature.mouse.allowed(.standard),CardPresentationSettings.read(.standard).click,!previewTest else{return}
        mouseMonitor=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.leftMouseDragged,.leftMouseUp]){[weak self] e in
            guard let self=self,PrivacyFeature.mouse.allowed(.standard),CardPresentationSettings.read(.standard).click else{return}
            let cg=e.cgEvent
            let point:NSPoint
            if let pos=cg?.location,let main=NSScreen.screens.first {
                point=NSPoint(x:pos.x,y:main.frame.maxY-pos.y)
            } else {point=NSEvent.mouseLocation}
            // A moving hand can extend beyond the idle silhouette. Both
            // gestures use the same hit on the frame visible at mouse-down.
            let show=self.click.handle(e.type,point:point,time:e.timestamp,control:e.modifierFlags.contains(.control),
                                       hit:targetsPet(cg,windowNumber:e.windowNumber,point:point,motion:self.motion))
            if e.type == .leftMouseDragged && self.click.pressedOnPet {
                self.motion?.drag(true)
            } else if e.type == .leftMouseUp {
                self.motion?.drag(false)
            }
            if show {self.handleCardTrigger(.click)}
        }
    }
    func applicationWillTerminate(_ notification:Notification){
        periodicTimer?.invalidate();periodicTimer=nil
        cancelQuota();observer?.stop()
        probe.stop()
        if let monitor=mouseMonitor {NSEvent.removeMonitor(monitor)}
    }
    @objc func quitCheck(_ n:Notification){
        guard let a=n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,a.bundleIdentifier==host else{return}
        DispatchQueue.main.asyncAfter(deadline:.now()+1.5){if !codexIsRunning(){app.terminate(nil)}}
    }
    func hide(){
        probe.stop()
        showTimeout?.invalidate();showTimeout=nil
        nextAttempt=0;headOccupied=nil;menuOpen=false
        expiry?.invalidate();expiry=nil
        follow?.invalidate();follow=nil
        countdownTimer?.invalidate();countdownTimer=nil
        panel?.orderOut(nil);panel=nil
    }
    func refreshQuota(){
        guard previewTest || PrivacyFeature.sessions.allowed(.standard),snapshot?.live != true,let root=observer?.folder,let sample=recentQuota(in:root),
              sample.stamp >= (snapshot?.stamp ?? 0) else{return}
        accept(sample)
    }
    func presentCard(refresh:Bool=true){
        guard let screen=NSScreen.main else{return}
        hide()
        if refresh {refreshQuota()}
        var placement=bubblePlacement() ?? Placement.layout(center:nil,visible:screen.visibleFrame)
        let pos=placement.frame
        let window=NSPanel(contentRect:pos,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.isOpaque=false;window.hasShadow=true
        window.hidesOnDeactivate=false;window.backgroundColor = .clear;window.level = .statusBar
        window.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        let card=Card(frame:NSRect(origin:.zero,size:pos.size));card.configure(snapshot,placement:placement)
        card.profileChanged={ [weak self] pet in
            guard let self=self else{return}
            if let motion=self.motion {motion.switchTo(pet)}
            else if !self.previewTest,PrivacyFeature.sessions.allowed(.standard),let key=MotionPanel.hostKey(){
                self.motion=MotionPanel(key,allowGreeting:false)
                self.motion?.refresh()
            }
        }
        card.privacyChanged={ [weak self] feature,enabled in self?.applyPrivacy(feature,enabled:enabled) }
        card.presentationChanged={ [weak self] in self?.configurePresentation() }
        card.dismiss={ [weak self] in self?.hide() }
        card.menuTracking={ [weak self,weak window] open in
            guard let self=self,let window=window,self.panel === window else{return}
            self.menuOpen=open
            if open {self.expiry?.invalidate();self.expiry=nil}
            else {self.restartExpiry()}
        }
        if previewTest {window.alphaValue=0;window.ignoresMouseEvents=true}
        window.contentView=card;panel=window
        scheduleQuota(manual:refresh)
        // The countdown runs locally and only while this bubble is open.
        let clock=Timer(timeInterval:1,repeats:true){[weak card] _ in card?.updateTime()}
        countdownTimer=clock
        RunLoop.main.add(clock,forMode:.common)
        // A one-shot gate keeps the provisional card off screen until the first
        // valid frame. A slow/denied capture still leaves the quota available.
        func reveal(){
            guard self.panel===window,!window.isVisible else{return}
            self.showTimeout?.invalidate();self.showTimeout=nil
            window.orderFrontRegardless();self.restartExpiry()
        }
        func apply(){
            guard self.panel===window,!self.menuOpen,let next=self.bubblePlacement(),
                  next != placement else{return}
            placement=next
            window.setFrame(next.frame,display:false)
            card.frame=NSRect(origin:.zero,size:next.frame.size)
            card.place(next);window.invalidateShadow()
        }
        func observe(){
            guard self.panel===window else{return}
            apply()
            guard !self.previewTest,PrivacyFeature.screen.allowed(.standard),CGPreflightScreenCaptureAccess(),let id=self.anchor.windowID,self.anchor.motionCenter != nil else{
                if self.probe.target != nil {self.probe.stop();self.headOccupied=nil;apply()}
                reveal();return
            }
            guard id != self.probe.target else{return}
            let now=ProcessInfo.processInfo.systemUptime
            guard now>=self.nextAttempt else{return}
            self.headOccupied=nil
            self.nextAttempt=now+1.0
            self.probe.begin(id:id,host:host){[weak self,weak window] visible in
                guard let self=self,let window=window,self.panel===window,PrivacyFeature.screen.allowed(.standard),self.anchor.windowID==id else{return}
                self.headOccupied=visible
                self.recordStatus(visible != nil ? "receivingAlpha":(CGPreflightScreenCaptureAccess() ? "unavailable":"permissionNeeded"))
                apply();reveal()
            }
        }
        if anchor.windowID != nil {
            let timeout=Timer(timeInterval:0.45,repeats:false){_ in reveal()}
            showTimeout=timeout
            RunLoop.main.add(timeout,forMode:.common)
            let tracking=Timer(timeInterval:0.12,repeats:true){_ in observe()}
            follow=tracking
            RunLoop.main.add(tracking,forMode:.common)
            observe()
        } else {reveal()}
    }
    func restartExpiry(){
        expiry?.invalidate()
        let timer=Timer(timeInterval:cardDuration,repeats:false){ [weak self] _ in self?.hide() }
        expiry=timer
        RunLoop.main.add(timer,forMode:.common)
    }
    func checkSidePlacement(){
        let desktop=NSRect(x:0,y:40,width:1736,height:1060)
        for origin in [CGPoint.zero,CGPoint(x:-1736,y:354)] {
            let frame=desktop.offsetBy(dx:origin.x,dy:origin.y)
            for x in [40,500,865,1410,1607,1696] {
                for y in [60,110,168,170,240,500,1030,1090] {
                    let center=NSPoint(x:origin.x+CGFloat(x),y:origin.y+CGFloat(y))
                    let p=Placement.nextTo(center,visible:frame)
                    let head=NSRect(x:center.x-406,y:center.y+68,width:812,height:840)
                    let body=NSRect(x:center.x-65,y:center.y-71,width:130,height:142)
                    precondition(!p.frame.intersects(head) && !p.frame.intersects(body),"overlap at \(center)")
                    precondition(frame.contains(p.frame))
                    precondition(p.side != 0 && (p.side == -1) == (p.frame.maxX<center.x))
                    precondition(p.pointer!>=20 && p.pointer!<=p.frame.height-20)
                }
            }
        }
        let real=Placement.nextTo(NSPoint(x:1607,y:168.5),visible:desktop)
        precondition(real.frame.maxX==1534 && real.frame.maxY<=229)
        let dock=Placement.nextTo(NSPoint(x:1607,y:168.5),visible:NSRect(x:0,y:95,width:1736,height:1000))
        precondition(dock.frame.maxX==1534 && dock.frame.minY>=102 && dock.frame.maxY<=229)
        for origin in [CGPoint.zero,CGPoint(x:-1736,y:-354)] {
            let screen=NSRect(origin:origin,size:NSSize(width:1736,height:1133))
            let visible=NSRect(x:origin.x,y:origin.y+95,width:1736,height:993)
            let dockBounds=NSRect(x:origin.x+505,y:origin.y,width:726,height:95)
            // Cover every horizontal point, including partial overlap at both Dock ends.
            for x in 60...1676 {
                for y:CGFloat in [114,118.5,140,164,168.5] {
                    let c=NSPoint(x:origin.x+CGFloat(x),y:origin.y+y)
                    let p=Placement.nextTo(c,visible:visible,display:screen,dockAt:dockBounds.contains)
                    let distance=p.side<0 ? c.x-p.frame.maxX:p.frame.minX-c.x
                    precondition(distance==73 && (p.side<0)==(c.x>=screen.midX))
                    precondition(screen.insetBy(dx:7,dy:7).contains(p.frame))
                    precondition(p.frame.maxY<=c.y+64 && !p.frame.intersects(dockBounds))
                    if x==1430 && y==118.5 {
                        precondition(p.frame.height==compactHeight && p.frame.minY==visible.minY+7)
                    }
                    if y>=164 {precondition(p.frame.height==sideHeight)}
                }
            }
            for x:CGFloat in [68,1668] {
                for y:CGFloat in [114,118.5,140,167,168.5] {
                    let c=NSPoint(x:origin.x+x,y:origin.y+y)
                    let p=Placement.nextTo(c,visible:visible,display:screen,dockAt:dockBounds.contains)
                    let distance=p.side<0 ? c.x-p.frame.maxX:p.frame.minX-c.x
                    precondition(distance==73 && screen.insetBy(dx:7,dy:7).contains(p.frame))
                    precondition(!p.frame.intersects(dockBounds) && p.frame.maxY<=c.y+64)
                    precondition(abs(p.frame.maxY-p.pointer!-c.y)<1)
                    let blocked=Placement.nextTo(c,visible:visible,display:screen,dockAt:{_ in true})
                    precondition(visible.contains(blocked.frame))
                    precondition(!blocked.frame.intersects(NSRect(x:c.x-406,y:c.y+68,width:812,height:840)))
                }
            }
        }
        print("PASS 16170 bottom positions, short and full Dock, message clearance, pointer alignment")
        print("PASS side, pointer, body, reserved message space, both displays and edges",real.frame)
    }
    func integrationTest(_ dir:URL) {
        for (values,tint) in [(0...19,QuotaTint.red),(20...39,.yellow),(40...100,.green)] {
            for value in values {precondition(QuotaTint.forRemaining(value)==tint)}
        }
        func countdown(_ seconds:Double?)->String {
            WindowQuota(used_percent:30,window_minutes:300,resets_at:seconds).countdown(at:0)
        }
        precondition(countdown(5580)=="1小时33分后重置" && countdown(123.1)=="2分钟后重置")
        precondition(countdown(61)=="1分钟后重置")
        precondition(countdown(86400)=="1天后重置" && countdown(86400+5580)=="1天1小时33分后重置")
        precondition(countdown(3600)=="1小时后重置" && countdown(60)=="1分钟后重置")
        precondition(countdown(37.6)=="38秒后重置" && countdown(0.01)=="1秒后重置")
        precondition(countdown(0)=="已重置" && countdown(nil)=="下次重置时间待定")
        print("PASS hour, day, minute, sub-minute, expired and missing reset")
        let privateName="privacy-fixture-"+UUID().uuidString
        let isolated=UserDefaults(suiteName:privateName)!
        defer {isolated.removePersistentDomain(forName:privateName)}
        for feature in PrivacyFeature.allCases {
            precondition(!feature.allowed(isolated))
            isolated.set(true,forKey:feature.rawValue);precondition(feature.allowed(isolated))
            isolated.set(false,forKey:feature.rawValue);precondition(!feature.allowed(isolated))
        }
        precondition(!QuotaCancellation().cancelled)
        let cancelled=QuotaCancellation();cancelled.cancel()
        precondition(cancelled.cancelled && CodexQuota.read(cancellation:cancelled)==nil)
        let stoppedProbe=HeadProbe();stoppedProbe.stop();stoppedProbe.stop()
        precondition(stoppedProbe.target==nil)
        let stoppedObserver=Observer(dir)
        var unexpected=0
        stoppedObserver.completed={_ in unexpected+=1}
        stoppedObserver.motion={_ in unexpected+=1}
        let revokedFixture=dir.appendingPathComponent("rollout-revoked.jsonl")
        let revokedStamp=iso.string(from:Date().addingTimeInterval(1))
        let revokedEvent=["timestamp":revokedStamp,"type":"event_msg","payload":["type":"task_complete","turn_id":"revoked"]] as [String:Any]
        try! (JSONSerialization.data(withJSONObject:revokedEvent)+Data([10])).write(to:revokedFixture)
        precondition(readCompletion(revokedFixture,since:stoppedObserver.start)?.id=="revoked")
        stoppedObserver.changed(revokedFixture.path)
        stoppedObserver.stop()
        RunLoop.current.run(until:Date().addingTimeInterval(0.45))
        precondition(unexpected==0)
        try! FileManager.default.removeItem(at:revokedFixture)
        print("PASS all privacy features opt-in, cancellation prevents CLI startup, inactive screen and observer revocation")

        let screen=NSRect(x:0,y:40,width:1736,height:1060)
        let center=NSPoint(x:1436,y:175.5)
        let normal=Placement.layout(center:center,visible:screen)
        precondition(normal.frame.midX==center.x && normal.frame.minY>center.y+60 && !normal.below)
        let nearEdge=Placement.layout(center:NSPoint(x:1602,y:144),visible:screen)
        precondition(nearEdge.frame.maxX<=screen.maxX-7 && nearEdge.frame.minX+nearEdge.pointer! == 1602)
        for x:CGFloat in [4,800,1732] {
            for y:CGFloat in [48,500,1050] {
                let p=Placement.layout(center:NSPoint(x:x,y:y),visible:screen)
                precondition(screen.contains(p.frame) && p.below==(y==1050))
                precondition((25...width-25).contains(p.pointer!))
            }
        }
        checkSidePlacement()
        var info:[String:Any]=[kCGWindowOwnerPID as String:pid_t(123),
                               kCGWindowLayer as String:NSWindow.Level.floating.rawValue,
                               kCGWindowBounds as String:["X":867,"Y":-115,"Width":1138,"Height":2145] as [String:NSNumber]]
        let r=appKitRect(info,desktopTop:1133)!
        precondition(r.midX==center.x && r.midY==center.y)
        let actual=PetAnchor.spriteCenter(r)
        let corrected=Placement.layout(center:actual,visible:screen)
        precondition(corrected.frame.minX+corrected.pointer! == center.x+167 && corrected.frame.minY==213)
        precondition(screen.insetBy(dx:7,dy:7).contains(corrected.frame))
        func onSprite(_ dx:CGFloat,_ dy:CGFloat)->Bool {
            PetSilhouette.contains(NSPoint(x:actual.x+dx,y:actual.y+dy),in:r)
        }
        precondition(onSprite(0,0) && onSprite(0,43) && onSprite(12,-33))
        precondition(!onSprite(-48,54) && !onSprite(49,53))
        precondition(!PetSilhouette.contains(center,in:r))
        for y in stride(from:-170,through:-64,by:2) {
            for x in stride(from:-420,through:100,by:2) {
                precondition(!onSprite(CGFloat(x),CGFloat(y)))
            }
        }
        print("PASS face, hair, drawing board, transparent corners, grip, input and microphone exclusions")
        let moved=r.offsetBy(dx:-250,dy:170)
        precondition(PetAnchor.spriteCenter(moved)==NSPoint(x:actual.x-250,y:actual.y+170))
        precondition(PetSilhouette.contains(NSPoint(x:actual.x-250,y:actual.y+170),in:moved))
        precondition(isPetPanel(info,owners:[123]) && !isPetPanel(info,owners:[456]))
        info[kCGWindowLayer as String]=0
        precondition(!isPetPanel(info,owners:[123]))
        func input(_ kind:NSEvent.EventType,_ x:CGFloat=0,_ t:Double=0.1,control:Bool=false,pet:Bool=true)->Bool{
            self.click.handle(kind,point:CGPoint(x:x,y:0),time:t,control:control,hit:pet)
        }
        precondition(!input(.leftMouseDown,pet:false) && !input(.leftMouseUp))
        precondition(!input(.leftMouseDown) && !input(.leftMouseUp,pet:false))
        precondition(!input(.leftMouseDown,control:true) && !input(.leftMouseUp))
        precondition(!input(.leftMouseDown) && !input(.leftMouseDragged,12) && !input(.leftMouseUp))
        precondition(!input(.leftMouseDown) && !input(.leftMouseUp,0,1.2))
        precondition(!input(.leftMouseDown) && input(.leftMouseUp,2,0.2) && !input(.leftMouseUp))
        presentCard()
        precondition(panel != nil && snapshot==nil)
        guard let emptyCard=panel?.contentView as? Card else{fatalError("Missing card")}
        emptyCard.menuTracking?(true)
        requestCard(Notification(name:cardRequest))
        precondition(panel?.contentView === emptyCard && expiry==nil)
        emptyCard.menuTracking?(false)
        precondition(expiry?.isValid==true)
        hide()
        precondition(panel==nil && expiry==nil && countdownTimer==nil)
        let fm=FileManager.default
        let file=dir.appendingPathComponent("rollout-demo.jsonl")
        try! fm.createDirectory(at:dir,withIntermediateDirectories:true)
        precondition(!fm.fileExists(atPath:file.path))
        let now=Date().timeIntervalSince1970
        let name="local.remielle.preview."+UUID().uuidString
        let prefs=UserDefaults(suiteName:name)!
        let test=Card(frame:NSRect(x:0,y:0,width:width,height:height))
        test.preferences=prefs;test.configure(nil,placement:normal)
        let renderer=MotionPanel("test",preferences:prefs)!
        renderer.check(dir)
        checkProfiles(dir,test,renderer,r)
        guard MotionPanel.checkContinuity(prefs) else {print("FAIL switching with hidden or unavailable artwork");exit(4)}
        let simplified=test.appearanceMenu()
        precondition(simplified.items[1].title=="樱花白" && simplified.items[2].title=="月夜蓝")
        precondition(!simplified.items.contains{$0.title=="任务动作联动"})
        let privacy=simplified.items.first{$0.title=="数据与隐私"}!.submenu!
        guard privacy.items.count==3, privacy.items[2].title==PrivacyFeature.screen.label,
              privacy.items[2].submenu==nil, privacy.items[2].representedObject as? String==PrivacyFeature.screen.rawValue else {
            print("FAIL message avoidance must be a direct Data & Privacy menu item");exit(4)
        }
        precondition(!PrivacyFeature.mouse.allowed(prefs))
        print("PASS direct message avoidance, simplified permissions, no separate motion switch, appearance labels")
        // Use the isolated preferences from this fixture, never the real
        // installed helper settings or a real account.
        func displayMenu()->NSMenu {
            test.appearanceMenu().items.first{$0.title=="用量卡弹出方式"}!.submenu!
        }
        precondition(displayMenu().items[0].state == .on && displayMenu().items[1].state == .off && displayMenu().items[2].state == .off)
        precondition(displayMenu().items[1].title.contains("需授权"))
        var mouseCallbacks=[Bool]()
        test.privacyChanged={ feature,enabled in if feature == .mouse {mouseCallbacks.append(enabled)} }
        test.consentPrompt={ feature in precondition(feature == .mouse);return false }
        displayMenu().performActionForItem(at:1)
        precondition(!PrivacyFeature.mouse.allowed(prefs) && !mouseCallbacks.contains(true))
        test.consentPrompt={ feature in precondition(feature == .mouse);return true }
        displayMenu().performActionForItem(at:1)
        precondition(PrivacyFeature.mouse.allowed(prefs) && displayMenu().items[1].state == .on && mouseCallbacks==[true])
        displayMenu().performActionForItem(at:1)
        precondition(!PrivacyFeature.mouse.allowed(prefs) && displayMenu().items[1].state == .off && mouseCallbacks==[true,false])
        precondition(!PrivacyFeature.sessions.allowed(prefs) && !PrivacyFeature.online.allowed(prefs) && !PrivacyFeature.screen.allowed(prefs))
        test.consentPrompt=nil;test.privacyChanged=nil
        print("PASS click consent denied, granted, revoked; other permissions unchanged")
        displayMenu().performActionForItem(at:0)
        displayMenu().performActionForItem(at:2)
        precondition(!CardPresentationSettings.read(prefs).completion && CardPresentationSettings.read(prefs).periodic)
        let choices=displayMenu().items[3].submenu!
        choices.performActionForItem(at:3)
        precondition(CardPresentationSettings.read(prefs).intervalMinutes==30)
        displayMenu().performActionForItem(at:0)
        precondition(CardPresentationSettings.read(prefs).completion && CardPresentationSettings.read(prefs).periodic)
        displayMenu().performActionForItem(at:2)
        CardPresentationSettings().save(prefs)
        precondition(CardPresentationSettings.read(prefs)==CardPresentationSettings())
        print("PASS independent card display menu toggles and interval selection")
        // Real trigger routing, simulated quota response, no window and no CLI.
        var hiddenSettings=CardPresentationSettings();hiddenSettings.completion=false
        presentation.configure(hiddenSettings,at:now)
        var hiddenRequests=0
        let known=Limits(limit_id:"codex",plan_type:"plus",
            primary:WindowQuota(used_percent:2,window_minutes:300,resets_at:now+18000),
            secondary:WindowQuota(used_percent:1,window_minutes:10080,resets_at:now+604800))
        snapshot=Sample(stamp:now,quota:known,id:"fixture",finished:0,live:true)
        testFetch={finish in hiddenRequests+=1;finish(known)}
        handleCardTrigger(.completion)
        precondition(hiddenRequests==1 && panel==nil && snapshot?.live==true)
        cancelQuota();testFetch=nil;snapshot=nil
        presentation=CardPresentationPolicy()
        precondition(!schedule.busy && quotaTimer==nil && testFetch==nil && snapshot==nil)
        print("PASS disabled task-completion popup still refreshes authorized mock quota")
        let light=NSAppearance(named:.aqua)!, dark=NSAppearance(named:.darkAqua)!
        precondition(test.mode == .system && BubblePainter.lumen?.isValid==true)
        test.appearance=light;precondition(test.style == .blossom)
        test.appearance=dark;precondition(test.style == .lunar)
        for i in [1,2,0] {
            let menu=test.appearanceMenu()
            menu.performActionForItem(at:i)
            let expected=AppearanceMode.allCases[i]
            precondition(test.mode==expected && AppearanceMode.read(prefs)==expected)
            precondition(test.appearanceMenu().items[i].state == .on)
            test.appearance=light;precondition(test.style==(i==2 ? .lunar:.blossom))
            test.appearance=dark;precondition(test.style==(i==1 ? .blossom:.lunar))
        }
        print("PASS light, dark, manual menu selection, stored preference, system restore and timer pause")
        // Render the same AppKit cards as production, with no account data.
        let examples=NSView(frame:NSRect(x:0,y:0,width:2*width+12,height:height))
        precondition(usageTitle(nil)=="套餐未知" && usageTitle("unknown")=="套餐未知")
        for (column,used) in [(0,(0.0,0.0)),(1,(68.0,85.0))] {
            let q=Limits(limit_id:"codex",plan_type:column==0 ? "plus":"pro",
                         primary:WindowQuota(used_percent:used.0,window_minutes:300,resets_at:now+8400),
                         secondary:WindowQuota(used_percent:used.1,window_minutes:10080,resets_at:now+397000))
            let card=Card(frame:NSRect(x:CGFloat(column)*(width+12),y:0,width:width,height:height))
            card.preferences=prefs
            card.appearance=column==0 ? light:dark
            card.configure(Sample(stamp:now,quota:q,id:"demo",finished:now),placement:normal)
            let expected=column==0 ? "Plus套餐" : "Pro"
            precondition(usageTitle(q.plan_type)==expected)
            let label=card.accessibilityLabel() ?? ""
            precondition(label.hasPrefix(expected) && !label.contains("已用"))
            precondition(label.components(separatedBy:"剩余").count==3)
            precondition(label.components(separatedBy:"后重置").count==3)
            precondition(card.style==(column==0 ? .blossom:.lunar))
            examples.addSubview(card)
        }
        prefs.removePersistentDomain(forName:name)
        print("PASS Plus and Pro titles, missing plan fallback, remaining labels only")
        let preview=NSPanel(contentRect:examples.bounds,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        preview.isOpaque=false;preview.backgroundColor = .clear;preview.contentView=examples
        let bitmap=examples.bitmapImageRepForCachingDisplay(in:examples.bounds)!
        examples.cacheDisplay(in:examples.bounds,to:bitmap)
        try! bitmap.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent("余量配色.png"))
        print("PASS remaining color thresholds 0...19, 20...39, 40...100")
        func event(_ p:[String:Any],_ ts:Double)->Data{
            let e:[String:Any]=["type":"event_msg","timestamp":iso.string(from:Date(timeIntervalSince1970:ts)),"payload":p]
            return try! JSONSerialization.data(withJSONObject:e)+Data([10])
        }
        let fields:[String:Any]=["limit_id":"codex","plan_type":"plus",
          "primary":["used_percent":92,"window_minutes":300,"resets_at":now+8400],
          "secondary":["used_percent":14,"window_minutes":10080,"resets_at":now+397000]]
        let token:[String:Any]=["type":"token_count","rate_limits":fields]
        let end:[String:Any]=["type":"task_complete","turn_id":"test","root_turn_id":"test","started_at":now-10]
        let start:[String:Any]=["type":"task_started","turn_id":"test"]
        let bad:[String:Any]=["type":"task_complete","turn_id":"child","root_turn_id":"test"]
        func save(_ d:Data){try! d.write(to:file)}
        save(event(token,now-300)+event(end,now-300))
        precondition(recentQuota(in:dir)?.quota?.plan_type=="plus" && readCompletion(file,since:now)==nil)
        save(event(start,now-5)+event(token,now-2)+event(start,now))
        precondition(abs((recentQuota(in:dir)?.stamp ?? 0)-(now-2))<0.01)
        save(event(token,now-8*86400))
        precondition(recentQuota(in:dir)==nil)
        save(event(token,now)+event(bad,now));precondition(readCompletion(file,since:now-1)==nil)
        save(event(token,now)+event(start,now)+event(end,now));precondition(readCompletion(file,since:now-1)?.quota==nil)
        save(event(token,now)+event(end,now));precondition(readCompletion(file,since:now+1)==nil)
        save(event(start,now));precondition(readCompletion(file,since:now-1)==nil)
        precondition(!WindowQuota(used_percent:90,window_minutes:300,resets_at:now-1).valid(at:now))
        observer=Observer(dir)
        var signals=[Signal]()
        observer?.motion={signals.append($0)}
        var count=0
        observer?.completed={ [weak self] s in
            guard let self=self else{return}
            count+=1;precondition(count==1)
            precondition(signals==[.start("test"),.end("test",false)])
            precondition(s.quota?.primary?.used_percent==92 && s.quota?.secondary?.used_percent==14)
            self.snapshot=s
            self.presentCard(refresh:false)
            guard let window=self.panel, let v=window.contentView else{fatalError("No test panel")}
            precondition(window.isVisible && !window.isKeyWindow)
            if let placement=self.anchor.placement(){
                precondition(window.frame==placement.frame)
                print("Live anchored frame",window.frame,"tip",placement.pointer ?? -1,"below",placement.below)
            }
            let bm=v.bitmapImageRepForCachingDisplay(in:v.bounds)!
            v.cacheDisplay(in:v.bounds,to:bm)
            try! bm.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent("示例.png"))
            let initial=self.expiry!
            precondition(abs(initial.fireDate.timeIntervalSinceNow-5)<0.35)
            if self.anchor.motionCenter != nil {
                let original=window.frame
                self.headOccupied=true
                DispatchQueue.main.asyncAfter(deadline:.now()+0.28){
                    precondition(window.frame.width==width+tip && v.bounds.size==window.frame.size && self.expiry===initial)
                    precondition(window.frame==self.anchor.placement(occupied:true)?.frame)
                    print("Live side frame",window.frame)
                    self.headOccupied=false
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+0.61){
                    precondition(window.frame==original && v.bounds.size==original.size && self.expiry===initial)
                    print("PASS live top -> side -> top without restarting timer or replacing panel")
                }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.8) {
                precondition(!input(.leftMouseDown) && input(.leftMouseUp))
                self.presentCard()
                precondition(!initial.isValid && self.panel?.isVisible==true && !window.isVisible)
                precondition(self.countdownTimer?.isValid==true)
                guard let live=self.panel?.contentView as? Card else{fatalError("No countdown card")}
                let t=Date().timeIntervalSince1970
                let expiring=Limits(limit_id:"codex",plan_type:"plus",
                    primary:WindowQuota(used_percent:78,window_minutes:300,resets_at:t+1.6),
                    secondary:WindowQuota(used_percent:47,window_minutes:10080,resets_at:t+3.1))
                let tempPrefs=UserDefaults(suiteName:name)!
                live.preferences=tempPrefs
                let deadline=self.expiry
                var requests=0
                self.testFetch={finish in
                    requests+=1
                    let turn=requests
                    precondition(turn<=2 && self.expiry===deadline)
                    // A selection during a read must keep both the deadline and the in-flight request.
                    let items=live.appearanceMenu().items.first{$0.title=="匹配桌宠"}!.submenu!
                    items.items[1].submenu!.performActionForItem(at:turn-1)
                    precondition(live.profile == (turn==1 ? .a:.b2))
                    precondition(self.schedule.busy && self.expiry===deadline && requests==turn)
                    let reading=live.accessibilityLabel() ?? ""
                    precondition(reading.contains("预计剩余 100%") && reading.contains("已重置"))
                    precondition(reading.contains(turn==1 ? "剩余 53%":"剩余 98%"))
                    let image=live.bitmapImageRepForCachingDisplay(in:live.bounds)!
                    live.cacheDisplay(in:live.bounds,to:image)
                    try! image.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent("重置-\(turn).png"))
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                        let q=Limits(limit_id:"codex",plan_type:"plus",
                            primary:turn==1 ? WindowQuota(used_percent:2,window_minutes:300,resets_at:t+18000):nil,
                            secondary:turn==2 ? WindowQuota(used_percent:1,window_minutes:10080,resets_at:t+604800):nil)
                        finish(q)
                    }
                }
                self.snapshot=Sample(stamp:t,quota:expiring,id:"tick",finished:t)
                self.scheduleQuota()
                precondition(live.accessibilityLabel()?.contains("2秒后重置")==true)
                DispatchQueue.main.asyncAfter(deadline:.now()+1.3){
                    precondition(live.accessibilityLabel()?.contains("1秒后重置")==true)
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+2.6){
                    let label=live.accessibilityLabel() ?? ""
                    precondition(requests==1 && label.contains("剩余 98%") && label.contains("剩余 53%"))
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+4.2){
                    let label=live.accessibilityLabel() ?? ""
                    precondition(requests==2 && label.contains("剩余 98%") && label.contains("剩余 99%"))
                    precondition(self.panel?.contentView===live && self.expiry===deadline && self.quotaTimer?.isValid==true)
                    tempPrefs.removePersistentDomain(forName:name)
                    print("PASS profile change during read, 5h and weekly boundaries, real timer, immediate bar, fresh in-place update, partial replies, fixed 5s expiry")
                }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+5.2) {
                precondition(self.panel?.isVisible==true)
            }
            try! FileHandle(forWritingTo:file).close()
            let append=try! FileHandle(forWritingTo:file);append.seekToEndOfFile();append.write(Data([10]));try! append.close()
            DispatchQueue.main.asyncAfter(deadline:.now()+6.2){
                precondition(self.panel==nil && self.expiry==nil && self.follow==nil && self.countdownTimer==nil)
                precondition(count==1);print("PASS FSEvents, completion, quota, no stale window, no cross-turn, child filtered, deduplicated, non-activating panel, click, drag, ctrl, hold, foreign window, empty state, 5s expiry and restart")
                app.terminate(nil)
            }
        }
        precondition(observer!.begin())
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6) {
            let t=Date().timeIntervalSince1970
            save(event(start,t)+event(token,t)+event(end,t))
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+12){fputs("No completion event\n",stderr);exit(3)}
    }
}
let delegate=Agent()
app.setActivationPolicy(.accessory)
app.delegate=delegate
app.run()
