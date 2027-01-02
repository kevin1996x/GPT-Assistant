import Foundation
import Darwin

/// Strict numeric subset of Codex's TokenUsage. Cached input and reasoning
/// output are subsets, not additional consumption.
struct DailyTokenCounts: Equatable {
    let input:Int64
    let output:Int64
    var total:Int64 {input+output}
    init?(input:Int64,output:Int64,total:Int64?=nil,cached:Int64?=nil,reasoning:Int64?=nil){
        guard (0...1_000_000_000_000).contains(input),
              (0...1_000_000_000_000).contains(output),
              total.map({$0==input+output}) ?? true,
              cached.map({(0...input).contains($0)}) ?? true,
              reasoning.map({(0...output).contains($0)}) ?? true else{return nil}
        self.input=input; self.output=output
    }
    func delta(from before:Self)->Self? {
        Self(input:input-before.input,output:output-before.output)
    }
}
struct DailyTokenDay {
    let date:Date
    /// nil means no confirmed observation, not zero consumption.
    let knownTokens:Int64?
}
enum TokenHistoryPeriod:Int,CaseIterable {
    case seven=7,thirty=30,ninety=90
    var days:Int {rawValue}
    var label:String {"近 \(days) 天"}
    static func normalize(_ days:Int)->Int {Self(rawValue:days)?.days ?? 7}
}
enum TokenChartGranularity:Int,CaseIterable {
    case daily,weekly
    var label:String {self == .daily ? "按日":"按周"}
}
enum TokenChartMode:Int,CaseIterable {
    case bars,line,combined
    var label:String {["柱状","折线","柱线组合"][rawValue]}
}
struct TokenHistoryBucket {
    let start:Date,end:Date,knownTokens:Int64?,observedDays:Int,dayCount:Int
    // Contiguous runs of known observations only, including explicit zero.
    static func lineRuns(_ buckets:[Self])->[[Int]] {
        var runs=[[Int]]()
        for index in buckets.indices where buckets[index].knownTokens != nil {
            if let last=runs.last?.last,last==index-1 {runs[runs.count-1].append(index)}
            else {runs.append([index])}
        }
        return runs
    }
}
struct DailyTokenReport {
    let days:[DailyTokenDay]
    let calendar:Calendar
    let knownTotal:Int64?
    let filesRead:Int
    let boundedOrIncomplete:Bool
    func buckets(_ granularity:TokenChartGranularity)->[TokenHistoryBucket] {
        if granularity == .daily {
            return days.map{TokenHistoryBucket(start:$0.date,end:$0.date,knownTokens:$0.knownTokens,observedDays:$0.knownTokens==nil ? 0:1,dayCount:1)}
        }
        // Week starts Monday in local calendar; only dates inside the selected
        // interval count, never pad missing days to zero or pull prior weeks in.
        var groups=[[DailyTokenDay]]()
        var priorMonday:Date?
        for day in days {
            let weekday=calendar.component(.weekday,from:day.date)
            let monday=calendar.date(byAdding:.day,value:-((weekday+5)%7),to:calendar.startOfDay(for:day.date))
            if !groups.isEmpty,monday==priorMonday {groups[groups.count-1].append(day)}
            else{groups.append([day]);priorMonday=monday}
        }
        return groups.compactMap{group in
            guard let first=group.first,let last=group.last else{return nil}
            let observed=group.compactMap(\.knownTokens)
            var amount:Int64=0;var overflow=false
            for item in observed {
                let (next,failed)=amount.addingReportingOverflow(item);if failed{overflow=true;break};amount=next
            }
            return TokenHistoryBucket(start:first.date,end:last.date,knownTokens:observed.isEmpty || overflow ? nil:amount,
                observedDays:observed.count,dayCount:group.count)
        }
    }
}
/// One chronological cursor per independently verified root session.
struct DailyTokenCursor {
    fileprivate var root=false
    fileprivate var fresh=false
    fileprivate var prior:DailyTokenCounts?
    fileprivate var stamp:Date?
    fileprivate var timelineStamp:Date?
    fileprivate var turn:String?
    fileprivate var model:String?
    fileprivate var newTurn=true
    fileprivate var lifecycleBlocked=false
    mutating func startFreshRoot(){self=Self();root=true;fresh=true}
    mutating func startRootTail(){self=Self();root=true}
    mutating func startSubagent(){self=Self()}
    mutating func startTurn(_ id:String){
        guard root,turn != id else{return}
        if turn != nil && turn != id {fresh=false;prior=nil}
        turn=id;model=nil;newTurn=true;lifecycleBlocked=false
    }
    mutating func bindModel(_ name:String,turn id:String){
        guard turn==id else{if turn != nil{invalidateLifecycle()};return}
        if let model=model,model != name {prior=nil;fresh=false;newTurn=true}
        model=name
    }
    mutating func endTurn(_ id:String){
        guard turn==id else{return}
        turn=nil; model=nil; fresh=false
    }
    // Missing, unparseable, truncated or discontinuous records are not a
    // trustworthy boundary. Retain no invented baseline.
    mutating func invalidate(){prior=nil;fresh=false;newTurn=true}
    mutating func invalidateLifecycle(){invalidate();turn=nil;model=nil;lifecycleBlocked=true}
    mutating func acceptTimestamp(_ date:Date,now:Date)->Bool {
        guard date.timeIntervalSince1970.isFinite,date<=now,timelineStamp.map({date>=$0}) ?? true else{invalidateLifecycle();return false}
        timelineStamp=date;return true
    }
}
struct DailyTokenAccumulator {
    let calendar:Calendar
    let now:Date
    let start:Date
    private let dayStarts:[Date]
    private var amounts:[Date:Int64]=[:]
    private(set) var filesRead=0
    private(set) var boundedOrIncomplete=false
    init(calendar:Calendar,days:Int,now:Date){
        self.calendar=calendar;self.now=now
        let today=calendar.startOfDay(for:now)
        let n=TokenHistoryPeriod.normalize(days)
        let dates=(0..<n).reversed().compactMap{calendar.date(byAdding:.day,value:-$0,to:today)}.map{calendar.startOfDay(for:$0)}
        dayStarts=dates
        start=dates.first ?? today
    }
    mutating func noteIncomplete(){boundedOrIncomplete=true}
    mutating func noteRead(){filesRead+=1}
    mutating func ingest(cursor:inout DailyTokenCursor,date:Date,cumulative:DailyTokenCounts,last:DailyTokenCounts?){
        guard cursor.root else{return}
        guard cursor.acceptTimestamp(date,now:now),cursor.stamp.map({date>=$0}) ?? true else{cursor.invalidate();noteIncomplete();return}
        let previous=cursor.prior
        cursor.stamp=date; cursor.prior=cumulative
        let first=cursor.newTurn
        var amount:Int64?
        if let previous=previous {
            guard let delta=cumulative.delta(from:previous) else {
                cursor.fresh=false;noteIncomplete();return
            }
            // Rate-limit-only updates can re-emit the same total and stale last.
            if delta.total==0 {return}
            // Daily attribution is to the usage event, not to a turn wall clock.
            // If the bounded tail began mid-turn, a verified root session can
            // still contribute exact checked *subsequent* deltas. Never accept
            // the first cumulative value, or an explicit ambiguous child turn.
            guard !cursor.lifecycleBlocked else {noteIncomplete();return}
            if cursor.turn != nil && cursor.model != nil {
                guard (last.map({$0==delta}) ?? !first) else {
                    cursor.fresh=false;noteIncomplete();return
                }
            } else {
                noteIncomplete()
                guard last==delta else{return}
            }
            amount=delta.total
        } else if cursor.fresh,cursor.turn != nil,cursor.model != nil,last==cumulative {
            amount=cumulative.total
        } else {noteIncomplete()}
        cursor.fresh=false;cursor.newTurn=false
        guard let amount=amount,amount>=0 else{return}
        let day=calendar.startOfDay(for:date)
        guard day>=start,day<=calendar.startOfDay(for:now) else{return}
        let (next,overflow)=(amounts[day] ?? 0).addingReportingOverflow(amount)
        if overflow {noteIncomplete();return}
        amounts[day]=next
    }
    var report:DailyTokenReport {
        let rows=dayStarts.map{DailyTokenDay(date:$0,knownTokens:amounts[$0])}
        var total:Int64=0
        for value in amounts.values {
            let (next,overflow)=total.addingReportingOverflow(value)
            if overflow{return DailyTokenReport(days:rows,calendar:calendar,knownTotal:nil,filesRead:filesRead,boundedOrIncomplete:true)}
            total=next
        }
        return DailyTokenReport(days:rows,calendar:calendar,knownTotal:amounts.isEmpty ? nil:total,filesRead:filesRead,boundedOrIncomplete:boundedOrIncomplete)
    }
}

/// On-demand bounded historical scanner. Uses existing descriptor-checked
/// SessionFile.open instead of accepting arbitrary paths or reading the app's
/// credential/cache stores. No private data is persisted or exposed to UI.
enum TokenDailyHistory {
    private static let maxFiles=48
    private static let maxFileBytes=1024*1024
    private static let maxTotalBytes=24*1024*1024
    private static let maxLineBytes=64*1024
    private static let maxDirectoryEntries=2000

    private struct Source:Decodable {
        enum Kind {case root,subagent,unknown}
        let kind:Kind
        init(from decoder:Decoder)throws{
            if let str=try? decoder.singleValueContainer().decode(String.self){
                kind = str.isEmpty || str.utf8.count>128 ? .unknown : (str.lowercased().contains("subagent") ? .subagent:.root)
            } else if let dict=try? decoder.container(keyedBy:K.self){
                kind=dict.contains(.subagent) ? .subagent:.unknown
            } else {kind = .unknown}
        }
        private enum K:String,CodingKey {case subagent}
    }
    private struct Count:Decodable {
        let input_tokens,output_tokens,total_tokens,cached_input_tokens,reasoning_output_tokens:Int64?
        var validated:DailyTokenCounts?{
            guard let i=input_tokens,let o=output_tokens else{return nil}
            return DailyTokenCounts(input:i,output:o,total:total_tokens,cached:cached_input_tokens,reasoning:reasoning_output_tokens)
        }
    }
    private struct Row:Decodable {
        let timestamp:String?
        let type:String
        let payload:Payload
        struct Payload:Decodable{
            let type,id,turn_id,root_turn_id,model:String?
            let source:Source?
            let info:Info?
        }
        struct Info:Decodable{
            let total_token_usage,last_token_usage:Count?
        }
    }
    // Instantiate per scan to avoid mutable formatter access across windows.
    private static func timestamp(_ value:String?,_ fractional:ISO8601DateFormatter,_ plain:ISO8601DateFormatter)->Date?{
        guard let value=value,value.utf8.count<=64 else{return nil}
        return fractional.date(from:value) ?? plain.date(from:value)
    }
    private static func safeDirectoryChain(_ url:URL)->Bool {
        let path=url.standardizedFileURL.path
        let absolute=(path.hasPrefix("/var/") || path.hasPrefix("/tmp/")) ? "/private"+path:path
        var current=""
        for component in URL(fileURLWithPath:absolute).pathComponents.dropFirst(){
            current+="/"+component
            var st=stat()
            guard lstat(current,&st)==0,st.st_mode&S_IFMT==S_IFDIR else{return false}
        }
        return true
    }
    static func scan(root:URL,days:Int,calendar:Calendar = .current,now:Date=Date(),
                     detailSink:((TokenTaskReport?,TokenDetailEvent?)->Void)?=nil, cancelled:()->Bool)->DailyTokenReport? {
        guard !cancelled() else{return nil}
        var a=DailyTokenAccumulator(calendar:calendar,days:days,now:now)
        guard safeDirectoryChain(root) else{a.noteIncomplete();return a.report}
        let fm=FileManager.default
        let decoder=JSONDecoder()
        let fractional=ISO8601DateFormatter();fractional.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        let plain=ISO8601DateFormatter()
        let folderFormat=DateFormatter()
        folderFormat.calendar=Calendar(identifier:.gregorian);folderFormat.locale=Locale(identifier:"en_US_POSIX")
        folderFormat.timeZone=calendar.timeZone;folderFormat.dateFormat="yyyy/MM/dd"
        let keys:Set<URLResourceKey>=[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.contentModificationDateKey]
        // Date folders can follow UTC or local calendar. One neighboring day
        // on either side covers the zone boundary; longer-lived older logs
        // are explicitly outside this bounded local-history estimate.
        var dirs=[URL]()
        for offset in -1...TokenHistoryPeriod.normalize(days) {
            if let date=calendar.date(byAdding:.day,value:-offset,to:now){
                dirs.append(root.appendingPathComponent(folderFormat.string(from:date),isDirectory:true))
            }
        }
        var candidates=[(URL,Date)]()
        var entries=0
        for dir in dirs {
            if cancelled(){return nil}
            // Reject parent symlinks before listing; SessionFile.open additionally
            // re-verifies the actual opened descriptor before any data read.
            guard safeDirectoryChain(dir) else{continue}
            var directoryError=false
            guard let enumerator=fm.enumerator(at:dir,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles,.skipsSubdirectoryDescendants,.skipsPackageDescendants],errorHandler:{_,_ in directoryError=true;return false}) else{a.noteIncomplete();continue}
            for case let file as URL in enumerator {
                entries+=1
                if cancelled(){return nil}
                if entries>maxDirectoryEntries{a.noteIncomplete();break}
                guard file.lastPathComponent.hasPrefix("rollout-"),file.pathExtension=="jsonl",
                      let attrs=try? file.resourceValues(forKeys:keys),attrs.isRegularFile==true,
                      attrs.isSymbolicLink != true,let mtime=attrs.contentModificationDate,
                      mtime>=a.start.addingTimeInterval(-24*3600) else{continue}
                candidates.append((file,mtime))
                // Keep only the newest bounded set; don't retain arbitrary paths.
                if candidates.count>maxFiles*2 {
                    candidates.sort{$0.1>$1.1};candidates.removeLast(candidates.count-maxFiles);a.noteIncomplete()
                }
            }
            if directoryError {a.noteIncomplete()}
            if entries>maxDirectoryEntries{break}
        }
        candidates.sort{$0.1>$1.1}
        if candidates.count>maxFiles {a.noteIncomplete()}
        var remaining=maxTotalBytes
        var sessionIDs=Set<String>()
        for (file,_) in candidates.prefix(maxFiles) {
            if cancelled(){return nil}
            guard remaining>0 else{a.noteIncomplete();break}
            guard let handle=SessionFile.open(file,root:root) else{a.noteIncomplete();continue}
            defer{try? handle.close()}
            // Read only the bounded first record to verify source and dedup
            // renamed/copied logs using their ephemeral session identity.
            guard let end=try? handle.seekToEnd(),end>0,
                  (try? handle.seek(toOffset:0)) != nil,
                  let prefix=try? handle.read(upToCount:min(maxLineBytes,remaining)),
                  let nl=prefix.firstIndex(of:10) else{a.noteIncomplete();continue}
            remaining-=prefix.count
            guard let meta=try? decoder.decode(Row.self,from:prefix.prefix(upTo:nl)),meta.type=="session_meta",
                  let source=meta.payload.source else{a.noteIncomplete();continue}
            if source.kind == .subagent {continue}
            guard source.kind == .root,let id=meta.payload.id,!id.isEmpty,id.utf8.count<=256 else{a.noteIncomplete();continue}
            var scope=DesktopTurnScope()
            scope.classify(Data(prefix[..<nl]))
            if scope.excluded {continue}
            if !sessionIDs.insert(id).inserted {a.noteIncomplete();continue}
            var detailTracker=TokenUsageTracker(detailEnabled:detailSink != nil)
            let limit=min(maxFileBytes,remaining)
            guard limit>0 else{a.noteIncomplete();break}
            let start=end-UInt64(min(UInt64(limit),end))
            var cursor=DailyTokenCursor()
            if start==0 {cursor.startFreshRoot()} else{cursor.startRootTail();a.noteIncomplete()}
            if detailSink != nil {detailTracker.inspectOrigin(Data(prefix[..<nl]),fullFileStart:start==0)}
            guard (try? handle.seek(toOffset:start)) != nil,
                  let data=try? handle.read(upToCount:Int(end-start)) else{a.noteIncomplete();continue}
            remaining-=data.count;a.noteRead()
            // Never parse a partial prefix/suffix from a bounded tail.
            let first=start>0 ? data.firstIndex(of:10).map{$0+1}:data.startIndex
            guard let from=first,let last=data.lastIndex(of:10),from<last else{a.noteIncomplete();continue}
            if last+1<data.endIndex {a.noteIncomplete()}
            for line in data[from..<last].split(separator:10,omittingEmptySubsequences:true){
                if cancelled(){return nil}
                guard line.count<maxLineBytes else{
                    cursor.invalidate();a.noteIncomplete()
                    if let detailSink,let report=detailTracker.invalidate(at:now.timeIntervalSince1970,ending:false){detailSink(report,nil)}
                    continue
                }
                if let detailSink {
                    let reports=detailTracker.ingest(Data(line),since:a.start.timeIntervalSince1970,now:now.timeIntervalSince1970,
                        time:{timestamp($0,fractional,plain)?.timeIntervalSince1970 ?? 0})
                    for report in reports {detailSink(report,nil)}
                    if let event=detailTracker.detailEvent {detailSink(nil,event)}
                }
                // Skip content-bearing records unless they might carry the
                // relevant metadata. Never decode their arbitrary text fields.
                if !line.contains(34){continue}
                if line.range(of:Data("\"token_count\"".utf8))==nil &&
                   line.range(of:Data("\"task_started\"".utf8))==nil &&
                   line.range(of:Data("\"task_complete\"".utf8))==nil &&
                   line.range(of:Data("\"turn_aborted\"".utf8))==nil &&
                   line.range(of:Data("\"turn_context\"".utf8))==nil {continue}
                guard let row=try? decoder.decode(Row.self,from:line) else{cursor.invalidate();a.noteIncomplete();continue}
                let p=row.payload
                guard scope.accepts(p.turn_id,p.root_turn_id,type:row.type,kind:p.type) else{cursor.invalidateLifecycle();a.noteIncomplete();continue}
                if row.type=="turn_context",let name=p.model,let turn=p.turn_id,
                   name.utf8.count<=256,turn.utf8.count<=256 {
                    guard let eventTime=timestamp(row.timestamp,fractional,plain),cursor.acceptTimestamp(eventTime,now:now) else{cursor.invalidateLifecycle();a.noteIncomplete();continue}
                    cursor.bindModel(name,turn:turn);continue
                }
                guard row.type=="event_msg" else{continue}
                switch p.type {
                case "task_started":
                    guard let turn=p.turn_id,!turn.isEmpty,turn.utf8.count<=256 else{cursor.invalidate();a.noteIncomplete();continue}
                    guard let eventTime=timestamp(row.timestamp,fractional,plain),cursor.acceptTimestamp(eventTime,now:now) else{cursor.invalidateLifecycle();a.noteIncomplete();continue}
                    cursor.startTurn(turn)
                case "task_complete","turn_aborted":
                    if let turn=p.turn_id,let eventTime=timestamp(row.timestamp,fractional,plain),cursor.acceptTimestamp(eventTime,now:now) {cursor.endTurn(turn)} else{cursor.invalidateLifecycle();a.noteIncomplete()}
                case "token_count":
                    guard let info=p.info else{continue}
                    guard let cumulative=info.total_token_usage?.validated else{cursor.invalidate();a.noteIncomplete();continue}
                    let last=info.last_token_usage?.validated
                    guard info.last_token_usage==nil || last != nil,
                          let stamp=timestamp(row.timestamp,fractional,plain) else{cursor.invalidate();a.noteIncomplete();continue}
                    a.ingest(cursor:&cursor,date:stamp,cumulative:cumulative,last:last)
                default: break
                }
            }
        }
        return cancelled() ? nil:a.report
    }
    static func detailCollection(root:URL,days:Int,calendar:Calendar = .current,now:Date=Date(),cancelled:()->Bool)->TokenDetailCollection? {
        var collection=TokenDetailCollection()
        guard let result=scan(root:root,days:days,calendar:calendar,now:now,detailSink:{collection.ingest($0,$1)},cancelled:cancelled) else{return nil}
        if result.boundedOrIncomplete {collection.noteGap()}
        return collection
    }

}
