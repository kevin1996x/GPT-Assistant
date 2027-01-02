import AppKit
import CoreServices
import Foundation
import OSLog
import UserNotifications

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
func recordTail(_ url:URL,root:URL?=nil,requireCompletion:Bool,header:((Data)->Void)?=nil) -> Data? {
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
    if let header {
        if length==end {
            if let nl=tail.firstIndex(of:10),nl<65536 {header(Data(tail[..<nl]))}
        } else if (try? f.seek(toOffset:0)) != nil,let first=try? f.read(upToCount:65536),let nl=first.firstIndex(of:10) {
            header(Data(first[..<nl]))
        }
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
    var lifecycle=MotionReader()
    guard let tail=recordTail(url,root:root,requireCompletion:true,header:{
        _=lifecycle.parse($0,since:.infinity)
    }) else{return nil}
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
            completed=timeOf(event.timestamp)
            guard completed>=since,let turn=p.turn_id,!turn.isEmpty,
                  lifecycle.validatesCompletion(turn,root:p.root_turn_id,preceding:tail[..<line.startIndex]) else{return nil}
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
    var tokenChanged: ((TokenBatchSnapshot)->Void)?
    private var tokenBook=TokenBatchBook()
    private var tokenEnabled=false
    private var tokenSince=Date().timeIntervalSince1970
    func setTokenEnabled(_ enabled:Bool){
        guard tokenEnabled != enabled else{return}
        tokenEnabled=enabled;tokenSince=Date().timeIntervalSince1970;tokenBook.clear()
        stopPolling()
        for key in Array(readers.keys) {
            readers[key]?.resetTokenTracking()
            if enabled,readers[key]?.activeTurn==true {followAppends(key)}
        }
        tokenChanged?(tokenSnapshot())
    }
    func tokenSnapshot(now:Double=Date().timeIntervalSince1970)->TokenBatchSnapshot {tokenBook.snapshot(at:now)}
    private var readers=[String:MotionReader]()
    // FSEvents may deliver creation but no subsequent writes until the
    // producer closes its fd. Probe only known paths, on the same main queue
    // as changed(), with no directory scans or second accounting cursor.
    private var pollTimer:Timer?
    private var probes=[(path:String,until:Double)]()
    private func stopPolling(){
        pollTimer?.invalidate();pollTimer=nil;probes.removeAll()
    }
    private func followAppends(_ path:String){
        guard tokenEnabled,let reader=readers[path] else{return}
        probes.removeAll{$0.path==path}
        // Briefly cover file creation before the first complete start row.
        let lifetime:Double=reader.activeTurn ? 3600:30
        probes.append((path,ProcessInfo.processInfo.systemUptime+lifetime))
        guard pollTimer==nil else{return}
        let timer=Timer(timeInterval:1,repeats:true){[weak self] _ in self?.pollAppends()}
        timer.tolerance=0.1
        pollTimer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    private func pollAppends(){
        let now=ProcessInfo.processInfo.systemUptime
        for _ in 0..<min(4,probes.count) {
            guard tokenEnabled,!probes.isEmpty else{break}
            let probe=probes.removeFirst()
            guard probe.until>now,let reader=readers[probe.path] else{continue}
            let file=URL(fileURLWithPath:probe.path)
            if pending[probe.path]==nil,reader.sizeChanged(file,root:folder) {
                consume(file)
            } else {probes.append(probe)}
        }
        if probes.isEmpty {stopPolling()}
    }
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
    func changed(_ rawPath:String) {
        let file=URL(fileURLWithPath:rawPath).standardizedFileURL
        let path=file.path
        guard path.hasPrefix(folder.path+"/"),file.lastPathComponent.hasPrefix("rollout-"),file.pathExtension=="jsonl" else{return}
        if pending[path] != nil {return}
        if pending.count>=128 {if tokenEnabled {tokenBook.noteGap();tokenChanged?(tokenSnapshot())};return}
        let token=generation
        let work=DispatchWorkItem { [weak self] in
            guard let self=self,self.generation==token else{return}
            self.pending[path]=nil
            self.consume(file)
        }
        pending[path]=work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.38,execute:work)
    }
    private func consume(_ file:URL) {
        let path=file.path
        if motion != nil || tokenChanged != nil {
            if readers.count>=128,readers[path]==nil,let old=readers.keys.first {
                if tokenEnabled,let report=readers[old]?.endTokenTracking(at:Date().timeIntervalSince1970) {tokenBook.accept(report)}
                probes.removeAll{$0.path==old}
                readers[old]=nil;if tokenEnabled {tokenBook.noteGap()}
            }
            let signals=readers[path,default:MotionReader()].read(file,root:folder,since:max(start,Date().timeIntervalSince1970-30),tokenSince:tokenSince,collectTokens:tokenEnabled,time:timeOf)
            if tokenEnabled {followAppends(path)}
            // Preserve old animation recency separately; all accepted token
            // batches are since opt-in, not delayed task history replays.
            for signal in signals {motion?(signal)}
            if let updates=readers[path]?.drainTokenReports(),!updates.isEmpty {
                for update in updates {tokenBook.accept(update)}
                tokenChanged?(tokenSnapshot())
            }
        }
        guard let sample=readCompletion(file,root:folder,since:max(start,Date().timeIntervalSince1970-30)),!seen.contains(sample.id) else{return}
        seen.append(sample.id)
        if seen.count>100 {seen.removeFirst()}
        completed?(sample)
    }
    func stop(){
        generation+=1;tokenEnabled=false;stopPolling()
        for work in pending.values {work.cancel()}; pending.removeAll();readers.removeAll();seen.removeAll();tokenBook.clear();tokenChanged=nil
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
    var showsSubscriptionDate=false
    static let subscriptionDateRowHeight:CGFloat=22
    var baseHeight:CGFloat {frame.height-(showsSubscriptionDate ? Self.subscriptionDateRowHeight:0)}

    /// Keep the exact established quota-only placement as the fallback.
    /// The additional row must fit without crossing the pet, native message,
    /// visible screen boundary, or another utility; don't shift to a new side.
    func addingSubscriptionDate(visible:NSRect,auxiliary:[NSRect],pet:NSRect?=nil,
                                nativeMessageCenter:NSPoint?=nil,wanted:Bool,
                                physical:NSRect?=nil,dockStripClear:((NSRect)->Bool)?=nil)->Placement {
        guard wanted,!showsSubscriptionDate else{return self}
        let extra=Self.subscriptionDateRowHeight
        let safe=visible.insetBy(dx:7,dy:7)
        // For a vertical bubble, grow away from its pointer facing the pet.
        // Side bubbles grow down first, then up if there is safe space.
        let directions:[Bool]=side != 0 ? [false,true]:(pointer == nil ? [true,false]:[!below])
        var origins=directions.map{$0 ? frame.minY:frame.minY-extra}
        if side != 0 {
            // A low pet often leaves exactly enough room if the date growth
            // is shifted a few points back from the physical bottom margin.
            // Neither pure down nor pure up found this legal interior slot.
            let h=frame.height+extra
            let ceiling=min(safe.maxY,nativeMessageCenter.map{$0.y+64} ?? safe.maxY)
            for floorY in [safe.minY,physical.map{$0.minY+7}].compactMap({$0}) {
                let smallest=frame.minY-extra
                let adjusted=max(floorY,min(smallest,ceiling-h))
                if abs(adjusted-smallest)<=12 && !origins.contains(adjusted) {origins.append(adjusted)}
            }
        }
        for y in origins {
            let expanded=NSRect(x:frame.minX,y:y,width:frame.width,height:frame.height+extra)
            guard pet.map({!expanded.intersects($0)}) ?? true,
                  nativeMessageCenter.map({Self.clearOfNativeMessage(expanded,center:$0)}) ?? true,
                  AuxiliaryCardClearance.allows(expanded,frames:auxiliary) else{continue}
            if !safe.contains(expanded) {
                guard side != 0,let physical,visible.minY>physical.minY,
                      physical.insetBy(dx:7,dy:7).contains(expanded),
                      expanded.minX>=safe.minX,expanded.maxX<=safe.maxX,
                      expanded.maxY<=safe.maxY,expanded.minY<safe.minY,
                      dockStripClear?(expanded)==true else{continue}
            }
            // Keep absolute tip position true, including the small interior
            // translation. Vertical head/below layouts retain the x pointer.
            let adjusted=side != 0 ? pointer.map{$0+expanded.maxY-frame.maxY}:pointer
            if side != 0,let adjusted,adjusted<20 || adjusted>expanded.height-20 {continue}
            return Placement(frame:expanded,below:below,pointer:adjusted,side:side,showsSubscriptionDate:true)
        }
        return self
    }

    /// Bounded conservative sampling of just the proposed side card's
    /// intersection with the bottom reserved strip, including its 7pt margin.
    /// A full-screen transparent Dock surface proves neither occupancy nor
    /// emptiness; its actual point hits must be checked. Credible smaller
    /// Dock rectangles are rejected geometrically before sampling.
    static func dateDockProbePoints(expanded:NSRect,visible:NSRect,physical:NSRect,
                                    dockSurfaces:[NSRect])->[NSPoint]? {
        guard visible.minY>physical.minY,!dockSurfaces.isEmpty,
              physical.insetBy(dx:7,dy:7).contains(expanded) else{return nil}
        let margin=expanded.insetBy(dx:-7,dy:-7)
        var hasBottomEvidence=false
        for dock in dockSurfaces {
            guard dock.minX.isFinite,dock.minY.isFinite,dock.width.isFinite,dock.height.isFinite,
                  dock.width>0,dock.height>0 else{return nil}
            guard dock.intersects(physical) else{continue}
            if dock.minY<visible.minY && dock.maxY>physical.minY {hasBottomEvidence=true}
            let wholeScreen=dock.insetBy(dx:-1,dy:-1).contains(physical)
            if !wholeScreen && dock.intersects(margin) {return nil}
        }
        guard hasBottomEvidence else{return nil}
        let minX=max(physical.minX+0.5,margin.minX),maxX=min(physical.maxX-0.5,margin.maxX)
        let minY=max(physical.minY+0.5,margin.minY),maxY=min(visible.minY-0.5,margin.maxY)
        guard maxX>minX,maxY>minY else{return nil}
        let nx=max(1,Int(ceil((maxX-minX)/12))),ny=max(1,Int(ceil((maxY-minY)/12)))
        guard nx<64,ny<64,(nx+1)*(ny+1)<=512 else{return nil}
        return (0...nx).flatMap{i in (0...ny).map{j in
            NSPoint(x:minX+(maxX-minX)*CGFloat(i)/CGFloat(nx),y:minY+(maxY-minY)*CGFloat(j)/CGFloat(ny))
        }}
    }

    /// Use the same top-level hit test before and after the card is shown.
    /// Only skip the exact card window, never all windows above it. AppKit may
    /// return a foreign higher window even while our own panel is visible.
    static func hitExcludingCard(_ card:Int,hit:(Int)->Int)->Int {
        let top=hit(0)
        guard card>0,top==card else{return top}
        let under=hit(card)
        return under==card ? -1:under
    }

    /// Date display is subordinate to the actual pet anchor and safe geometry.
    /// No detached or horizontal-quota candidate is allowed. Re-validation
    /// of a previous nearby complete card never substitutes stale Dock proof.
    func preferredSubscriptionDate(visible:NSRect,auxiliary:[NSRect],pet:NSRect?=nil,
                                   nativeMessageCenter:NSPoint?=nil,wanted:Bool,
                                   physical:NSRect?=nil,dockStripClear:((NSRect)->Bool)?=nil,
                                   previous:Placement?=nil)->Placement {
        guard wanted,baseHeight != compactHeight else{return self}
        if let previous,previous.showsSubscriptionDate,previous.side==side,previous.below==below,
           previous.frame.minX==frame.minX,previous.frame.width==frame.width,
           previous.baseHeight==baseHeight,let original=pointer,let existing=previous.pointer,
           (side != 0 ? abs((frame.maxY-original)-(previous.frame.maxY-existing))<0.1:abs(original-existing)<0.1),
           abs(previous.frame.minY-frame.minY)<=Self.subscriptionDateRowHeight+12 {
            let safe=visible.insetBy(dx:7,dy:7)
            if (pet.map{!previous.frame.intersects($0)} ?? true) &&
                (nativeMessageCenter.map{Self.clearOfNativeMessage(previous.frame,center:$0)} ?? true) &&
                AuxiliaryCardClearance.allows(previous.frame,frames:auxiliary) {
                if safe.contains(previous.frame) {return previous}
                if side != 0,let physical,visible.minY>physical.minY,
                    physical.insetBy(dx:7,dy:7).contains(previous.frame),
                    previous.frame.minX>=safe.minX,previous.frame.maxX<=safe.maxX,
                    previous.frame.maxY<=safe.maxY,previous.frame.minY<safe.minY,
                    dockStripClear?(previous.frame)==true {return previous}
            }
        }
        return addingSubscriptionDate(visible:visible,auxiliary:auxiliary,pet:pet,
            nativeMessageCenter:nativeMessageCenter,wanted:true,physical:physical,dockStripClear:dockStripClear)
    }

    static func dateDockHitIsClear(number:Int,layer:Int?,dockLevel:Int)->Bool {
        if number==0 {return true}
        guard number>0,let layer else{return false}
        return layer<dockLevel
    }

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
    static func clearOfNativeMessage(_ frame:NSRect,center:NSPoint)->Bool {
        let message=NSRect(x:center.x-406,y:center.y+68,width:812,height:840)
        let body=NSRect(x:center.x-65,y:center.y-71,width:130,height:142)
        return !frame.intersects(message) && !frame.intersects(body)
    }
    /// Keep all native message-avoidance cards attached to the actual pet.
    /// A vertical 5h/7d card either fits near its side/below with a real
    /// pointer or is not shown. Never send it to a distant screen corner.
    static func safeNextTo(_ center:NSPoint,visible:NSRect,display:NSRect?=nil,
                           dockStripClear:((NSRect)->Bool)?=nil)->Placement? {
        let safe=visible.insetBy(dx:7,dy:7),h=sideHeight
        let preferred=center.x>=safe.midX ? -1:1
        let ceiling=min(safe.maxY,center.y+64)
        // Fixed widths avoid per-pixel resizing as mouse and anchor move.
        // Preserve the original vertical card; only narrower *vertical*
        // candidates are allowed where the wide card genuinely cannot fit.
        for w:CGFloat in [width+tip,249,241] {
            for side in [preferred,-preferred] {
                let x=side<0 ? center.x-73-w:center.x+73
                guard x>=safe.minX,x+w<=safe.maxX else{continue}
                func candidate(floorY:CGFloat)->Placement? {
                    let y=max(floorY,max(center.y+25-h,min(floor(center.y+60-h),ceiling-h)))
                    let frame=NSRect(x:x,y:y,width:w,height:h),pointer=frame.maxY-center.y
                    guard frame.maxY<=ceiling,pointer>=25,pointer<=h-25,
                          clearOfNativeMessage(frame,center:center) else{return nil}
                    return Placement(frame:frame,below:false,pointer:pointer,side:side)
                }
                if let normal=candidate(floorY:safe.minY),safe.contains(normal.frame){return normal}
                if let display,visible.minY>display.minY,
                   let low=candidate(floorY:display.minY+7),
                   display.insetBy(dx:7,dy:7).contains(low.frame),
                   low.frame.minY<safe.minY,
                   dockStripClear?(low.frame)==true{return low}
            }
        }
        // On narrow screens the only legitimate alternative is immediately
        // below the pet, not on a remote screen. Never fabricate a pointer.
        let x=min(max(center.x-width/2,safe.minX),safe.maxX-width)
        let p=min(width-25,max(25,center.x-x))
        let below=Placement(frame:NSRect(x:x,y:center.y-73-height,width:width,height:height),below:true,pointer:p)
        if safe.contains(below.frame),abs(x+p-center.x)<=25,clearOfNativeMessage(below.frame,center:center){return below}
        return nil
    }
    /// Independent pet has no native quick-chat message region. Prefer a
    /// centered card above the actual sprite; fall back only for real geometry.
    static func independent(pet:NSRect,visible:NSRect,auxiliary:[NSRect])->Placement? {
        let safe=visible.insetBy(dx:7,dy:7),gap:CGFloat=4
        guard !pet.isEmpty,!safe.isEmpty,safe.width>=width,safe.height>=sideHeight else{return nil}
        let center=NSPoint(x:pet.midX,y:pet.midY)
        let x=min(max((center.x-width/2).rounded(),safe.minX),safe.maxX-width)
        let pointer=min(width-25,max(25,center.x-x))
        let above=Placement(frame:NSRect(x:x,y:pet.maxY+gap,width:width,height:height),below:false,pointer:pointer)
        let below=Placement(frame:NSRect(x:x,y:pet.minY-gap-height,width:width,height:height),below:true,pointer:pointer)
        let w=width+tip,h=sideHeight
        let y=min(max((center.y-h/2).rounded(),safe.minY),safe.maxY-h)
        let sidePointer=min(h-25,max(25,y+h-center.y))
        let left=Placement(frame:NSRect(x:pet.minX-gap-w,y:y,width:w,height:h),below:false,pointer:sidePointer,side:-1)
        let right=Placement(frame:NSRect(x:pet.maxX+gap,y:y,width:w,height:h),below:false,pointer:sidePointer,side:1)
        let sides=center.x>=safe.midX ? [left,right]:[right,left]
        return ([above]+sides+[below]).first { candidate in
            safe.contains(candidate.frame) && !candidate.frame.intersects(pet) &&
                AuxiliaryCardClearance.allows(candidate.frame,frames:auxiliary)
        }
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
    var ownerPID:pid_t?
    var motionCenter:NSPoint?
    var headTarget:NativeHeadTarget? {
        guard let id=windowID,let owner=ownerPID,motionCenter != nil else{return nil}
        return NativeHeadTarget(window:id,owner:owner)
    }
    static func dateDockStripClear(expanded:NSRect,screen:NSScreen,belowWindow:Int)->Bool {
        guard let top=NSScreen.screens.first?.frame.maxY else{return false}
        let dockOwners=Set(NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.dock").map{$0.processIdentifier})
        // The actual point hit can be Finder's full-screen desktop window,
        // which is far below Dock. Excluding desktop elements loses its
        // verified layer and falsely rejects safe geometry after AppKit
        // activation. Keep the complete on-screen ID/layer snapshot; unknown
        // hits are still rejected, and only Dock owner's actual geometry
        // contributes Dock surfaces.
        guard !dockOwners.isEmpty,let list=CGWindowListCopyWindowInfo([.optionOnScreenOnly],0) as? [[String:Any]] else{return false}
        let dockLevel=Int(CGWindowLevelForKey(.dockWindow))
        var layers:[Int:Int]=[:],surfaces:[NSRect]=[]
        for info in list {
            guard let number=info[kCGWindowNumber as String] as? Int,let layer=info[kCGWindowLayer as String] as? Int else{continue}
            layers[number]=layer
            if let owner=info[kCGWindowOwnerPID as String] as? pid_t,dockOwners.contains(owner),layer==dockLevel {
                guard let rect=appKitRect(info,desktopTop:top) else{return false}
                surfaces.append(rect)
            }
        }
        guard let points=Placement.dateDockProbePoints(expanded:expanded,visible:screen.visibleFrame,physical:screen.frame,dockSurfaces:surfaces) else{return false}
        // No pixels, window titles or input are read. Zero means no hittable
        // window at the point. A known layer strictly below Dock also proves
        // Dock is not the top hit; a Dock/high/unknown hit refuses expansion.
        for point in points {
            let number=Placement.hitExcludingCard(belowWindow){NSWindow.windowNumber(at:point,belowWindowWithWindowNumber:$0)}
            guard Placement.dateDockHitIsClear(number:number,layer:layers[number],dockLevel:dockLevel) else{return false}
        }
        return true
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
    mutating func placement(occupied:Bool=false,owners verifiedOwners:[pid_t]?=nil)->Placement? {
        motionCenter=nil
        if demoBundle {windowID=nil;ownerPID=nil;return nil}
        let screens=NSScreen.screens
        guard let main=screens.first else{return nil}
        let owners=verifiedOwners ?? NSRunningApplication.runningApplications(withBundleIdentifier:host).map{$0.processIdentifier}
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
            windowID=nil;ownerPID=nil
            return nil
        }
        windowID=panel[kCGWindowNumber as String] as? CGWindowID
        ownerPID=panel[kCGWindowOwnerPID as String] as? pid_t
        guard !screens.contains(where:{$0.frame.equalTo(canvas)}) else{return nil}
        let center=Self.spriteCenter(canvas)
        guard let screen=screens.first(where:{$0.frame.contains(center)}) else{return nil}
        if Self.isQuickChat(canvas){
            motionCenter=center
            if occupied {return safePlacement()}
        }
        let normal=Placement.layout(center:center,visible:screen.visibleFrame)
        let body=NSRect(x:center.x-65,y:center.y-71,width:130,height:142)
        guard screen.visibleFrame.insetBy(dx:7,dy:7).contains(normal.frame),
              !normal.frame.intersects(body),let pointer=normal.pointer,
              abs(normal.frame.minX+pointer-center.x)<=25 else{return nil}
        return normal
    }
    func safePlacement(excludingCard:Int=0,dockStripClear:((NSRect,NSScreen)->Bool)?=nil)->Placement? {
        guard let center=motionCenter,let screen=NSScreen.screens.first(where:{$0.frame.contains(center)}) else{return nil}
        return Placement.safeNextTo(center,visible:screen.visibleFrame,display:screen.frame,
            dockStripClear:{rect in
                if let dockStripClear {return dockStripClear(rect,screen)}
                return Self.dateDockStripClear(expanded:rect,screen:screen,belowWindow:excludingCard)
            })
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
        case .screen:return "macOS 屏幕录制授权范围较广；本助手仅对已验证桌宠窗口局部进行透明度检测，不保存图像、不采集声音。启用但系统授权或帧不可用时保守侧边显示，明确无消息才回头顶；关闭后立即停止检测。"
        }
    }
    func allowed(_ prefs:UserDefaults)->Bool {StatisticsOptions.isExplicitlyEnabled(prefs.object(forKey:rawValue))}
    // Only the explicit affirmative/negative UI action calls this setter.
    // Removing a non-enabled value first handles Darwin NSNumber(1)==true.
    @discardableResult func writeAllowed(_ value:Bool,_ prefs:UserDefaults)->Bool {
        if value && !allowed(prefs) {prefs.removeObject(forKey:rawValue)}
        prefs.set(value,forKey:rawValue)
        if !value && allowed(prefs) {prefs.removeObject(forKey:rawValue)}
        return allowed(prefs)
    }
}
final class Card:NSView {
    override var isFlipped:Bool {true}
    var dismiss:(()->Void)?
    var profileChanged:((PetProfile)->Void)?
    var appearanceChanged:(()->Void)?
    var showCardFromMenu:(()->Void)?
    var quitFromMenu:(()->Void)?
    var overrideRunMode:RunMode?
    var hostNote:String?
    var canToggleStatusIcon=true
    var profile:PetProfile {PetProfile.read(preferences)}
    var presentationChanged:(()->Void)?
    var updateCheck:(()->Void)?
    var updateToggle:(()->Void)?
    var updateTitle:(()->String?)?
    var publicTool:((PublicUtility)->Void)?
    var publicReminder:((PublicUtility)->Void)?
    var resetManualConsentChanged:(()->Void)?
    var aboutPrompt:(()->Void)?
    var cardHelpPrompt:((String)->Void)?
    var runModeChanged:((RunMode)->Void)?
    var statusIconChanged:(()->Void)?
    var tokenProvider:(()->TokenBatchSnapshot?)?
    var metricDisplayChanged:(()->Void)?
    var subscriptionDateDisplayChanged:(()->Void)?
    var subscriptionDateProvider:(()->SubscriptionDate?)?
    private var displayedSubscriptionDate:SubscriptionDateCardPresentation?
    var showTokenChart:(()->Void)?
    var showTokenDetails:(()->Void)?
    var statisticsChanged:((StatisticsFeature)->Void)?
    private var tokenSnapshot:TokenBatchSnapshot?
    var privacyChanged:((PrivacyFeature,Bool)->Void)?
    var screenRecovery:(()->Void)?
    private var screenPermissionPending:Bool {
        PrivacyFeature.screen.allowed(preferences) && preferences.string(forKey:"headAreaStatus")=="permissionNeeded"
    }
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
    // Only the offline self-test injects this palette; production cards
    // always resolve the actual pet and selected appearance as before.
    fileprivate var fixtureStyle:BubbleStyle?
    var style:BubbleStyle {fixtureStyle ?? profile.theme(mode,for:effectiveAppearance)}
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override func mouseDown(with event:NSEvent){
        if event.modifierFlags.contains(.control) {openMenu(event)} else {dismiss?()}
    }
    override func rightMouseDown(with event:NSEvent){openMenu(event)}
    func reloadMenuPreferences(){mode=AppearanceMode.read(preferences);updateTime();needsDisplay=true}
    func appearanceMenu()->NSMenu {
        let menu=NSMenu(title:"RemiMate")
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
            let pending=feature == .screen && feature.allowed(preferences) && preferences.string(forKey:"headAreaStatus")=="permissionNeeded"
            let item=items.addItem(withTitle:pending ? "消息避让（待系统授权）":feature.label,action:#selector(togglePrivacy(_:)),keyEquivalent:"")
            item.target=self;item.representedObject=feature.rawValue
            item.state=feature.allowed(preferences) ? .on:.off
        }
        // Separate scopes still require their own consent. Mouse consent is
        // integrated with the click trigger; screen detection is optional.
        addPrivacy(.online,to:privacy)
        addPrivacy(.sessions,to:privacy)
        addPrivacy(.screen,to:privacy)
        let resetConsent=privacy.addItem(withTitle:ResetManualConsent.label,action:#selector(toggleResetManualConsent),keyEquivalent:"")
        resetConsent.target=self;resetConsent.state=ResetManualConsent.allowed(preferences) ? .on:.off
        resetConsent.isEnabled=resetManualConsentChanged != nil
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
        let running=NSMenu(title:"运行方式");running.autoenablesItems=false
        for mode in RunMode.allCases {
            let item=running.addItem(withTitle:mode.label,action:#selector(selectRunMode(_:)),keyEquivalent:"")
            item.target=self;item.representedObject=mode.rawValue
            item.state=(overrideRunMode ?? RunMode.read(preferences))==mode ? .on:.off
            item.isEnabled=runModeChanged != nil
        }
        menu.addItem(withTitle:running.title,action:nil,keyEquivalent:"").submenu=running
        if (overrideRunMode ?? RunMode.read(preferences)) == .independent {
            let icon=menu.addItem(withTitle:"显示菜单栏图标",action:#selector(toggleStatusIcon),keyEquivalent:"")
            icon.target=self;icon.state=StatusIconPreference.hidden(preferences) ? .off:.on
            icon.isEnabled=statusIconChanged != nil && canToggleStatusIcon
        }
        let metricsMenu=NSMenu(title:"用量卡显示");metricsMenu.autoenablesItems=false
        for metric in TaskMetric.allCases {
            let item=metricsMenu.addItem(withTitle:metric.label,action:#selector(toggleTaskMetric(_:)),keyEquivalent:"")
            item.target=self;item.representedObject=metric.rawValue;item.state=metric.enabled(preferences) ? .on:.off
            item.isEnabled=metricDisplayChanged != nil
        }
        let dateDisplay=metricsMenu.addItem(withTitle:"套餐日期",action:#selector(toggleSubscriptionDateDisplay),keyEquivalent:"")
        dateDisplay.target=self
        dateDisplay.state=SubscriptionDateCardPreference.enabled(preferences) ? .on:.off
        menu.addItem(withTitle:metricsMenu.title,action:nil,keyEquivalent:"").submenu=metricsMenu
        let statsMenu=NSMenu(title:"统计与套餐");statsMenu.autoenablesItems=false
        let options=StatisticsOptions.read(preferences)
        for feature in StatisticsFeature.allCases where feature != .taskUsage {
            let item=statsMenu.addItem(withTitle:feature.label,action:#selector(toggleStatistic(_:)),keyEquivalent:"")
            item.target=self;item.representedObject=feature.rawValue;item.state=options[feature] ? .on:.off
            item.isEnabled=statisticsChanged != nil
        }
        statsMenu.addItem(.separator())
        let stats=statsMenu.addItem(withTitle:"查看统计与套餐…",action:#selector(openTokenChart),keyEquivalent:"")
        stats.target=self;stats.isEnabled=showTokenChart != nil
        let tokenDetail=statsMenu.addItem(withTitle:"查看 Token 详情…",action:#selector(openTokenDetails),keyEquivalent:"");tokenDetail.target=self;tokenDetail.isEnabled=showTokenDetails != nil
        if options.taskUsage,!TaskMetric.selected(preferences).isEmpty,let metrics=tokenProvider?(),!metrics.details.isEmpty {
            let detail=NSMenu(title:"本次任务明细");detail.autoenablesItems=false
            for task in metrics.details {
                let item=detail.addItem(withTitle:task.text(TaskMetric.selected(preferences)),action:nil,keyEquivalent:"");item.isEnabled=false
            }
            let note=detail.addItem(withTitle:"缓存与推理不重复计 · 非套餐扣减",action:nil,keyEquivalent:"");note.isEnabled=false
            metricsMenu.addItem(withTitle:detail.title,action:nil,keyEquivalent:"").submenu=detail
        }
        menu.addItem(withTitle:statsMenu.title,action:nil,keyEquivalent:"").submenu=statsMenu
        let publicMenu=NSMenu(title:"服务与工具");publicMenu.autoenablesItems=false
        for utility in PublicUtility.allCases {
            let item=publicMenu.addItem(withTitle:utility.label,action:#selector(openPublicTool(_:)),keyEquivalent:"")
            item.target=self;item.representedObject=utility.rawValue;item.isEnabled=publicTool != nil
        }
        publicMenu.addItem(.separator())
        for utility in PublicUtility.allCases {
            guard let title=utility.reminderLabel else{continue}
            let item=publicMenu.addItem(withTitle:title,action:#selector(togglePublicReminder(_:)),keyEquivalent:"")
            item.target=self;item.representedObject=utility.rawValue;item.state=utility.reminderEnabled(preferences) ? .on:.off
            item.isEnabled=publicReminder != nil
        }
        menu.addItem(withTitle:publicMenu.title,action:nil,keyEquivalent:"").submenu=publicMenu
        let updates=NSMenu(title:"软件更新");updates.autoenablesItems=false
        let title=updateTitle?().map{"检查更新（"+$0+"）"} ?? "检查更新…"
        let check=updates.addItem(withTitle:title,action:#selector(checkUpdate),keyEquivalent:"")
        check.target=self;check.isEnabled=updateCheck != nil
        let automatic=updates.addItem(withTitle:"自动检查更新",action:#selector(toggleUpdateCheck),keyEquivalent:"")
        automatic.target=self;automatic.isEnabled=updateToggle != nil
        automatic.state=preferences.bool(forKey:UpdateCheckPolicy.enabledKey) ? .on:.off
        menu.addItem(withTitle:updates.title,action:nil,keyEquivalent:"").submenu=updates
        menu.addItem(.separator())
        let about=menu.addItem(withTitle:"关于 RemiMate",action:#selector(showAbout),keyEquivalent:"")
        about.target=self
        // Six consistent top-level groups. Move the actual action objects,
        // preserving representedObject, checkmarks, consent and callbacks.
        let grouped=NSMenu(title:"RemiMate");grouped.autoenablesItems=false
        func attach(_ child:NSMenu){
            if let item=menu.items.first(where:{$0.submenu===child}){item.submenu=nil}
            grouped.addItem(withTitle:child.title,action:nil,keyEquivalent:"").submenu=child
        }
        func move(_ item:NSMenuItem,to target:NSMenu){item.menu?.removeItem(item);target.addItem(item)}
        func group(_ title:String)->NSMenu {let m=NSMenu(title:title);m.autoenablesItems=false;return m}
        let appearance=group("外观与桌宠")
        for item in Array(menu.items.prefix(AppearanceMode.allCases.count)){move(item,to:appearance)}
        appearance.addItem(.separator())
        if let item=menu.items.first(where:{$0.submenu===profiles}){move(item,to:appearance)}
        attach(appearance)
        let usage=group("用量卡")
        if showCardFromMenu != nil {let item=usage.addItem(withTitle:"显示用量卡",action:#selector(openUsageCard),keyEquivalent:"");item.target=self;usage.addItem(.separator())}
        for item in Array(metricsMenu.items){move(item,to:usage)}
        usage.addItem(.separator())
        if let item=menu.items.first(where:{$0.submenu===display}){move(item,to:usage)}
        let helpItem=usage.addItem(withTitle:"用量卡说明…",action:#selector(showCardHelp),keyEquivalent:"")
        helpItem.target=self
        attach(usage);attach(statsMenu);attach(publicMenu);attach(privacy)
        let operation=group("运行与更新")
        for item in Array(running.items){move(item,to:operation)}
        if let item=menu.items.first(where:{$0.title=="显示菜单栏图标"}){move(item,to:operation)}
        if let note=hostNote {let item=operation.addItem(withTitle:note,action:nil,keyEquivalent:"");item.isEnabled=false}
        operation.addItem(.separator())
        if let item=menu.items.first(where:{$0.submenu===updates}){move(item,to:operation)}
        attach(operation)
        grouped.addItem(.separator());move(about,to:grouped)
        if quitFromMenu != nil {let quit=grouped.addItem(withTitle:"退出 RemiMate",action:#selector(quitAppFromMenu),keyEquivalent:"");quit.target=self}
        return grouped
    }
    @objc private func openUsageCard(){showCardFromMenu?()}
    @objc private func showCardHelp(){
        updateTime()
        let explanation=accessibilityHelp() ?? "额度与 Token 统计仅供参考。"
        if let cardHelpPrompt {cardHelpPrompt(explanation);return}
        let alert=NSAlert();alert.messageText="用量卡说明";alert.informativeText=explanation
        alert.addButton(withTitle:"好");alert.runModal()
    }
    @objc private func quitAppFromMenu(){quitFromMenu?()}
    @objc private func toggleStatusIcon(){statusIconChanged?()}
    @objc private func toggleResetManualConsent(){resetManualConsentChanged?()}
    @objc private func openPublicTool(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let utility=PublicUtility(rawValue:raw) else{return}
        publicTool?(utility)
    }
    @objc private func togglePublicReminder(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let utility=PublicUtility(rawValue:raw),utility.reminderKey != nil else{return}
        publicReminder?(utility)
    }
    @objc private func openTokenChart(){showTokenChart?()}
    @objc private func openTokenDetails(){showTokenDetails?()}
    @objc private func toggleSubscriptionDateDisplay(){
        SubscriptionDateCardPreference.toggle(preferences)
        subscriptionDateDisplayChanged?()
        updateTime()
    }
    @objc private func toggleTaskMetric(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let metric=TaskMetric(rawValue:raw) else{return}
        TaskMetric.toggle(metric,preferences);metricDisplayChanged?();updateTime()
    }
    @objc private func toggleStatistic(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let feature=StatisticsFeature(rawValue:raw) else{return}
        statisticsChanged?(feature)
    }
    @objc private func selectRunMode(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let mode=RunMode(rawValue:raw) else{return}
        runModeChanged?(mode)
    }
    @objc private func showAbout(){
        if let aboutPrompt=aboutPrompt {aboutPrompt();return}
        let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
        let build=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? ""
        let alert=NSAlert()
        alert.messageText="RemiMate"
        alert.informativeText="版本 \(version) · 构建 \(build)\n独立 Codex 桌宠助手，非 OpenAI 官方项目。"
        alert.addButton(withTitle:"好")
        alert.runModal()
    }
    @objc private func checkUpdate(){updateCheck?()}
    @objc private func toggleUpdateCheck(){updateToggle?()}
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
        if feature == .screen && screenPermissionPending {
            screenRecovery?();return
        }
        let enabling = !feature.allowed(preferences)
        if enabling && !requestConsent(feature) {return}
        let actual=feature.writeAllowed(enabling,preferences)
        privacyChanged?(feature,actual)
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
            let actual=PrivacyFeature.mouse.writeAllowed(enabled,preferences)
            settings.click=actual
            settings.save(preferences)
            privacyChanged?(.mouse,actual)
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
        appearanceChanged?();needsDisplay=true
    }
    override func viewDidChangeEffectiveAppearance(){
        super.viewDidChangeEffectiveAppearance()
        needsDisplay=true
    }
    func place(_ p:Placement){
        let dateGeometryChanged=(placement?.showsSubscriptionDate ?? false) != p.showsSubscriptionDate
        placement=p;needsDisplay=true
        if dateGeometryChanged {updateTime()}
    }
    func configure(_ snapshot:Sample?,placement:Placement) {
        mode=AppearanceMode.read(preferences)
        sample=snapshot
        place(placement)
        // The old native tooltip creates another transient high-level window
        // on mouse hover. It must not interfere with card/Dock placement.
        toolTip=nil
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityHelp("右键单击匹配桌宠或切换气泡外观，左键单击关闭")
        updateTime()
    }
    func updateTime(){
        let now=Date().timeIntervalSince1970
        let snapshot=sample
        tokenSnapshot=TaskMetric.selected(preferences).isEmpty ? nil:tokenProvider?()
        let date:SubscriptionDate?
        if placement?.showsSubscriptionDate==true {
            if let provider=subscriptionDateProvider {date=provider()}
            else {date=SubscriptionDateStore(defaults:preferences).cardDate()}
        } else {date=nil}
        displayedSubscriptionDate=date?.cardPresentation(now:Date(timeIntervalSince1970:now))
        var summary=[usageTitle(snapshot?.quota?.plan_type)]
        if let snapshot=snapshot {
            let formatter=DateFormatter();formatter.dateFormat="HH:mm"
            summary.append((snapshot.live ? "最近联网查询":"本地记录，账户未确认")+" "+formatter.string(from:Date(timeIntervalSince1970:snapshot.stamp)))
        }
        for q in [snapshot?.quota?.primary,snapshot?.quota?.secondary].compactMap({$0}){
            if q.valid(at:now),let used=q.used_percent {
                summary.append("\(q.label)剩余 \(100-Int(min(100,used).rounded()))%，\(q.countdown(at:now))，\(q.resetTime(at:now))")
            } else if q.estimated(at:now) {
                summary.append("\(q.label)已重置，\(q.balanceLabel(at:now,delayed:delayed))，\(delayed ? "稍后自动重试":"正在同步")")
            }
        }
        if let token=tokenSnapshot {summary.append(token.explanation(TaskMetric.selected(preferences)))}
        if let entered=displayedSubscriptionDate {summary.append("手动套餐日期："+entered.text)}
        if screenPermissionPending {summary.append("消息避让待录屏授权，暂时侧边显示；右键数据与隐私重新授权")}
        let baseHelp="本地历史记录不确认当前账号；联网额度显示最近一次成功查询结果。右键选择额度来源、点击卡片触发方式与隐私权限。"
        let help=baseHelp+(screenPermissionPending ? "\n消息避让待录屏授权，暂时侧边显示。右键「数据与隐私 → 消息避让」重新授权。":"")+(tokenSnapshot.map{"\n"+$0.explanation(TaskMetric.selected(preferences))} ?? "")
        let fullHelp=help+(displayedSubscriptionDate.map{"\n手动套餐日期："+$0.text+"（仅供参考）"} ?? "")
        // Keep all explanations accessible without creating a hovering window.
        setAccessibilityHelp(fullHelp+"\n右键打开设置；左键关闭用量卡。")
        if toolTip != nil {toolTip=nil}
        let label=summary.joined(separator:"，")
        if label != accessibilityLabel() {
            setAccessibilityLabel(label)
            needsDisplay=true
        }
    }
    override func draw(_ dirtyRect:NSRect){
        guard let p=placement else{return}
        NSColor.clear.setFill();bounds.fill(using:.copy)
        BubblePainter.draw(sample,style,below:p.below,pointer:p.pointer,side:p.side,compact:p.baseHeight==compactHeight,delayed:delayed,token:tokenSnapshot,metrics:TaskMetric.selected(preferences),screenPermissionPending:screenPermissionPending,
                           showsSubscriptionDate:p.showsSubscriptionDate,subscriptionDate:displayedSubscriptionDate,
                           bodyWidth:p.frame.width-(p.side==0 ? 0:tip))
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
func targetsPet(_ cg:CGEvent?,windowNumber:Int,point:NSPoint,motion:MotionPanel?=nil,verifiedOwners:[pid_t]?=nil)->Bool {
    // Global monitor events can carry a different target PID even when
    // both window numbers point to the pet. Trust the actual window owner.
    let target=cg?.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent) ?? 0
    let number=target>0 ? target : Int64(windowNumber)
    guard number>0,let id=CGWindowID(exactly:number) else{return false}
    guard let windows=CGWindowListCopyWindowInfo(.optionIncludingWindow,id) as? [[String:Any]],
          let info=windows.first,
          info[kCGWindowLayer as String] as? Int == NSWindow.Level.floating.rawValue else{return false}
    let owners=verifiedOwners ?? NSRunningApplication.runningApplications(withBundleIdentifier:host).map{$0.processIdentifier}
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
@MainActor final class Agent:NSObject,NSApplicationDelegate {
    private var instanceLock:HelperInstanceLock?
    private var mouseMonitor:Any?
    private var click=PetClick()
    private var motion:MotionPanel?
    private var standalone:NSPanel?
    private var standaloneOrigin:NSPoint?
    private func syncStandalone(){
        guard runMode == .independent,hostState == .absent else{
            if let pet=standalone {
                standaloneOrigin=pet.frame.origin;pet.close();standalone=nil
                if panel != nil {hide()}
            }
            return
        }
        guard standalone==nil else{return}
        // The previous card belongs to the native pet; never leave it hanging
        // on an obsolete window when switching to the independent sprite.
        if panel != nil {hide()}
        anchor=PetAnchor();motion?.stop()
        standalone=IndependentPet.make(previewTest ? .remielle:PetProfile.read(.standard),origin:standaloneOrigin,demo:previewTest)
        guard let view=standalone?.contentView as? IndependentPet else{return}
        view.click={ [weak self] in self?.handleCardTrigger(.click) }
        view.moved={ [weak self] in self?.hide() }
    }
    private let cardDuration:TimeInterval=5
    var panel:NSPanel?
    var observer:Observer?
    var snapshot:Sample?
    private var quotaTimer:Timer?
    private var updates:UpdateController?
    private lazy var resetNotices=ResetReminderController()
    private lazy var ipUtility=IPPanelController()
    private lazy var officialStatus=OpenAIServicePanel()
    private func publicStyle()->BubbleStyle {
        PetProfile.read(.standard).theme(AppearanceMode.read(.standard),for:NSApp.effectiveAppearance)
    }
    private func configurePublicUtilities(){
        guard installed,!previewTest,!demoBundle,!arguments.contains("--check-host") else{return}
        resetNotices.configure(enabled:PublicUtility.reset.reminderEnabled(.standard),style:{[weak self] in self?.publicStyle() ?? .blossom})
        officialStatus.configure(enabled:PublicUtility.service.reminderEnabled(.standard))
    }
    private func showPublicTool(_ utility:PublicUtility){
        guard installed,!previewTest,!demoBundle,!sleeping else{return}
        switch utility {
        case .ip:ipUtility.show(style:publicStyle())
        case .reset:
            guard ensureResetManualConsent() else{return}
            resetNotices.showManual(style:{[weak self] in self?.publicStyle() ?? .blossom})
        case .service:officialStatus.show(style:publicStyle())
        }
    }
    private var resetManualPromptActive=false
    private func ensureResetManualConsent()->Bool {
        guard !resetManualPromptActive else{return false}
        resetManualPromptActive=true;defer{resetManualPromptActive=false}
        return ResetManualConsent.authorize(.standard) {
            let alert=NSAlert();alert.messageText="查看公开重置公告？"
            alert.informativeText="查询 NextReset 第三方公开记录，对方可见网络出口 IP。不会发送账号、额度或会话，不启用后台提醒。同意后手动查询不再询问；可在「数据与隐私 → 重置公告查询授权」撤销。"
            alert.addButton(withTitle:"同意");alert.addButton(withTitle:"取消")
            return alert.runModal() == .alertFirstButtonReturn
        }
    }
    private func changeResetManualConsent(){
        guard installed,!previewTest,!demoBundle,!sleeping else{return}
        if ResetManualConsent.allowed(.standard){resetNotices.revokeManualAccess()}
        else{_ = ensureResetManualConsent()}
        refreshStatusMenu()
    }
    private var reminderChanges=[PublicUtility:Task<Void,Never>]()
    private func changePublicReminder(_ utility:PublicUtility){
        guard installed,!previewTest,!demoBundle,!sleeping,utility.reminderKey != nil else{return}
        if let pending=reminderChanges[utility] {pending.cancel();return}
        reminderChanges[utility]=Task { @MainActor [weak self] in
            guard let self else{return}
            defer {self.reminderChanges[utility]=nil}
            let enabled=await utility.changeReminder(.standard) {
                let alert=NSAlert();alert.messageText="启用"+(utility.reminderLabel ?? "提醒")+"？"
                alert.informativeText=utility == .reset
                    ? "运行期间至少每20分钟连接 NextReset 第三方公开记录，对方可见网络出口 IP。不会上传账号、额度或会话；首次查询建立基线，22时至9时静默。"
                    : "运行期间每 15 分钟自动查询一次 OpenAI 官方公开服务状态，连续失败时会延长间隔。不会上传账号、Token、额度或会话；首次查询建立基线，22时至9时静默。"
                alert.addButton(withTitle:"同意并启用");alert.addButton(withTitle:"取消")
                guard alert.runModal() == .alertFirstButtonReturn,!Task.isCancelled else{return false}
                return try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert])
            }
            guard !Task.isCancelled else{return}
            switch utility {
            case .ip:break
            case .reset:self.resetNotices.configure(enabled:enabled,style:{[weak self] in self?.publicStyle() ?? .blossom})
            case .service:self.officialStatus.configure(enabled:enabled)
            }
            self.refreshStatusMenu()
        }
    }
    @objc private func statusOpenPublicTool(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let utility=PublicUtility(rawValue:raw) else{return}
        showPublicTool(utility)
    }
    @objc private func statusTogglePublicReminder(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let utility=PublicUtility(rawValue:raw) else{return}
        changePublicReminder(utility)
    }

    private var access:StatisticsAccess {
        StatisticsAccess(options:statsOptions,sessions:PrivacyFeature.sessions.allowed(.standard),online:PrivacyFeature.online.allowed(.standard),hostVerified:hostState == .verified)
    }
    private lazy var statistics=TokenChartController()
    private lazy var plusStore=PlusExhaustionStore()
    private lazy var plusUsage:PlusWindowUsageController = {
        let controller=PlusWindowUsageController()
        controller.changed={[weak self] in self?.statistics.refreshLiveDetails()}
        return controller
    }()
    private lazy var tokenDetails=TokenDetailPanelController()
    private var sessionsRoot:URL {FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions",isDirectory:true)}
    private func showTokenDetailPanel(){
        guard installed,!previewTest,!demoBundle,!sleeping else{return}
        guard access.allows(.tokenDetails) else {
            let alert=NSAlert();alert.messageText="Token 详情未启用"
            alert.informativeText="请在统计与套餐中启用 Token 详情统计，并授予本地会话读取权限。"
            alert.addButton(withTitle:"好");alert.runModal();return
        }
        tokenDetails.show(root:sessionsRoot,authorized:{[weak self] in self?.access.allows(.tokenDetails)==true},style:publicStyle())
    }
    private var plusAccount=PlusAccountObservation()
    private lazy var renewalStore=SubscriptionDateStore()
    private var cachedCardDate:SubscriptionDate?
    private var cardDateReadAt = -Double.infinity
    private func dateForCard(force:Bool=false)->SubscriptionDate? {
        guard !previewTest,!demoBundle else{return nil}
        let now=ProcessInfo.processInfo.systemUptime
        if force || now-cardDateReadAt>=1 {
            cachedCardDate=renewalStore.cardDate();cardDateReadAt=now
        }
        return cachedCardDate
    }
    private func subscriptionDateDisplayDidChange(){
        _=dateForCard(force:true)
        (panel?.contentView as? Card)?.updateTime();refreshStatusMenu()
    }
    private var resetCredits=ResetCreditObservation()
    private var statsOptions:StatisticsOptions {StatisticsOptions.read(.standard)}
    private let desktopHost=CodexDesktopHost()
    private var hostLifecycle=HostLifecycle()
    private var hostState:DesktopHostObservation = .absent
    private var hostTimer:Timer?
    private var statusItem:NSStatusItem?
    private var statusMenuCard:Card?
    private var runMode:RunMode {previewTest ? .independent:RunMode.read(.standard)}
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
        reminderChanges.values.forEach{$0.cancel()}
        sleeping=true;presentation.suspend()
        periodicTimer?.invalidate();periodicTimer=nil
        cancelQuota()
        tokenDetails.close()
        updates?.suspend();resetNotices.suspend();officialStatus.suspend();ipUtility.close()
    }
    @objc private func refreshAfterWake(_ notification:Notification){
        sleeping=false
        presentation.resume(at:Date().timeIntervalSince1970)
        armPeriodicTimer()
        refreshQuota()
        scheduleQuota()
        updates?.resume();resetNotices.resume();officialStatus.resume()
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
            MainActor.assumeIsolated {
                guard let self=self,!self.sleeping else{return}
                if self.presentation.periodicDue(at:Date().timeIntervalSince1970) {self.handleCardTrigger(.periodic)}
                self.armPeriodicTimer()
            }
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
                MainActor.assumeIsolated {
                    self?.refreshQuota()
                    self?.scheduleQuota()
                }
            }
            quotaTimer=timer
            RunLoop.main.add(timer,forMode:.common)
        case .query:
            let generation=quotaGeneration
            let observePlus=access.allows(.plusExhaustion), observeUsage=access.allows(.plusWindowUsage), readCredits=access.allows(.resetCredits)
            let plusSalt=(observePlus || observeUsage) && !previewTest ? PlusAccountIdentity.salt(.standard):nil
            plusAccount.clear()
            let cancellation=QuotaCancellation();quotaCancellation=cancellation
            resetCredits.clear()
            if !previewTest {statistics.refreshLiveDetails()}
            let done:(CodexQuota.LiveReading?)->Void={ [weak self] reading in
                guard let self=self,self.quotaGeneration==generation,self.syncAllowed else{return}
                self.quotaCancellation=nil
                let finished=Date().timeIntervalSince1970
                // Never let an older in-flight reply undo a newer task snapshot.
                if let reading=reading {
                    let limits=reading.limits
                    self.accept(Sample(stamp:finished,quota:limits,id:"",finished:0,live:true))
                    if !self.previewTest {
                        if observePlus && self.access.allows(.plusExhaustion) {
                            self.plusAccount.accept(plan:limits.plan_type,accountKey:reading.plusAccountKey,at:finished)
                            _=self.plusStore.observe(plan:limits.plan_type,windowMinutes:reading.primaryWindowMinutes,
                                usedPercent:limits.primary?.used_percent,resetAt:limits.primary?.resets_at,
                                now:finished,live:true,authorized:PrivacyFeature.online.allowed(.standard),accountKey:reading.plusAccountKey)
                        }
                        if observeUsage && self.access.allows(.plusWindowUsage) {
                            self.plusUsage.observe(root:self.sessionsRoot,accountKey:reading.plusAccountKey,plan:limits.plan_type,minutes:reading.primaryWindowMinutes,
                                used:limits.primary?.used_percent,reset:limits.primary?.resets_at,now:finished,authorized:{[weak self] in self?.access.allows(.plusWindowUsage)==true})
                        }
                        if readCredits && self.access.allows(.resetCredits) {self.resetCredits.accept(reading.resetCredits,at:finished)}
                        else{self.resetCredits.clear()}
                    }
                } else {self.resetCredits.clear();if !self.previewTest {self.plusUsage.cancel()}}
                if !self.previewTest {self.statistics.refreshLiveDetails()}
                let fresh=reading != nil && self.snapshot?.quota?.needsUpdate(at:finished)==false
                self.schedule.finish(success:fresh,at:finished)
                self.scheduleQuota()
            }
            if let mock=testFetch {mock {value in done(value.map{CodexQuota.LiveReading(limits:$0,primaryWindowMinutes:nil,resetCredits:nil)})};return}
            DispatchQueue.global(qos:.utility).async{
                let value=CodexQuota.read(cancellation:cancellation,plusAccountSalt:plusSalt)
                DispatchQueue.main.async{done(value)}
            }
        }
    }
    var expiry:Timer?
    private var anchor=PetAnchor()
    private let probe=HeadProbe()
    private var headObservation=HeadMessageObservation()
    private var headLayout=VisibleHeadPlacement()
    private var placementReason="initial"
    private let placementLog=Logger(subsystem:"local.remielle.usage",category:"card-placement")
    private var previewHeadAvoidance:Bool?
    private var showTimeout:Timer?
    private var nextAttempt=0.0
    private var menuOpen=false
    private var installed:Bool {
        Bundle.main.bundleURL.standardizedFileURL.path ==
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/RemielleUsage.app").path
    }
    private func recordStatus(_ status:String){
        guard installed,!previewTest,!arguments.contains("--check-host") else{return}
        let old=UserDefaults.standard.string(forKey:"headAreaStatus")
        guard old != status else{return}
        UserDefaults.standard.set(status,forKey:"headAreaStatus")
        if (old=="permissionNeeded") != (status=="permissionNeeded") {
            (panel?.contentView as? Card)?.updateTime()
            if statusItem != nil || standalone != nil {refreshStatusMenu()}
        }
    }
    private func checkPermission(request:Bool=false){
        guard installed,!previewTest,!arguments.contains("--check-host"),PrivacyFeature.screen.allowed(.standard) else{return}
        if CGPreflightScreenCaptureAccess(){recordStatus("ready");return}
        recordStatus("permissionNeeded")
        if request {recordStatus(CGRequestScreenCaptureAccess() ? "ready":"permissionNeeded")}
    }
    private func recoverScreenPermission(){
        guard installed,!previewTest,PrivacyFeature.screen.allowed(.standard) else{return}
        if CGPreflightScreenCaptureAccess() {checkPermission();return}
        let alert=NSAlert();alert.messageText="消息避让需要重新授权"
        alert.informativeText="应用更新后，macOS 录屏授权可能失效。授权前用量卡会保守侧边显示。请在系统设置 → 隐私与安全性 → 录屏与系统录音中启用 RemiMate；如仍待授权，退出并重新打开助手。"
        alert.addButton(withTitle:"打开系统设置");alert.addButton(withTitle:"取消")
        alert.addButton(withTitle:"关闭消息避让")
        let action=alert.runModal()
        if action == .alertFirstButtonReturn {
            if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"),NSWorkspace.shared.open(url) {return}
            NSWorkspace.shared.openApplication(at:URL(fileURLWithPath:"/System/Applications/System Settings.app"),configuration:NSWorkspace.OpenConfiguration(),completionHandler:nil)
        } else if action == .alertThirdButtonReturn {
            PrivacyFeature.screen.writeAllowed(false,.standard)
            applyPrivacy(.screen,enabled:false)
        }
    }
    private func cancelQuota(){
        resetCredits.clear();plusAccount.clear()
        if !previewTest {plusUsage.cancel();statistics.refreshLiveDetails()}
        quotaGeneration+=1;quotaCancellation?.cancel();quotaCancellation=nil
        quotaTimer?.invalidate();quotaTimer=nil;schedule=QuotaSchedule()
    }
    private func applyPrivacy(_ feature:PrivacyFeature,enabled:Bool){
        guard !previewTest else{return}
        switch feature {
        case .sessions:
            if enabled {if hostState == .verified,motion==nil,let key=MotionPanel.hostKey(owners:Array(desktopHost.verifiedPIDs)){motion=MotionPanel(key);motion?.allowedOwners=Array(desktopHost.verifiedPIDs);motion?.refresh()};startSessions();refreshQuota()}
            else {observer?.stop();observer=nil;watching=false;motion?.stop();motion=nil;if snapshot?.live != true {snapshot=nil}}
        case .online:
            if enabled {scheduleQuota(manual:true)}
            else {cancelQuota();if snapshot?.live==true {snapshot=nil};refreshQuota()}
        case .mouse:
            if enabled {monitorClicks()}
            else {if let monitor=mouseMonitor {NSEvent.removeMonitor(monitor)};mouseMonitor=nil;click=PetClick();motion?.drag(false)}
        case .screen:
            if enabled {checkPermission(request:true)}
            else {probe.stop();headObservation.reset();headLayout.reset();nextAttempt=0;recordStatus("disabled")}
        }
        if feature == .sessions || feature == .online {
            if !access.allows(.plusWindowUsage) {plusUsage.cancel()}
            if !access.allows(.tokenDetails) {tokenDetails.close()}
            statistics.authorizationChanged()
        }
        if feature == .mouse || feature == .screen {refreshStatusMenu()}
        (panel?.contentView as? Card)?.replaceQuota(snapshot,delayed:false)
    }
    private var headAvoidanceEnabled:Bool {previewTest ? previewHeadAvoidance==true : PrivacyFeature.screen.allowed(.standard)}
    private var headCapturePermitted:Bool {previewTest ? previewHeadAvoidance==true : (headAvoidanceEnabled && CGPreflightScreenCaptureAccess())}
    private func needsSafeHeadPlacement()->Bool {
        let target=anchor.motionCenter != nil ? anchor.headTarget:nil
        let decision=headLayout.resolve(enabled:headAvoidanceEnabled,permitted:headCapturePermitted,target:target,
            evidence:headObservation.evidence(target:target,now:ProcessInfo.processInfo.systemUptime),
            alreadyVisible:panel?.isVisible==true)
        placementReason=decision.reason.rawValue
        return decision.safeSide
    }
    private func bubblePlacement()->Placement? {
        if !previewTest && hostState != .verified {anchor=PetAnchor();headLayout.reset();placementReason="hostUnavailable";return nil}
        let normal=anchor.placement(owners:previewTest ? nil:Array(desktopHost.verifiedPIDs))
        // Discover the current anchor before trusting any negative observation;
        // never let a clear frame from a previous process or window move us up.
        return needsSafeHeadPlacement() || normal==nil ? anchor.safePlacement(excludingCard:currentCardWindowNumber,dockStripClear:{self.dateDockStripClear($0,screen:$1)}):normal
    }
    private var currentCardWindowNumber:Int {panel?.isVisible==true ? (panel?.windowNumber ?? 0):0}
    private struct DatePlacementChoice {
        let base:Placement,visible:NSRect,physical:NSRect,pet:NSRect?,messageCenter:NSPoint?,choice:Placement
    }
    private var datePlacementChoice:DatePlacementChoice?
    private struct DateDockEvidence {
        let expanded:NSRect,visible:NSRect,physical:NSRect,belowWindow:Int,observed:Double,clear:Bool
    }
    private var dateDockEvidence:[DateDockEvidence]=[]
    private func dateDockStripClear(_ expanded:NSRect,screen:NSScreen)->Bool {
        let now=ProcessInfo.processInfo.systemUptime
        let belowWindow=currentCardWindowNumber
        let visible=screen.visibleFrame,physical=screen.frame
        dateDockEvidence.removeAll{now-$0.observed>0.25 || now<$0.observed}
        if let cached=dateDockEvidence.first(where:{$0.expanded==expanded && $0.visible==visible && $0.physical==physical && $0.belowWindow==belowWindow}) {return cached.clear}
        let clear=PetAnchor.dateDockStripClear(expanded:expanded,screen:screen,belowWindow:belowWindow)
        dateDockEvidence.append(.init(expanded:expanded,visible:visible,physical:physical,belowWindow:belowWindow,observed:now,clear:clear))
        if dateDockEvidence.count>8 {dateDockEvidence.removeFirst(dateDockEvidence.count-8)}
        return clear
    }
    private func cardPlacement()->Placement? {
        // Auxiliary panels are separate from native Codex pixel evidence.
        // Ignore them unless a visible panel actually intersects this card.
        // Native alerts, settings and ordinary utilities are our own windows,
        // not Codex's message pixels. Consider only real on-space visible
        // content; ignore our transparent overlays, card and pet themselves.
        let modal=NSApp.modalWindow
        let auxiliary=AuxiliaryCardClearance.visibleFrames(NSApp.windows.map { window in
            AuxiliaryWindowGeometry(frame:window.frame,visible:window.isVisible && window.alphaValue>0 &&
                (window===modal || window.occlusionState.contains(.visible)),minimized:window.isMiniaturized,
                activeSpace:window.isOnActiveSpace,helperSurface:window===panel || window===standalone ||
                (!window.styleMask.contains(.titled) && window !== modal))
        })
        func clear(_ placement:Placement?)->Placement? {
            guard let placement,AuxiliaryCardClearance.allows(placement.frame,frames:auxiliary) else{return nil}
            return placement
        }
        func withDate(_ placement:Placement?,screen:NSScreen?=nil,pet:NSRect?=nil)->Placement? {
            guard let placement,dateForCard() != nil else{datePlacementChoice=nil;return placement}
            // A base card already exploiting the free Dock strip may lie
            // outside visibleFrame. Select its actual physical screen, then
            // verify the entire proposed expansion separately if necessary.
            guard let screen=screen ?? NSScreen.screens.first(where:{$0.frame.insetBy(dx:7,dy:7).contains(placement.frame)}) else{return placement}
            // If the base is clear of the native reserved region, preserve
            // that clearance. A verified-clear head card can grow on head.
            let messageCenter:NSPoint?=anchor.motionCenter.flatMap { point in
                Placement.clearOfNativeMessage(placement.frame,center:point) ? point:nil
            }
            let nativeCenter=pet==nil ? messageCenter:nil
            let protectedPet=pet ?? anchor.motionCenter.map{NSRect(x:$0.x-65,y:$0.y-71,width:130,height:142)}
            let previous=datePlacementChoice.flatMap { old -> Placement? in
                guard old.base==placement,old.visible==screen.visibleFrame,old.physical==screen.frame,
                      old.pet==protectedPet,old.messageCenter==nativeCenter else{return nil}
                return old.choice
            }
            let choice=placement.preferredSubscriptionDate(visible:screen.visibleFrame,auxiliary:auxiliary,
                pet:protectedPet,nativeMessageCenter:nativeCenter,wanted:true,physical:screen.frame,
                dockStripClear:pet==nil ? {self.dateDockStripClear($0,screen:screen)}:nil,previous:previous)
            datePlacementChoice=choice.showsSubscriptionDate ? DatePlacementChoice(base:placement,
                visible:screen.visibleFrame,physical:screen.frame,pet:protectedPet,messageCenter:nativeCenter,choice:choice):nil
            return choice
        }
        if let pet=standalone,let screen=pet.screen ?? NSScreen.main {
            headLayout.reset();placementReason="standaloneGeometry"
            return withDate(Placement.independent(pet:pet.frame,visible:screen.visibleFrame,auxiliary:auxiliary),screen:screen,pet:pet.frame)
        }
        if let placement=bubblePlacement(){
            if let accepted=clear(placement){return withDate(accepted)}
            // A real overlap may use the same conservative side fallback.
            // If no clear slot exists, hide the transient card, not a utility.
            placementReason="auxiliaryOverlap"
            return withDate(clear(anchor.safePlacement(excludingCard:currentCardWindowNumber,dockStripClear:{self.dateDockStripClear($0,screen:$1)})))
        }
        if anchor.windowID != nil || needsSafeHeadPlacement(){return nil}
        return withDate(clear(NSScreen.main.map{Placement.layout(center:nil,visible:$0.visibleFrame)}))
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
        guard instanceLock != nil || previewTest else{return}
        handleCardTrigger(.explicit)
    }
    private func startSessions(){
        guard observer==nil,PrivacyFeature.sessions.allowed(.standard),!previewTest else{return}
        let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions",isDirectory:true)
        observer=Observer(root)
        observer?.tokenChanged={ [weak self] _ in (self?.panel?.contentView as? Card)?.updateTime() }
        observer?.setTokenEnabled(access.allows(.taskUsage) && !TaskMetric.selected(.standard).isEmpty)
        observer?.motion={ [weak self] event in
            guard let self=self,self.hostState == .verified else{return}
            self.motion?.receive(event)
        }
        observer?.completed={ [weak self] sample in
            guard let self=self,self.runMode == .independent || self.hostState == .verified else{return}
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
        if installed && !arguments.contains("--check-host") {
            // Subscribe before taking the lock so a simultaneous loser can
            // deliver a show-card request while the winner is still starting.
            DistributedNotificationCenter.default().addObserver(self,selector:#selector(requestCard(_:)),name:cardRequest,object:nil,suspensionBehavior:.deliverImmediately)
        }
        if installed,!arguments.contains("--check-host"),let first=NSRunningApplication.runningApplications(withBundleIdentifier:"local.remielle.usage")
            .filter({!$0.isTerminated && $0.bundleURL?.standardizedFileURL.path==Bundle.main.bundleURL.standardizedFileURL.path})
            .min(by:{( $0.launchDate ?? Date.distantPast,$0.processIdentifier ) < ( $1.launchDate ?? Date.distantPast,$1.processIdentifier )}),
            first.processIdentifier != getpid() {
            DistributedNotificationCenter.default().postNotificationName(cardRequest,object:nil,userInfo:nil,deliverImmediately:true)
            exit(0)
        }
        if installed && !arguments.contains("--check-host") {
            switch HelperInstanceLock.acquire() {
            case .acquired(let lock):instanceLock=lock
            case .occupied:
                DistributedNotificationCenter.default().postNotificationName(cardRequest,object:nil,userInfo:nil,deliverImmediately:true)
                exit(0)
            case .unsafe:
                fputs("Cannot safely acquire the RemiMate instance lock. No second assistant started.\n",stderr)
                exit(1)
            }
        }
        hostState=desktopHost.observe()
        if arguments.contains("--check-host") && hostState != .verified {print("host unavailable or unverified");app.terminate(nil);return}
        if !runMode.permitsLaunch(host:hostState) {print("host inactive");app.terminate(nil);return}
        _=hostLifecycle.shouldExit(mode:runMode,host:hostState,now:ProcessInfo.processInfo.systemUptime)
        configurePresentation()
        if installed && !arguments.contains("--check-host"),let raw=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String,
           let current=ReleaseVersion(raw),let buildRaw=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String,let build=Int(buildRaw) {
            updates=UpdateController(current:current,currentBuild:build);updates?.resume()
            configurePublicUtilities()
        }
        if hostState == .verified,PrivacyFeature.sessions.allowed(.standard),!arguments.contains("--check-host"),let key=MotionPanel.hostKey(owners:Array(desktopHost.verifiedPIDs)) {
            motion=MotionPanel(key);motion?.allowedOwners=Array(desktopHost.verifiedPIDs);motion?.refresh()
        }
        if PrivacyFeature.sessions.allowed(.standard) && !arguments.contains("--check-host") {startSessions()}
        checkPermission()
        refreshQuota()
        scheduleQuota()
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(prepareForSleep(_:)),name:NSWorkspace.willSleepNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(refreshAfterWake(_:)),name:NSWorkspace.didWakeNotification,object:nil)
        if PrivacyFeature.mouse.allowed(.standard) && !arguments.contains("--check-host") {monitorClicks()}
        if !arguments.contains("--check-host") {
            let center=NSWorkspace.shared.notificationCenter
            center.addObserver(self,selector:#selector(quitCheck(_:)),name:NSWorkspace.didTerminateApplicationNotification,object:nil)
            center.addObserver(self,selector:#selector(quitCheck(_:)),name:NSWorkspace.didLaunchApplicationNotification,object:nil)
            let timer=Timer(timeInterval:3,repeats:true){[weak self] _ in MainActor.assumeIsolated { self?.hostTick() }}
            hostTimer=timer;RunLoop.main.add(timer,forMode:.common)
            syncStandalone()
            refreshStatusMenu()
        }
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
        guard hostState == .verified,mouseMonitor==nil,PrivacyFeature.mouse.allowed(.standard),CardPresentationSettings.read(.standard).click,!previewTest else{return}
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
                                       hit:targetsPet(cg,windowNumber:e.windowNumber,point:point,motion:self.motion,verifiedOwners:Array(self.desktopHost.verifiedPIDs)))
            if e.type == .leftMouseDragged && self.click.pressedOnPet {
                self.motion?.drag(true)
            } else if e.type == .leftMouseUp {
                self.motion?.drag(false)
            }
            if show {self.handleCardTrigger(.click)}
        }
    }
    func applicationWillTerminate(_ notification:Notification){
        reminderChanges.values.forEach{$0.cancel()}
        periodicTimer?.invalidate();periodicTimer=nil
        hostTimer?.invalidate();hostTimer=nil
        standalone?.close();standalone=nil
        if let item=statusItem {NSStatusBar.system.removeStatusItem(item);statusItem=nil}
        if !previewTest {statistics.closeAndClear();tokenDetails.close();plusUsage.cancel();resetNotices.stop();officialStatus.stop();ipUtility.close()}
        cancelQuota();observer?.stop()
        probe.stop()
        if let monitor=mouseMonitor {NSEvent.removeMonitor(monitor)}
    }
    @objc func quitCheck(_ n:Notification){
        guard let a=n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,a.bundleIdentifier==host else{return}
        DispatchQueue.main.asyncAfter(deadline:.now()+0.3){[weak self] in self?.hostTick()}
    }
    private func hostTick(simulated:DesktopHostObservation?=nil){
        guard !sleeping,!previewTest || (demoBundle && simulated != nil) else{return}
        let before=hostState,beforeRecovery=statusIconRecoveryAvailable
        hostState=simulated ?? desktopHost.observe()
        if hostLifecycle.shouldExit(mode:runMode,host:hostState,now:ProcessInfo.processInfo.systemUptime) {
            app.terminate(nil);return
        }
        syncStandalone()
        if previewTest {return}
        if PrivacyFeature.screen.allowed(.standard) && UserDefaults.standard.string(forKey:"headAreaStatus")=="permissionNeeded" {checkPermission()}
        if hostState == .verified {
            if motion==nil,PrivacyFeature.sessions.allowed(.standard),let key=MotionPanel.hostKey(owners:Array(desktopHost.verifiedPIDs)){motion=MotionPanel(key)}
            motion?.allowedOwners=Array(desktopHost.verifiedPIDs)
            motion?.restartIfNeeded()
            monitorClicks()
        } else {
            motion?.allowedOwners=[];motion?.stop()
            if let monitor=mouseMonitor {NSEvent.removeMonitor(monitor);mouseMonitor=nil}
        }
        if before != hostState {observer?.setTokenEnabled(access.allows(.taskUsage) && !TaskMetric.selected(.standard).isEmpty)}
        let shouldShow=runMode.needsStatusFallback(host:hostState,hidden:StatusIconPreference.hidden(.standard),
                                                  recoveryAvailable:statusIconRecoveryAvailable)
        if before != hostState || beforeRecovery != statusIconRecoveryAvailable || shouldShow != (statusItem != nil) {
            refreshStatusMenu()
        }
    }
    private func changeRunMode(_ mode:RunMode){
        guard mode != runMode else{return}
        let observed=desktopHost.observe()
        if mode == .followCodex && observed == .unknown {
            let alert=NSAlert();alert.messageText="无法核验 Codex 桌面进程"
            alert.informativeText="保留独立运行。打开可验证的官方 Codex 桌面端后再切换，不依据窗口或进程名称退出。"
            alert.addButton(withTitle:"好");alert.runModal();return
        }
        if mode == .followCodex && observed == .absent {
            let alert=NSAlert();alert.messageText="当前 Codex 未运行"
            alert.informativeText="切换后 RemiMate 将退出。重新打开 Codex 后，原启动规则会在其数据路径变化时触发；若未出现助手，可手动打开或使用恢复命令。"
            alert.addButton(withTitle:"切换并退出");alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else{return}
        }
        let previous=runMode
        UserDefaults.standard.set(mode.rawValue,forKey:RunMode.key)
        guard UserDefaults.standard.synchronize() else {
            UserDefaults.standard.set(previous.rawValue,forKey:RunMode.key)
            let alert=NSAlert();alert.messageText="无法保存运行方式";alert.addButton(withTitle:"好");alert.runModal();return
        }
        hostLifecycle.reset()
        if mode == .followCodex && observed == .absent {app.terminate(nil);return}
        hostTick();refreshStatusMenu()
    }
    private var statusIconRecoveryAvailable:Bool {
        if standalone?.isVisible == true {return true}
        guard hostState == .verified,mouseMonitor != nil,PrivacyFeature.mouse.allowed(.standard),
              CardPresentationSettings.read(.standard).click else{return false}
        // A running host alone does not prove that its native pet is reachable.
        let windows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
        return windows.contains{isPetPanel($0,owners:Array(desktopHost.verifiedPIDs))}
    }
    private func refreshStatusMenu(){
        // The pet must retain its context menu even while the status item is
        // hidden. If neither pet is reliably accessible, keep a recovery item.
        standalone?.contentView?.menu=makeStatusMenu(mode:runMode,host:hostState)
        let show=runMode.needsStatusFallback(host:hostState,hidden:StatusIconPreference.hidden(.standard),
                                           recoveryAvailable:statusIconRecoveryAvailable)
        if !show {
            if let item=statusItem {NSStatusBar.system.removeStatusItem(item);statusItem=nil}
            return
        }
        if statusItem==nil {
            let item=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
            if let button=item.button {
                let logo=StatusMenuArtwork.template(BubblePainter.lumen)
                button.title="";button.image=logo;button.imagePosition = .imageOnly
                button.toolTip="RemiMate";button.setAccessibilityLabel("RemiMate")
            }
            statusItem=item
        }
        statusItem?.menu=makeStatusMenu(mode:runMode,host:hostState)
    }
    @objc private func statusToggleIcon(){
        guard runMode == .independent else{return}
        StatusIconPreference.toggle(.standard);refreshStatusMenu()
    }
    private func makeStatusMenu(mode:RunMode,host:DesktopHostObservation)->NSMenu {
        let card=statusMenuCard ?? Card(frame:.zero)
        statusMenuCard=card
        card.reloadMenuPreferences();card.appearance=NSApp.effectiveAppearance;card.overrideRunMode=mode
        card.hostNote=host == .verified ? nil:(host == .unknown ? "Codex 身份无法核验 · 保留运行":"Codex 未运行 · 独立运行")
        card.canToggleStatusIcon=statusIconRecoveryAvailable || StatusIconPreference.hidden(.standard)
        card.showCardFromMenu={ [weak self] in self?.handleCardTrigger(.explicit) }
        card.quitFromMenu={app.terminate(nil)}
        card.profileChanged={ [weak self] in self?.changePetProfile($0) }
        card.appearanceChanged={ [weak self] in self?.refreshAppearance() }
        card.privacyChanged={ [weak self] in self?.applyPrivacy($0,enabled:$1) }
        card.screenRecovery={ [weak self] in self?.recoverScreenPermission() }
        card.presentationChanged={ [weak self] in self?.configurePresentation();self?.refreshStatusMenu() }
        card.runModeChanged={ [weak self] in self?.changeRunMode($0) }
        card.statusIconChanged={ [weak self] in self?.statusToggleIcon() }
        card.showTokenChart={ [weak self] in self?.showStatistics() }
        card.showTokenDetails={ [weak self] in self?.showTokenDetailPanel() }
        card.statisticsChanged={ [weak self] in self?.changeStatistic($0) }
        card.metricDisplayChanged={ [weak self] in self?.metricDisplayDidChange() }
        card.subscriptionDateDisplayChanged={ [weak self] in self?.subscriptionDateDisplayDidChange() }
        card.publicTool={ [weak self] in self?.showPublicTool($0) }
        card.publicReminder={ [weak self] in self?.changePublicReminder($0) }
        card.resetManualConsentChanged={ [weak self] in self?.changeResetManualConsent() }
        card.updateCheck={ [weak self] in self?.updates?.check(manual:true) }
        card.updateToggle={ [weak self] in self?.updates?.toggleAutomatic() }
        card.updateTitle={ [weak self] in self?.updates?.statusTitle }
        card.tokenProvider={ [weak self] in self?.access.allows(.taskUsage)==true ? self?.observer?.tokenSnapshot():nil }
        return card.appearanceMenu()
    }
    private func refreshAppearance(){
        (panel?.contentView as? Card)?.reloadMenuPreferences()
        guard !previewTest else{return}
        statistics.updateAppearance(publicStyle());tokenDetails.updateAppearance(publicStyle())
        refreshStatusMenu()
    }
    private func changePetProfile(_ pet:PetProfile){
        (standalone?.contentView as? IndependentPet)?.select(pet)
        if let motion=motion {motion.switchTo(pet)}
        else if !previewTest,hostState == .verified,PrivacyFeature.sessions.allowed(.standard),let key=MotionPanel.hostKey(owners:Array(desktopHost.verifiedPIDs)){
            motion=MotionPanel(key,allowGreeting:false)
            motion?.allowedOwners=Array(desktopHost.verifiedPIDs);motion?.refresh()
        }
        refreshAppearance()
    }
    @objc private func statusRecoverScreen(){recoverScreenPermission()}
    @objc private func statusTokenChart(){showStatistics()}
    @objc private func statusTokenDetails(){showTokenDetailPanel()}
    @objc private func statusToggleMetric(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let metric=TaskMetric(rawValue:raw) else{return}
        TaskMetric.toggle(metric,.standard);metricDisplayDidChange()
    }
    private func metricDisplayDidChange(){
        observer?.setTokenEnabled(access.allows(.taskUsage) && !TaskMetric.selected(.standard).isEmpty)
        (panel?.contentView as? Card)?.updateTime();refreshStatusMenu()
    }
    @objc private func statusToggleStatistic(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let feature=StatisticsFeature(rawValue:raw) else{return}
        changeStatistic(feature)
    }
    private func changeStatistic(_ feature:StatisticsFeature){
        let enabled = !statsOptions[feature]
        UserDefaults.standard.removeObject(forKey:feature.key)
        UserDefaults.standard.set(enabled,forKey:feature.key)
        if feature == .taskUsage {observer?.setTokenEnabled(access.allows(.taskUsage) && !TaskMetric.selected(.standard).isEmpty)}
        if feature == .resetCredits && !enabled {resetCredits.clear()}
        if feature == .plusExhaustion && !enabled {plusAccount.clear()}
        if feature == .plusWindowUsage {
            if !enabled {plusUsage.cancel()} else if access.allows(.plusWindowUsage){scheduleQuota(manual:true)}
        }
        if feature == .tokenDetails && !enabled {tokenDetails.close()}
        // Changing an unrelated utility never closes statistics. An explicitly
        // disabled statistics section still discards its displayed private data.
        if [.dailyHistory,.plusExhaustion,.subscriptionDate,.resetCredits,.plusWindowUsage].contains(feature),statistics.isOpen {
            if enabled {showStatistics()} else {statistics.closeAndClear()}
        }
        (panel?.contentView as? Card)?.updateTime();refreshStatusMenu()
    }
    private func showStatistics(){
        guard installed,!previewTest,!demoBundle else{return}
        let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions",isDirectory:true)
        // Revalidate current account through the already authorized quota
        // request when opening account-scoped exhaustion statistics.
        if !statistics.isOpen && (access.allows(.plusExhaustion) || access.allows(.plusWindowUsage)) {scheduleQuota(manual:true)}
        statistics.show(root:root,sessionsAuthorized:{PrivacyFeature.sessions.allowed(.standard)},plusStore:plusStore,
            quotaAuthorized:{PrivacyFeature.online.allowed(.standard)},renewalStore:renewalStore,
            plusAccount:{[weak self] in self?.plusAccount.current(now:Date().timeIntervalSince1970,authorized:self?.access.allows(.plusExhaustion)==true)},
            resetCredits:{[weak self] in self?.resetCredits.current(now:Date().timeIntervalSince1970,authorized:PrivacyFeature.online.allowed(.standard))},
            windowUsage:{[weak self] days in self?.plusUsage.read(days:days,authorized:self?.access.allows(.plusWindowUsage)==true)},
            clearWindowUsage:{[weak self] in self?.plusUsage.clear(authorized:self?.access.allows(.plusWindowUsage)==true) ?? false},
            options:{StatisticsOptions.read(.standard)},
            style:{PetProfile.read(.standard).theme(AppearanceMode.read(.standard),for:NSApplication.shared.effectiveAppearance)})
    }
    @objc private func statusShowCard(){handleCardTrigger(.explicit)}
    @objc private func statusSelectRunMode(_ sender:NSMenuItem){
        guard let raw=sender.representedObject as? String,let selected=RunMode(rawValue:raw) else{return}
        changeRunMode(selected)
    }
    @objc private func statusQuit(){app.terminate(nil)}
    func hide(){
        dateDockEvidence.removeAll();datePlacementChoice=nil
        probe.stop()
        showTimeout?.invalidate();showTimeout=nil
        nextAttempt=0;headObservation.reset();headLayout.reset();menuOpen=false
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
        guard NSScreen.main != nil else{return}
        hide()
        if refresh {refreshQuota()}
        _=dateForCard(force:true)
        guard var placement=cardPlacement(),placement.baseHeight != compactHeight else{scheduleQuota(manual:refresh);return}
        let pos=placement.frame
        let window=NSPanel(contentRect:pos,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.isOpaque=false;window.hasShadow=true
        window.hidesOnDeactivate=false;window.backgroundColor = .clear;window.level = .statusBar
        window.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        let card=Card(frame:NSRect(origin:.zero,size:pos.size))
        card.subscriptionDateProvider={ [weak self] in self?.dateForCard() }
        card.configure(snapshot,placement:placement)
        card.profileChanged={ [weak self] pet in self?.changePetProfile(pet) }
        card.appearanceChanged={ [weak self] in self?.refreshAppearance() }
        card.quitFromMenu=previewTest ? nil:{app.terminate(nil)}
        card.privacyChanged={ [weak self] feature,enabled in self?.applyPrivacy(feature,enabled:enabled) }
        card.screenRecovery={ [weak self] in self?.recoverScreenPermission() }
        card.presentationChanged={ [weak self] in self?.configurePresentation();self?.refreshStatusMenu() }
        if !previewTest {
            card.runModeChanged={ [weak self] mode in self?.changeRunMode(mode) }
            card.statusIconChanged={ [weak self] in self?.statusToggleIcon() }
            card.showTokenChart={ [weak self] in self?.showStatistics() }
            card.showTokenDetails={ [weak self] in self?.showTokenDetailPanel() }
            card.statisticsChanged={ [weak self] feature in self?.changeStatistic(feature) }
            card.publicTool={ [weak self] utility in self?.showPublicTool(utility) }
            card.publicReminder={ [weak self] utility in self?.changePublicReminder(utility) }
            card.resetManualConsentChanged={ [weak self] in self?.changeResetManualConsent() }
            card.metricDisplayChanged={ [weak self] in self?.metricDisplayDidChange() }
            card.subscriptionDateDisplayChanged={ [weak self] in self?.subscriptionDateDisplayDidChange() }
            card.tokenProvider={ [weak self] in
                guard self?.access.allows(.taskUsage)==true,!TaskMetric.selected(.standard).isEmpty else{return nil}
                return self?.observer?.tokenSnapshot() ?? .empty
            }
            card.updateTime()
        }
        if let updates=updates,!previewTest {
            card.updateCheck={ [weak updates] in updates?.check(manual:true) }
            card.updateToggle={ [weak updates] in updates?.toggleAutomatic() }
            card.updateTitle={ [weak updates] in updates?.statusTitle }
        }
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
            if self.installed && !self.previewTest {
                self.placementLog.info("reveal side=\(placement.side,privacy:.public) reason=\(self.placementReason,privacy:.public)")
            }
        }
        func apply(){
            guard self.panel===window,!self.menuOpen else{return}
            guard let next=self.cardPlacement(),next.baseHeight != compactHeight else{self.hide();return}
            guard next != placement else{return}
            if self.installed && !self.previewTest && next.side != placement.side {
                self.placementLog.info("transition side=\(placement.side,privacy:.public)->\(next.side,privacy:.public) reason=\(self.placementReason,privacy:.public)")
            }
            placement=next
            window.setFrame(next.frame,display:false)
            card.frame=NSRect(origin:.zero,size:next.frame.size)
            card.place(next);window.invalidateShadow()
        }
        func revealWhenReady(timedOut:Bool=false){
            guard self.panel===window,!window.isVisible else{return}
            let decision=self.headObservation.firstReveal(enabled:self.headAvoidanceEnabled,
                permitted:self.headCapturePermitted,target:self.anchor.headTarget,
                now:ProcessInfo.processInfo.systemUptime,timedOut:timedOut)
            // Apply the actual placement before making the first frame visible.
            // Unknown/timeout still uses cardPlacement's conservative fallback.
            decision.present(apply:{apply();return self.panel===window},reveal:reveal)
        }
        func observe(){
            guard self.panel===window else{return}
            apply()
            guard self.panel===window else{return}
            // A clear sample can finish its stability dwell without another
            // frame, including static/idle native content.
            revealWhenReady()
            guard !self.previewTest,self.headAvoidanceEnabled,self.headCapturePermitted,let target=self.anchor.headTarget else{
                if !self.previewTest {
                    if self.headAvoidanceEnabled && !self.headCapturePermitted {self.recordStatus("permissionNeeded");self.nextAttempt=0}
                    if self.probe.target != nil {self.probe.stop()}
                    self.headObservation.reset()
                }
                revealWhenReady();return
            }
            if UserDefaults.standard.string(forKey:"headAreaStatus")=="permissionNeeded" {self.checkPermission()}
            let active=self.probe.target.flatMap { id in self.probe.targetOwner.map {NativeHeadTarget(window:id,owner:$0)} }
            let now=ProcessInfo.processInfo.systemUptime
            guard self.headObservation.shouldRefreshCapture(target:target,active:active,at:now,retryNotBefore:self.nextAttempt) else{return}
            // Preserve only the still-fresh exact-target evidence through a
            // renewal. A new source's idle is ignored until real valid alpha.
            if active != target || self.headObservation.target != target {self.headObservation.reset()}
            self.nextAttempt=now+1.0
            self.probe.begin(id:target.window,host:host,owner:target.owner){[weak self,weak window] frame in
                guard let self=self,let window=window,self.panel===window,self.headAvoidanceEnabled,self.anchor.headTarget==target else{return}
                let wasSafe=self.needsSafeHeadPlacement()
                let now=ProcessInfo.processInfo.systemUptime
                if self.headCapturePermitted {
                    switch frame {
                    case .sample(let occupied):
                        self.headObservation.record(target:target,occupied:occupied,at:now)
                        // Once a capture has delivered real alpha, allow an
                        // early same-target renewal near the freshness limit;
                        // a startup or failed probe retains its longer retry.
                        if occupied != nil {self.nextAttempt=min(self.nextAttempt,now+0.50)}
                    case .idle:self.headObservation.recordIdle(target:target,at:now)
                    }
                } else {self.headObservation.reset()}
                self.recordStatus(self.headObservation.occupied != nil ? "receivingAlpha":(CGPreflightScreenCaptureAccess() ? "unavailable":"permissionNeeded"))
                if wasSafe != self.needsSafeHeadPlacement() || !window.isVisible {apply()}
                revealWhenReady()
            }
        }
        if anchor.windowID != nil || standalone != nil {
            let timeout=Timer(timeInterval:0.82,repeats:false){_ in MainActor.assumeIsolated { revealWhenReady(timedOut:true) }}
            showTimeout=timeout
            RunLoop.main.add(timeout,forMode:.common)
            RunLoop.main.add(timeout,forMode:.modalPanel)
            RunLoop.main.add(timeout,forMode:.eventTracking)
            let tracking=Timer(timeInterval:0.12,repeats:true){_ in MainActor.assumeIsolated { observe() }}
            follow=tracking
            RunLoop.main.add(tracking,forMode:.common)
            RunLoop.main.add(tracking,forMode:.modalPanel)
            RunLoop.main.add(tracking,forMode:.eventTracking)
            observe()
        } else {reveal()}
    }
    func restartExpiry(){
        expiry?.invalidate()
        let timer=Timer(timeInterval:cardDuration,repeats:false){ [weak self] _ in MainActor.assumeIsolated { self?.hide() } }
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
        var safeCount=0,hiddenCount=0
        for origin in [CGPoint.zero,CGPoint(x:-800,y:230)] {
            for displayWidth:CGFloat in [280,360,480,640,1736] {
                for displayHeight:CGFloat in [200,400,800,1133] {
                    let screen=NSRect(origin:origin,size:NSSize(width:displayWidth,height:displayHeight))
                    for x in [screen.minX+12,screen.midX,screen.maxX-12] {
                        for y in [screen.minY+18,screen.midY,screen.maxY-18] {
                            let center=NSPoint(x:x,y:y)
                            if let result=Placement.safeNextTo(center,visible:screen) {
                                precondition(screen.insetBy(dx:7,dy:7).contains(result.frame))
                                precondition(Placement.clearOfNativeMessage(result.frame,center:center),"safe placement overlaps head/body")
                                safeCount+=1
                            } else{hiddenCount+=1}
                        }
                    }
                }
            }
        }
        precondition(safeCount>0 && hiddenCount>0)
        print("PASS message avoidance on narrow/tiny displays, anchored vertical fallback or no overlay",safeCount,hiddenCount)
        print("PASS 16170 bottom positions, short and full Dock, message clearance, pointer alignment")
        print("PASS side, pointer, body, reserved message space, both displays and edges",real.frame)
    }
    func integrationTest(_ dir:URL) {
        #if REMIMATE_DEMO
        func hasPet()->Bool {NSApp.windows.contains{$0.identifier?.rawValue=="independent-pet" && $0.isVisible}}
        hostTick(simulated:.verified);hostTick(simulated:.absent)
        let absentOK=hasPet()
        hostTick(simulated:.verified)
        precondition(absentOK && !hasPet())
        hostTick(simulated:.absent);hostTick(simulated:.absent)
        let floating=standalone!,view=floating.contentView as! IndependentPet
        let originalPetOrigin=floating.frame.origin
        func mouse(_ type:NSEvent.EventType,_ x:CGFloat)->NSEvent {
            NSEvent.mouseEvent(with:type,location:NSPoint(x:x,y:60),modifierFlags:[],timestamp:1,
                windowNumber:floating.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        testFetch={finish in finish(nil)}
        view.mouseDown(with:mouse(.leftMouseDown,50));view.mouseDragged(with:mouse(.leftMouseDragged,20));view.mouseUp(with:mouse(.leftMouseUp,20))
        precondition(floating.frame.origin != originalPetOrigin && panel==nil)
        view.mouseDown(with:mouse(.leftMouseDown,50));view.mouseUp(with:mouse(.leftMouseUp,50))
        precondition(panel?.isVisible==true && !(panel!.frame.intersects(floating.frame)))
        let independentScreen=floating.screen ?? NSScreen.main!
        let expectedIndependent=Placement.independent(pet:floating.frame,visible:independentScreen.visibleFrame,auxiliary:[])
        precondition(panel!.frame==expectedIndependent?.frame)
        if independentScreen.visibleFrame.maxY-floating.frame.maxY>=height+11 {
            precondition(panel!.frame.minY>=floating.frame.maxY,"independent card must appear above pet when space permits")
        }
        hide();testFetch=nil;cancelQuota();presentation=CardPresentationPolicy()
        hostTick(simulated:.verified);precondition(!hasPet());hostTick(simulated:.unknown);precondition(!hasPet())
        hostState = .absent
        print("PASS independent fallback: verified, absent, drag, click, attached card, return and unknown")
        TokenChartController.checkDemo(in:dir)
        PlusWindowUsageController.checkDemo(in:dir)
        TokenChartController.checkUsageDemo(in:dir)
        TokenDetailPanelController.checkDemo(in:dir)
        IPPanelController.checkDemo(in:dir)
        ResetReminderController.checkDemo(in:dir)
        OpenAIServicePanel.checkDemo(in:dir)
        let utilitySuite="local.remimate.demo.statistics."+UUID().uuidString
        let utilityPrefs=UserDefaults(suiteName:utilitySuite)!
        defer {utilityPrefs.removePersistentDomain(forName:utilitySuite)}
        let testStats=TokenChartController()
        testStats.show(root:dir,sessionsAuthorized:{false},plusStore:PlusExhaustionStore(fileURL:dir.appendingPathComponent("test-utilities-plus.json")),
            quotaAuthorized:{false},renewalStore:SubscriptionDateStore(defaults:utilityPrefs),resetCredits:{nil},
            options:{StatisticsOptions(subscriptionDate:true)},style:{.blossom})
        let statsWindow=testStats.demoWindow
        precondition(statsWindow != nil && statsWindow?.hidesOnDeactivate==false)
        hide()
        precondition(testStats.demoWindow===statsWindow)
        statsWindow?.performClose(nil)
        precondition(testStats.demoWindow==nil)
        #endif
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
            isolated.set(1,forKey:feature.rawValue);precondition(!feature.allowed(isolated))
            isolated.set("YES",forKey:feature.rawValue);precondition(!feature.allowed(isolated))
            isolated.set(1,forKey:feature.rawValue);precondition(!feature.allowed(isolated))
            precondition(feature.writeAllowed(true,isolated) && feature.allowed(UserDefaults(suiteName:privateName)!))
            precondition(!feature.writeAllowed(false,isolated) && !feature.allowed(UserDefaults(suiteName:privateName)!))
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
        // Native zero-alpha fixture uses the same decision/apply/reveal gate
        // as production. Assert the first ordered frame, not eventual frame.
        let gateTarget=NativeHeadTarget(window:101,owner:42)
        let headFrame=normal.frame
        let sideFrame=headFrame.offsetBy(dx:width+tip,dy:0)
        let gatePanel=NSPanel(contentRect:sideFrame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        gatePanel.isReleasedWhenClosed=false;gatePanel.alphaValue=0;gatePanel.ignoresMouseEvents=true
        defer{gatePanel.close()}
        var gate=HeadMessageObservation(),firstFrames=[NSRect]()
        func gateTick(_ time:Double,_ timeout:Bool=false,_ permission:Bool=true){
            let decision=gate.firstReveal(enabled:true,permitted:permission,target:gateTarget,now:time,timedOut:timeout)
            decision.present(apply:{
                gatePanel.setFrame(decision == .head ? headFrame:sideFrame,display:false)
                return true
            },reveal:{firstFrames.append(gatePanel.frame);gatePanel.orderFrontRegardless()})
        }
        gate.record(target:gateTarget,occupied:false,at:1)
        gateTick(1.05);precondition(!gatePanel.isVisible && firstFrames.isEmpty)
        gateTick(1.25);precondition(gatePanel.isVisible && firstFrames==[headFrame])
        gatePanel.orderOut(nil);firstFrames.removeAll();gate.reset()
        gate.record(target:gateTarget,occupied:true,at:2)
        gateTick(2);precondition(firstFrames==[sideFrame])
        gatePanel.orderOut(nil);firstFrames.removeAll();gate.reset()
        gateTick(3);precondition(firstFrames.isEmpty && !gatePanel.isVisible)
        gateTick(3.82,true);precondition(firstFrames==[sideFrame])
        gatePanel.orderOut(nil);firstFrames.removeAll();gate.reset()
        gateTick(4,false,false);precondition(firstFrames==[sideFrame])
        gatePanel.orderOut(nil)
        print("PASS first visible AppKit frame: stable clear head, occupied/timeout/denied safe side")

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
        var aboutShown=false
        test.aboutPrompt={aboutShown=true}
        let simplified=test.appearanceMenu()
        guard let aboutIndex=simplified.items.firstIndex(where:{$0.title=="关于 RemiMate"}) else{fatalError("Missing About")}
        simplified.performActionForItem(at:aboutIndex)
        precondition(aboutShown)
        test.aboutPrompt=nil
        print("PASS RemiMate About menu action")

        precondition(simplified.items.first{$0.title=="外观与桌宠"}!.submenu!.items[1].title=="樱花白" && simplified.items.first{$0.title=="外观与桌宠"}!.submenu!.items[2].title=="月夜蓝")
        precondition(simplified.items.filter{$0.submenu != nil}.map(\.title)==["外观与桌宠","用量卡","统计与套餐","服务与工具","数据与隐私","运行与更新"])
        precondition(!simplified.items.contains{$0.title=="任务动作联动"})
        let privacy=simplified.items.first{$0.title=="数据与隐私"}!.submenu!
        guard privacy.items.count==4, privacy.items[2].title==PrivacyFeature.screen.label,
              privacy.items[2].submenu==nil, privacy.items[2].representedObject as? String==PrivacyFeature.screen.rawValue else {
            print("FAIL message avoidance must be a direct Data & Privacy menu item");exit(4)
        }
        precondition(privacy.items[3].title==ResetManualConsent.label && privacy.items[3].state == .off)
        var resetManualActions=0
        test.resetManualConsentChanged={resetManualActions+=1}
        let manualMenu=test.appearanceMenu().items.first{$0.title=="数据与隐私"}!.submenu!
        manualMenu.performActionForItem(at:3);precondition(resetManualActions==1)
        test.resetManualConsentChanged=nil
        precondition(!PrivacyFeature.mouse.allowed(prefs))
        prefs.set(true,forKey:PrivacyFeature.screen.rawValue)
        prefs.set("permissionNeeded",forKey:"headAreaStatus")
        let pendingPrivacy=test.appearanceMenu().items.first{$0.title=="数据与隐私"}!.submenu!
        precondition(pendingPrivacy.items[2].title=="消息避让（待系统授权）" && pendingPrivacy.items[2].state == .on)
        var recoveryAttempts=0
        test.screenRecovery={recoveryAttempts+=1}
        pendingPrivacy.performActionForItem(at:2)
        test.updateTime()
        precondition(recoveryAttempts==1 && PrivacyFeature.screen.allowed(prefs) && test.accessibilityHelp()?.contains("暂时侧边显示")==true && test.toolTip==nil)
        test.screenRecovery=nil
        prefs.removeObject(forKey:PrivacyFeature.screen.rawValue);prefs.removeObject(forKey:"headAreaStatus")
        print("PASS existing message avoidance item shows missing system permission without changing consent")
        // A development installation may have used 1.5-only preferences.
        // These never expose an entry or start a request in the 1.4 build.
        for key in ["stats.v1.ipCheck","stats.v1.resetReminder"] {prefs.set(true,forKey:key)}
        let statsMenu=test.appearanceMenu().items.first{$0.title=="统计与套餐"}!.submenu!
        let expectedStats=StatisticsFeature.allCases.filter{$0 != .taskUsage}.map(\.label)
        precondition(statsMenu.items.filter{!$0.isSeparatorItem}.map(\.title)==expectedStats+["查看统计与套餐…","查看 Token 详情…"])
        var publicOpens=[PublicUtility](),publicToggles=[PublicUtility]()
        test.publicTool={publicOpens.append($0)};test.publicReminder={publicToggles.append($0)}
        let publicMenu=test.appearanceMenu().items.first{$0.title=="服务与工具"}!.submenu!
        precondition(publicMenu.items.filter{!$0.isSeparatorItem}.map(\.title)==PublicUtility.allCases.map(\.label)+PublicUtility.allCases.compactMap(\.reminderLabel))
        for (index,item) in publicMenu.items.enumerated() where !item.isSeparatorItem {publicMenu.performActionForItem(at:index)}
        precondition(publicOpens==PublicUtility.allCases && publicToggles==[.reset,.service])
        precondition(PublicUtility.allCases.allSatisfy{!$0.reminderEnabled(prefs)})
        test.publicTool=nil;test.publicReminder=nil
        print("PASS independent public tool entries, manual IP and explicit reminders without network")
        for key in ["stats.v1.ipCheck","stats.v1.resetReminder"] {prefs.removeObject(forKey:key)}
        var runModeActions=[RunMode]()
        test.runModeChanged={mode in runModeActions.append(mode);prefs.set(mode.rawValue,forKey:RunMode.key)}
        let modes=test.appearanceMenu().items.first{$0.title=="运行与更新"}!.submenu!
        precondition(Array(modes.items.prefix(2)).map(\.title)==["随 Codex 运行","独立运行"] && modes.items[0].state == .on && modes.items[1].state == .off)
        modes.performActionForItem(at:1)
        let selectedModes=test.appearanceMenu().items.first{$0.title=="运行与更新"}!.submenu!
        precondition(runModeActions==[.independent] && selectedModes.items[0].state == .off && selectedModes.items[1].state == .on)
        prefs.removeObject(forKey:RunMode.key);test.runModeChanged=nil
        let fallback=makeStatusMenu(mode:.independent,host:.absent)
        precondition(fallback.items.first(where:{$0.title=="用量卡"})?.submenu?.items.first?.title=="显示用量卡" && fallback.items.first(where:{$0.title=="运行与更新"})?.submenu?.items[1].state == .on)
        let fallbackRun=fallback.items.first(where:{$0.title=="运行与更新"})!.submenu!
        // Independent mode is no longer menu-bar-only: the standalone pet
        // remains usable even with its menu-bar icon hidden.
        precondition(fallbackRun.items.contains{$0.title=="Codex 未运行 · 独立运行"})
        precondition(!fallbackRun.items.contains{$0.title=="Codex 未运行 · 菜单栏独立使用"})
        print("PASS mutually exclusive run mode menu, default, selected mode and independent menu-bar fallback without showing live UI")
        var updateActions=[String]()
        test.updateCheck={updateActions.append("check")}
        test.updateToggle={updateActions.append("toggle");prefs.set(true,forKey:UpdateCheckPolicy.enabledKey)}
        test.updateTitle={"发现 v1.4.0"}
        prefs.set(true,forKey:UpdateCheckPolicy.installKey)
        let updates=test.appearanceMenu().items.first{$0.title=="运行与更新"}!.submenu!.items.first{$0.title=="软件更新"}!.submenu!
        precondition(updates.items.count==2 && updates.items[0].title.contains("发现 v1.4.0") && updates.items[1].state == .off)
        prefs.removeObject(forKey:UpdateCheckPolicy.installKey)
        updates.performActionForItem(at:0);updates.performActionForItem(at:1)
        precondition(updateActions==["check","toggle"] && test.appearanceMenu().items.first{$0.title=="运行与更新"}!.submenu!.items.first{$0.title=="软件更新"}!.submenu!.items[1].state == .on)
        precondition(!PrivacyFeature.sessions.allowed(prefs) && !PrivacyFeature.online.allowed(prefs))
        test.updateCheck=nil;test.updateToggle=nil;test.updateTitle=nil
        prefs.removeObject(forKey:UpdateCheckPolicy.enabledKey)
        print("PASS update menu explicit action, auto-check default off and isolated consent")
        print("PASS direct message avoidance, simplified permissions, no separate motion switch, appearance labels")
        // Use the isolated preferences from this fixture, never the real
        // installed helper settings or a real account.
        func displayMenu()->NSMenu {
            test.appearanceMenu().items.first{$0.title=="用量卡"}!.submenu!.items.first{$0.title=="用量卡弹出方式"}!.submenu!
        }
        precondition(displayMenu().items[0].state == .on && displayMenu().items[1].state == .off && displayMenu().items[2].state == .off)
        precondition(displayMenu().items[1].title.contains("需授权"))
        prefs.set(1,forKey:PrivacyFeature.mouse.rawValue)
        precondition(!PrivacyFeature.mouse.allowed(prefs))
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
        // Four independent display controls are separate from all persistent
        // history options. Use only the fixture's isolated UserDefaults.
        var metricChanges=0
        test.metricDisplayChanged={metricChanges+=1}
        func metricMenu()->NSMenu {test.appearanceMenu().items.first{$0.title=="用量卡"}!.submenu!}
        precondition(Array(metricMenu().items.prefix(4)).map(\.title)==TaskMetric.allCases.map(\.label))
        precondition(metricMenu().items.prefix(4).allSatisfy{$0.state == .off})
        for i in TaskMetric.allCases.indices {metricMenu().performActionForItem(at:i)}
        precondition(TaskMetric.selected(prefs).count==4 && metricChanges==4)
        precondition(!StatisticsOptions.read(prefs).dailyHistory && !PrivacyFeature.sessions.allowed(prefs))
        let fixture=TokenBatchSnapshot(knownTotal:122000,partial:false,aggregateRate:42,ratePartial:false,phaseLabel:"计算中",details:[],conversationTotal:6580000,conversationPartial:false,elapsed:81)
        test.tokenProvider={fixture};test.updateTime()
        precondition(test.accessibilityLabel()?.contains("本次")==true && test.accessibilityHelp()?.contains("累计")==true && test.toolTip==nil)
        for i in TaskMetric.allCases.indices {metricMenu().performActionForItem(at:i)}
        precondition(TaskMetric.selected(prefs).isEmpty && metricChanges==8 && !StatisticsOptions.read(prefs).taskUsage)
        precondition(test.accessibilityLabel()?.contains("本次")==false)
        test.metricDisplayChanged=nil;test.tokenProvider=nil
        print("PASS isolated four display toggles, immediate clearing, separate menu and no privacy/history changes")
        let dateStore=SubscriptionDateStore(defaults:prefs)
        let dateFixture=SubscriptionDate(kind:.expiry,date:Date().addingTimeInterval(26*86400))!
        dateStore.save(dateFixture)
        precondition(!StatisticsOptions.read(prefs).subscriptionDate && SubscriptionDateCardPreference.enabled(prefs))
        let datePlacement=Placement(frame:normal.frame,below:normal.below,pointer:normal.pointer,side:normal.side)
            .addingSubscriptionDate(visible:normal.frame.insetBy(dx:-50,dy:-60),auxiliary:[],wanted:true)
        precondition(datePlacement.showsSubscriptionDate)
        test.place(datePlacement)
        precondition(test.accessibilityLabel()?.contains("手动套餐日期：到期 ")==true)
        let originalHelp=test.accessibilityHelp()
        for _ in 0..<12 {test.updateTime();precondition(test.toolTip==nil && test.accessibilityLabel()?.contains("手动套餐日期：到期 ")==true)}
        precondition(originalHelp?.contains("手动套餐日期")==true)
        var explanation:String?
        test.cardHelpPrompt={explanation=$0}
        let helpMenu=metricMenu()
        helpMenu.performActionForItem(at:helpMenu.items.firstIndex{$0.title=="用量卡说明…"}!)
        precondition(explanation?.contains("手动套餐日期")==true && explanation?.contains("仅供参考")==true)
        test.cardHelpPrompt=nil
        print("PASS no hover tooltip window, date remains on refresh, all explanation available on explicit menu action")
        var dateDisplayChanges=0
        test.subscriptionDateDisplayChanged={dateDisplayChanges+=1}
        func toggleDateMenu(){
            let menu=metricMenu();let index=menu.items.firstIndex{$0.title=="套餐日期"}!
            menu.performActionForItem(at:index)
        }
        precondition(metricMenu().items.first{$0.title=="套餐日期"}?.state == .on)
        toggleDateMenu()
        precondition(!SubscriptionDateCardPreference.enabled(prefs) && test.accessibilityLabel()?.contains("手动套餐日期")==false)
        precondition(dateStore.load()==dateFixture && TaskMetric.selected(prefs).isEmpty && !StatisticsOptions.read(prefs).subscriptionDate)
        toggleDateMenu()
        precondition(SubscriptionDateCardPreference.enabled(prefs) && dateDisplayChanges==2 && test.accessibilityLabel()?.contains("手动套餐日期")==true)
        test.place(normal);test.subscriptionDateDisplayChanged=nil;dateStore.clear()
        precondition(test.accessibilityLabel()?.contains("手动套餐日期")==false)
        print("PASS independent manual subscription date menu, saved date retained, no task metric or privacy/history changes")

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
            let menu=test.appearanceMenu().items.first{$0.title=="外观与桌宠"}!.submenu!
            menu.performActionForItem(at:i)
            let expected=AppearanceMode.allCases[i]
            precondition(test.mode==expected && AppearanceMode.read(prefs)==expected)
            precondition(test.appearanceMenu().items.first{$0.title=="外观与桌宠"}!.submenu!.items[i].state == .on)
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
        // Native visual checks at original and narrow fallback sizes; no
        // changing frame with values/combinations and no account data.
        let allMetrics=Set(TaskMetric.allCases)
        for metric in allMetrics {prefs.set(true,forKey:metric.key)}
        for profile in [PetProfile.remielle,.a] {
            prefs.set(profile.rawValue,forKey:PetProfile.key)
            for (appearance,suffix) in [(light,"light"),(dark,"dark")] {
                for compact in [false,true] {
                    let size=NSSize(width:compact ? width+tip:width,height:compact ? compactHeight:height)
                    let card=Card(frame:NSRect(origin:.zero,size:size));card.preferences=prefs;card.appearance=appearance
                    card.tokenProvider={fixture}
                    let placement=Placement(frame:NSRect(origin:.zero,size:size),below:false,pointer:nil,side:compact ? -1:0)
                    card.configure(Sample(stamp:now,quota:known,id:"metric-demo",finished:now,live:true),placement:placement)
                    precondition(card.frame.size==size && card.accessibilityLabel()?.contains("运行")==true)
                    let bitmap=card.bitmapImageRepForCachingDisplay(in:card.bounds)!
                    card.cacheDisplay(in:card.bounds,to:bitmap)
                    let filename="card-metrics-\(profile.rawValue)-\(suffix)-\(compact ? "compact":"full").png"
                    try! bitmap.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent(filename))
                }
            }
        }
        // Exercise actual themed painter for every metric selection at the
        // three ordinary sizes and both vertical pointers; do not retain 320
        // image files, only one representative per theme/size.
        dateStore.save(dateFixture)
        let metrics=TaskMetric.allCases
        var datePaints=0
        for palette in BubbleStyle.allCases {
            for (layout,baseWidth,baseHeight,side,below) in [("full",width,height,0,false),("below",width,height,0,true),("side",width+tip,sideHeight,-1,false),("compact",width+tip,compactHeight,1,false),("narrow249",CGFloat(249),sideHeight,1,false),("narrow241",CGFloat(241),sideHeight,-1,false)] {
                let base=Placement(frame:NSRect(x:50,y:80,width:baseWidth,height:baseHeight),below:below,pointer:side==0 ? width/2:baseHeight/2,side:side)
                let placement=base.addingSubscriptionDate(visible:NSRect(x:0,y:0,width:500,height:500),auxiliary:[],wanted:true)
                precondition(placement.showsSubscriptionDate && placement.baseHeight==baseHeight)
                let size=placement.frame.size
                for bits in 0..<(1<<metrics.count) {
                    autoreleasepool {
                        for (index,metric) in metrics.enumerated(){prefs.set((bits & (1<<index)) != 0,forKey:metric.key)}
                        let card=Card(frame:NSRect(origin:.zero,size:size))
                        card.preferences=prefs;card.fixtureStyle=palette;card.tokenProvider={fixture}
                        card.configure(Sample(stamp:now,quota:known,id:"date-demo",finished:now,live:true),placement:placement)
                        precondition(card.style==palette && card.accessibilityLabel()?.contains("手动套餐日期：到期 ")==true)
                        precondition(card.frame.size==size)
                        let bitmap=card.bitmapImageRepForCachingDisplay(in:card.bounds)!
                        card.cacheDisplay(in:card.bounds,to:bitmap)
                        if bits==(1<<metrics.count)-1 {
                            let filename="card-date-\(palette.rawValue)-\(layout).png"
                            try! bitmap.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent(filename))
                        }
                        datePaints+=1
                    }
                }
            }
        }
        precondition(datePaints==BubbleStyle.allCases.count*6*(1<<metrics.count))
        // Maximum representable counters and long duration, far civil date,
        // pending authorization, plus both quota windows: all synthetic.
        let longDate=SubscriptionDate(kind:.expiry,year:9999,month:12,day:31)!
        dateStore.save(longDate)
        let longMetrics=TokenBatchSnapshot(knownTotal:Int64.max,partial:true,aggregateRate:999999,ratePartial:true,phaseLabel:"计算中",details:[],conversationTotal:Int64.max,conversationPartial:true,elapsed:999999999999)
        let longQuota=Limits(limit_id:"codex",plan_type:"plus",
            primary:WindowQuota(used_percent:12,window_minutes:300,resets_at:now+17940),
            secondary:WindowQuota(used_percent:23,window_minutes:10080,resets_at:now+604740))
        prefs.set(true,forKey:PrivacyFeature.screen.rawValue);prefs.set("permissionNeeded",forKey:"headAreaStatus")
        for metric in metrics {prefs.set(true,forKey:metric.key)}
        for palette in BubbleStyle.allCases {
            for narrow:CGFloat in [249,241] {
                let p=Placement(frame:NSRect(x:0,y:0,width:narrow,height:sideHeight+Placement.subscriptionDateRowHeight),below:false,pointer:61.5,side:1,showsSubscriptionDate:true)
                let card=Card(frame:NSRect(origin:.zero,size:p.frame.size));card.preferences=prefs;card.fixtureStyle=palette;card.tokenProvider={longMetrics}
                card.configure(Sample(stamp:now,quota:longQuota,id:"long-narrow-demo",finished:now,live:true),placement:p)
                precondition(card.accessibilityLabel()?.contains("本次")==true && card.accessibilityLabel()?.contains("累计")==true &&
                    card.accessibilityLabel()?.contains("运行")==true && card.accessibilityLabel()?.contains("手动套餐日期")==true)
                let bitmap=card.bitmapImageRepForCachingDisplay(in:card.bounds)!
                card.cacheDisplay(in:card.bounds,to:bitmap)
                try! bitmap.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent("card-narrow-long-\(palette.rawValue)-\(Int(narrow)).png"))
            }
        }
        prefs.removeObject(forKey:PrivacyFeature.screen.rawValue);prefs.removeObject(forKey:"headAreaStatus")
        print("PASS exact narrow vertical card, complete long metric labels, date and permission state, five palettes")
        dateStore.clear()
        print("PASS subscription row on all palettes/layouts/metric combinations \(datePaints)")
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
            if let target=self.anchor.headTarget {
                let original=window.frame
                self.previewHeadAvoidance=true
                self.headObservation.record(target:target,occupied:true,at:ProcessInfo.processInfo.systemUptime)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.28){
                    precondition([width+tip,249,241].contains(window.frame.width) && window.frame.height==sideHeight && v.bounds.size==window.frame.size && self.expiry===initial)
                    precondition(window.frame==self.anchor.placement(occupied:true)?.frame)
                    print("Live side frame",window.frame)
                    self.headObservation.record(target:target,occupied:false,at:ProcessInfo.processInfo.systemUptime)
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+0.61){
                    precondition(window.frame==original && v.bounds.size==original.size && self.expiry===initial)
                    self.previewHeadAvoidance=nil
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
                    let items=live.appearanceMenu().items.first{$0.title=="外观与桌宠"}!.submenu!.items.first{$0.title=="匹配桌宠"}!.submenu!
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
let delegate=MainActor.assumeIsolated { Agent() }
app.setActivationPolicy(.accessory)
app.delegate=delegate
app.run()
