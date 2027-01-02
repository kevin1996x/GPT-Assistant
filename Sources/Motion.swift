import Foundation
import Darwin

struct Rhythm {
    private struct Track:Decodable {let code:String;let delay:[Int]}
    private struct Sheet:Decodable {let states:[Track]}
    private let tracks:[Track]
    init(_ url:URL)throws {
        tracks=try JSONDecoder().decode(Sheet.self,from:Data(contentsOf:url)).states
        guard tracks.map({$0.code}) == ["idle","running-right","running-left","waving","jumping","failed","waiting","working","review","look"],
              tracks.dropLast().allSatisfy({$0.delay.count==8 && $0.delay.allSatisfy{1...2000 ~= $0}}) else {throw CocoaError(.fileReadCorruptFile)}
    }
    func length(_ row:Int)->Double {Double(tracks[row].delay.reduce(0,+))/1000}
    func frame(_ row:Int,_ elapsed:Double)->Pose {
        var ms=Int(max(0,elapsed)*1000) % tracks[row].delay.reduce(0,+)
        for (index,delay) in tracks[row].delay.enumerated(){
            if ms<delay {return Pose(row:row,column:index)}
            ms-=delay
        }
        return Pose(row:row,column:0)
    }
}
struct Pose:Equatable {let row,column:Int}
enum Signal:Equatable {case start(String),ask(String),reply(String),end(String,Bool),cancel(String)}

struct MotionClock {
    let sheet:Rhythm
    private var active=[String:Double]()
    private var waiting=[String:Double]()
    private var recent=Set<String>()
    private var recentOrder=[String]()
    private var result:(row:Int,start:Double)?
    private var hello:Double?
    private var lastVisible:Double?
    init(_ sheet:Rhythm,greet:Bool){self.sheet=sheet;hello=greet ? -1:nil}
    var greeting:Bool {if let h=hello {return h < -0.000001};return false}
    var busy:Bool {hello != nil || !active.isEmpty || result != nil}
    mutating func receive(_ signal:Signal,at t:Double){
        switch signal {
        case .start(let id):
            guard !recent.contains(id),active[id]==nil else{return}
            active[id]=t
        case .ask(let id):
            guard active[id] != nil else{return}
            waiting[id]=t;hello=nil;result=nil
        case .reply(let id):
            guard waiting.removeValue(forKey:id) != nil else{return}
            active[id]=t
        case .cancel(let id),.end(let id,_):
            guard recent.insert(id).inserted else{return}
            recentOrder.append(id)
            if recentOrder.count>512 {recent.remove(recentOrder.removeFirst())}
            active[id]=nil;waiting[id]=nil
            if case .end(_,let failed)=signal {
                hello=nil
                if waiting.isEmpty {result=(failed ? 5:4,t)}
            }
        }
    }
    mutating func frame(_ now:Double,visible:Bool)->Pose? {
        // Never replay a stale outcome when returning to a different Space.
        active=active.filter{now-($0.value)<3600 || (waiting[$0.key].map{now-$0<3600} ?? false)}
        waiting=waiting.filter{active[$0.key] != nil}
        if let r=result,now-r.start>=sheet.length(r.row)*(r.row==5 ? 3:4){result=nil}
        guard visible else{lastVisible=nil;return nil}
        if let started=waiting.values.max(){
            let time=(now-started).truncatingRemainder(dividingBy:18)
            return time<sheet.length(6)*3 ? sheet.frame(6,time):Pose(row:6,column:4)
        }
        if let r=result{return sheet.frame(r.row,now-r.start)}
        if let h=hello {
            let next=h+max(0,now-(lastVisible ?? now))
            lastVisible=now
            hello=next
            if next < -0.000001 {return nil}
            if next<sheet.length(3)*5 {return sheet.frame(3,next)}
            hello=nil
        }
        if let started=active.values.max(){
            let drawing=sheet.length(7)*8
            let time=(now-started).truncatingRemainder(dividingBy:drawing+sheet.length(8))
            return time<drawing ? sheet.frame(7,time):sheet.frame(8,time-drawing)
        }
        return nil
    }
}

// The production caller supplies the exact approved sessions root. Traverse
// every component with openat and no-follow; verify the opened descriptor,
// not an earlier pathname check. Default root is for isolated fixture callers.
enum SessionFile {
    static func open(_ file:URL,root:URL?=nil)->FileHandle? {
        let base=(root ?? file.deletingLastPathComponent().resolvingSymlinksInPath()).standardizedFileURL
        let target=(root == nil ? base.appendingPathComponent(file.lastPathComponent):file.standardizedFileURL)
        guard target.path.hasPrefix(base.path+"/"),
              root==nil || (target.lastPathComponent.hasPrefix("rollout-") && target.pathExtension=="jsonl") else{return nil}
        return openVerifiedPath(target)
    }
    /// Only the fixed sibling index of an explicitly approved .codex/sessions
    /// directory is eligible. Never accept a caller-supplied index path.
    static func openIndex(sessionsRoot:URL)->FileHandle? {
        let root=sessionsRoot.standardizedFileURL,base=root.deletingLastPathComponent()
        guard root.isFileURL,root.lastPathComponent=="sessions",base.lastPathComponent==".codex" else{return nil}
        var directory=stat()
        guard lstat(root.path,&directory)==0,directory.st_mode&S_IFMT==S_IFDIR,directory.st_uid==geteuid() else{return nil}
        return openVerifiedPath(base.appendingPathComponent("session_index.jsonl"))
    }
    private static func openVerifiedPath(_ target:URL)->FileHandle? {
        // Foundation normalizes /private/var and /private/tmp back to
        // the macOS built-in aliases. Expand only those known system paths,
        // never an arbitrary symlink in the approved session tree.
        let path=target.path
        let absolute=(path.hasPrefix("/var/") || path.hasPrefix("/tmp/")) ? "/private"+path:path
        let components=URL(fileURLWithPath:absolute).pathComponents.dropFirst()
        var fd=Darwin.open("/",O_RDONLY|O_DIRECTORY|O_CLOEXEC)
        guard fd>=0 else{return nil}
        defer {if fd>=0 {Darwin.close(fd)}}
        for (index,name) in components.enumerated() {
            guard name != ".",name != ".." else{return nil}
            let last=index==components.count-1
            let flags=O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC|(last ? 0:O_DIRECTORY)
            let next=Darwin.openat(fd,name,flags)
            guard next>=0 else{return nil}
            Darwin.close(fd);fd=next
        }
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT == S_IFREG,
              info.st_uid==geteuid(),info.st_nlink==1 else{return nil}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        fd = -1
        return handle
    }
}

// Retain only identifiers, cursor metadata and a short-lived change detector. An async tool acknowledgement
// precedes the user's answer, so only the reply marker clears that wait.
struct MotionReader {
    private var turn:String?
    private var tokenTracker=TokenUsageTracker()
    private var collectingTokens=false
    private var tokenReports=[UUID:TokenTaskReport]()
    private mutating func remember(_ report:TokenTaskReport) {tokenReports[report.key]=report}
    mutating func drainTokenReports()->[TokenTaskReport] {
        let reports=Array(tokenReports.values);tokenReports.removeAll(keepingCapacity:true);return reports
    }
    mutating func endTokenTracking(at now:Double)->TokenTaskReport? {tokenTracker.invalidate(at:now,ending:true)}
    mutating func resetTokenTracking(){tokenTracker=TokenUsageTracker();tokenReports.removeAll();collectingTokens=false}
    private var pending=Set<String>()
    private mutating func ask(_ id:String,_ key:String)->Signal? {
        let first=pending.isEmpty
        pending.insert(key)
        return first ? .ask(id):nil
    }
    private mutating func resolve(_ id:String,_ key:String)->Signal? {
        guard pending.remove(key) != nil,pending.isEmpty else{return nil}
        return .reply(id)
    }
    private var offset:UInt64=0
    // The last observed EOF can be ahead of the last complete line. An
    // unfinished record must not be decoded or repeatedly read on every tick.
    private var observedEnd:UInt64?
    var activeTurn:Bool {tokenTracker.current != nil || turn != nil}
    func sizeChanged(_ file:URL,root:URL)->Bool {
        guard let handle=SessionFile.open(file,root:root) else{return false}
        defer {try? handle.close()}
        guard let end=try? handle.seekToEnd() else{return false}
        return end != observedEnd
    }
    private var prefixHash:Int?
    private var prefixLength=0
    private var scope=DesktopTurnScope()
    private struct Row:Decodable {
        let type:String
        let timestamp:String?
        let payload:Payload
        struct Payload:Decodable {
            let type:String?
            let turn_id,root_turn_id,name,role,call_id:String?
            let error:Failure?
            struct Failure:Decodable {init(from decoder:Decoder)throws{}}
        }
    }
    private static let reply=Data("<send_user_message_question_reply>".utf8)
    private static let turnMarker=Data("turn_id".utf8)
    private static let markers=["session_meta","task_started","task_complete","turn_aborted","request_user_input","request_permissions","approval_request","approval_response","request_resolved","send_user_message_question_reply","function_call_output"].map{Data($0.utf8)}
    // Quota reads backwards. Only the Desktop exception needs a forward
    // replay to prove the pair before accepting this exact completion.
    mutating func validatesCompletion(_ id:String,root:String?,preceding:Data)->Bool {
        if scope.desktop {
            for line in preceding.split(separator:10) where line.range(of:Self.turnMarker) != nil {
                guard line.count<65536 else{return false}
                _=parse(line,stamp:0,since:.infinity)
            }
        }
        return scope.accepts(id,root,type:"event_msg",kind:"task_complete")
    }
    mutating func parse(_ data:Data,stamp:Double?=nil,since:Double,
                        time:(String)->Double={_ in 0})->Signal? {
        guard Self.markers.contains(where:{data.range(of:$0) != nil}) ||
              (scope.desktop && data.range(of:Self.turnMarker) != nil),
              let row=try? JSONDecoder().decode(Row.self,from:data) else{return nil}
        if row.type=="session_meta" {scope.classify(data);return nil}
        let p=row.payload
        guard scope.accepts(p.turn_id,p.root_turn_id,type:row.type,kind:p.type),
              (stamp ?? time(row.timestamp ?? ""))>=since else{return nil}
        if row.type=="event_msg" {
            if let id=p.turn_id,!id.isEmpty {
                switch p.type {
                case "task_started":
                    turn=id;pending.removeAll();return .start(id)
                case "task_complete","turn_aborted":
                    if turn==id {turn=nil;pending.removeAll()}
                    return p.type=="turn_aborted" ? .cancel(id):.end(id,p.error != nil)
                default:break
                }
            }
            guard let id=turn,p.turn_id==nil || p.turn_id==id else{return nil}
            switch p.type {
            case "exec_approval_request","apply_patch_approval_request","request_user_input","request_permissions":return ask(id,"sync:"+(p.call_id ?? "event"))
            case "approval_response","request_resolved":return resolve(id,"sync:"+(p.call_id ?? "event"))
            default:return nil
            }
        }
        guard row.type=="response_item",let id=turn else{return nil}
        if p.type=="function_call",let name=p.name,
           ["request_user_input_async","request_user_input","request_permissions"].contains(name) {
            return ask(id,(name.hasSuffix("_async") ? "async:":"sync:")+(p.call_id ?? "event"))
        }
        if p.type=="message",p.role=="user",data.range(of:Self.reply) != nil {
            let questions=pending.filter{$0.hasPrefix("async:")}
            if let match=questions.first(where:{questions.count==1 || data.range(of:Data($0.dropFirst(6).utf8)) != nil}) {
                return resolve(id,match)
            }
        }
        if p.type=="function_call_output",let call=p.call_id {return resolve(id,"sync:"+call)}
        return nil
    }
    mutating func read(_ file:URL,root:URL?=nil,since:Double,tokenSince:Double?=nil,collectTokens:Bool=false,time:(String)->Double)->[Signal] {
        let now=Date().timeIntervalSince1970
        tokenReports.removeAll(keepingCapacity:true)
        if !collectTokens && collectingTokens {resetTokenTracking()}
        guard let handle=SessionFile.open(file,root:root) else{
            if collectTokens,let lost=tokenTracker.invalidate(at:now,ending:true){remember(lost)}
            return []
        }
        defer{try? handle.close()}
        guard let end=try? handle.seekToEnd() else{return []}
        // Detect replacement even when the new file is longer than the old one.
        // Keep only a process-local hash, never the record itself.
        if offset>0 {
            guard (try? handle.seek(toOffset:0)) != nil else{return []}
            let prefix=try? handle.read(upToCount:prefixLength)
            if end<offset || prefix?.hashValue != prefixHash {
                let lost=collectTokens ? tokenTracker.invalidate(at:now,ending:true):nil;self=MotionReader()
                if let lost=lost {remember(lost)}
            }
        }
        observedEnd=end
        let limit:UInt64=collectTokens ? UInt64(TokenUsageTracker.readLimit):1048576
        if offset==0 {
            prefixLength=Int(min(end,128))
            guard (try? handle.seek(toOffset:0)) != nil else{return []}
            prefixHash=(try? handle.read(upToCount:prefixLength))?.hashValue
        }
        if offset==0,end>limit,(try? handle.seek(toOffset:0)) != nil,
           let header=try? handle.read(upToCount:65536),let nl=header.firstIndex(of:10) {
            _=parse(Data(header[..<nl]),since:.infinity)
        }
        if collectTokens && !collectingTokens {
            // Do not read any extra metadata until the independent stats opt-in.
            collectingTokens=true
            if (try? handle.seek(toOffset:0)) != nil,
               let origin=try? handle.read(upToCount:Int(min(end,65536))),let stop=origin.firstIndex(of:10) {
                tokenTracker.inspectOrigin(Data(origin[..<stop]),fullFileStart:offset==0 && end<=limit)
            }
            // When consent changes the animation cursor can already be mid-turn.
            // Prime only the meter, never replay motion or completion signals.
            if offset>0,let cutoff=tokenSince {
                let length=min(offset,1048576)
                if (try? handle.seek(toOffset:offset-length)) != nil,
                   let tail=try? handle.read(upToCount:Int(length)) {
                    for line in tail.split(separator:10).dropFirst(offset>length ? 1:0) {
                        _=tokenTracker.ingest(line,since:cutoff,now:now,time:time)
                    }
                }
            }
        }
        guard end>offset else{return []}
        let start=max(offset,end-min(end,limit))
        var midLine=false
        if start>0,(try? handle.seek(toOffset:start-1)) != nil,let previous=try? handle.read(upToCount:1) {midLine=previous.first != 10}
        if collectTokens,(start>offset || midLine),let lost=tokenTracker.invalidate(at:now,ending:false){remember(lost)}
        guard (try? handle.seek(toOffset:start)) != nil,
              let data=try? handle.read(upToCount:Int(end-start)),let stop=data.lastIndex(of:10) else{return []}
        offset=start+UInt64(stop+1)
        var events=[Signal]()
        let first=midLine ? (data.firstIndex(of:10).map{$0+1} ?? stop+1):0
        guard first<=stop else{return []}
        for line in data[first..<stop].split(separator:10) {
            if let signal=parse(line,since:since,time:time){events.append(signal)}
            if collectTokens {for report in tokenTracker.ingest(line,since:tokenSince ?? since,now:now,time:time) {remember(report)}}
        }
        return events
    }
}
