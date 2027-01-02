import Foundation

enum TokenStatisticsDisclaimer {
    static let full="统计基于本机可读取的记录，可能存在遗漏或估算偏差，仅供参考，不代表官方准确用量及套餐扣减。"
    static let short="本机记录仅供参考，非官方用量及套餐扣减。"
}

/// A verified incremental usage event; session/turn identity is process-local
/// correlation only. No message, account ID or original path is retained.
struct TokenDetailEvent:Equatable {
    let session:String,turn:String,stamp:Double
    let cumulative:TokenUsageCounts,delta:TokenUsageCounts
    var key:TokenDetailEventKey { .init(session:session,turn:turn,input:cumulative.input,output:cumulative.output) }
}
struct TokenDetailEventKey:Hashable {
    let session:String,turn:String,input:Int64,output:Int64
}
struct TokenTimeSpan:Equatable {
    let start:Double,end:Double
}
struct TokenEfficiencyObservation:Equatable {
    var toolCount=0
    var toolIntervals:[TokenTimeSpan]=[]
    var partial=false
}
struct TokenDetailSummary {
    let input:Int64?,output:Int64?,cached:Int64?,reasoning:Int64?
    let requests:Int,partial:Bool
    var total:Int64? {
        guard let input,let output else{return nil}
        let n=input.addingReportingOverflow(output);return n.overflow ? nil:n.partialValue
    }
    var uncached:Int64? {guard let input,let cached,cached<=input else{return nil};return input-cached}
    var cacheRatio:Double? {guard let input,let cached,input>0 else{return nil};return Double(cached)/Double(input)}
}
struct TokenDetailLedger {
    private(set) var events:[TokenDetailEventKey:TokenDetailEvent]=[:]
    private(set) var partial=false
    private let capacity=8192
    mutating func accept(_ event:TokenDetailEvent) {
        guard event.stamp.isFinite,event.stamp>=0,!event.session.isEmpty,!event.turn.isEmpty,
              event.session.utf8.count<=256,event.turn.utf8.count<=256,
              event.delta.input<=event.cumulative.input,event.delta.output<=event.cumulative.output else{partial=true;return}
        if let old=events[event.key] {
            if !old.delta.agrees(with:event.delta) {partial=true}
            return
        }
        guard events.count<capacity else{partial=true;return}
        events[event.key]=event
    }
    mutating func noteGap(){partial=true}
    mutating func clear(){events.removeAll();partial=false}
    mutating func prune(before:Double){events=events.filter{$0.value.stamp>=before}}
    func summary(from:Double,through:Double,session:String?=nil,turn:String?=nil)->TokenDetailSummary {
        let rows=events.values.filter{$0.stamp>=from && $0.stamp<=through && (session==nil || $0.session==session) && (turn==nil || $0.turn==turn)}
        return Self.summarize(rows,partial:partial)
    }
    static func summarize(_ rows:[TokenDetailEvent],partial:Bool)->TokenDetailSummary {
        func sum(_ get:(TokenDetailEvent)->Int64?)->Int64? {
            guard !rows.isEmpty else{return nil}
            var total:Int64=0
            for row in rows {
                guard let count=get(row) else{return nil}
                let n=total.addingReportingOverflow(count);guard !n.overflow else{return nil};total=n.partialValue
            }
            return total
        }
        let input=sum{$0.delta.input},output=sum{$0.delta.output}
        let cached=sum{$0.delta.cached},reasoning=sum{$0.delta.reasoning}
        let requests=rows.filter{$0.delta.total>0}.count
        let overflow=(input != nil && output != nil && input!.addingReportingOverflow(output!).overflow)
        return .init(input:input,output:output,cached:cached,reasoning:reasoning,requests:requests,partial:partial || rows.isEmpty || cached==nil || reasoning==nil || overflow)
    }
    static func union(_ spans:[TokenTimeSpan])->Double? {
        let valid=spans.filter{$0.start.isFinite && $0.end.isFinite && $0.end>=$0.start}.sorted{$0.start<$1.start}
        guard let first=valid.first else{return nil}
        var start=first.start,end=first.end,total=0.0
        for span in valid.dropFirst() {
            if span.start<=end {end=max(end,span.end)}
            else {total+=end-start;start=span.start;end=span.end}
        }
        total+=end-start
        return total.isFinite ? total:nil
    }
}

/// Only an observed below→exhausted official Plus transition qualifies.
/// Window values are device-local lower bounds, not a billing entitlement.
/// Active candidate is ephemeral; the owner can close/restart without
/// reconstructing pre-opt-in events. Persist only final, bounded summaries.
struct PlusWindowSample:Codable,Equatable {
    let account:String,resetAt:Double,windowStart:Double,observedFrom:Double,exhaustedAt:Double
    let knownTokens:Int64?
    let partial:Bool
}
struct PlusWindowMeter {
    private var account:String?,reset:Double?,from:Double?,lastQuota:Double?
    private var seenFull=false
    private var ledger=TokenDetailLedger()
    private let period:Double=18000,jitter:Double=120
    mutating func clear(){self=Self()}
    mutating func noteGap(){ledger.noteGap()}
    mutating func accept(_ event:TokenDetailEvent,at now:Double) {
        guard let from,let reset,let lastQuota,!seenFull,
              event.stamp>=from,event.stamp<reset,now>=event.stamp else{return}
        // Never attribute during unverified identity gaps. No new query is
        // triggered by measurement; use the already authorised live reading.
        guard now-lastQuota<=300,event.stamp>=lastQuota-300 else{ledger.noteGap();return}
        ledger.accept(event)
    }
    mutating func observe(account newAccount:String?,plan:String?,minutes:Int?,used:Double?,reset newReset:Double?,now:Double)->PlusWindowSample? {
        guard let newAccount,newAccount.utf8.count==64,newAccount.allSatisfy({"0123456789abcdef".contains($0)}),
              plan?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()=="plus",minutes==300,
              let used,used.isFinite,used>=0,let newReset,newReset.isFinite,now.isFinite,now>=0,
              newReset>now,newReset-now<=period+jitter else{clear();return nil}
        if account != newAccount {clear();account=newAccount}
        if let lastQuota,now<lastQuota {clear();return nil}
        if let old=reset,abs(old-newReset)>jitter {
            // A different window can be an ordinary rollover or unusual
            // reset; drop the candidate so no old observed increment carries.
            from=nil;seenFull=false;ledger.clear()
        }
        if reset==nil || abs(reset!-newReset)>jitter {reset=newReset}
        if let lastQuota,now-lastQuota>300 {ledger.noteGap()}
        lastQuota=now
        guard let reset else{return nil}
        if used<100 {
            if from==nil && !seenFull {from=now}
            return nil
        }
        guard !seenFull else{return nil};seenFull=true
        guard let from else{return nil}
        let summary=ledger.summary(from:from,through:now)
        return PlusWindowSample(account:newAccount,resetAt:reset,windowStart:reset-period,observedFrom:from,
                                exhaustedAt:now,knownTokens:summary.total,partial:true)
    }
}

enum TokenDetailScope:Int,CaseIterable {
    case conversation,today,seven,thirty
    var label:String {["会话与任务","今天","近7天","近30天"][rawValue]}
    var days:Int {self == .conversation || self == .thirty ? 30:7}
}
struct TokenDetailTaskChoice:Equatable {
    let turn:String, start:Double, lastAt:Double, startKnown:Bool, active:Bool
    func label(calendar:Calendar = .current)->String {
        let f=DateFormatter();f.locale=Locale(identifier:"en_US_POSIX");f.calendar=calendar;f.timeZone=calendar.timeZone;f.dateFormat="MM-dd HH:mm:ss"
        return (startKnown ? "开始 ":"记录 ")+f.string(from:Date(timeIntervalSince1970:start))
    }
}
struct TokenDetailSessionChoice:Equatable {
    let session:String,tasks:[TokenDetailTaskChoice]
}
/// Stable in-memory selection only. A missing record does not silently select
/// a different task during timer/refresh. Closing the detail window clears it.
struct TokenDetailSelection:Equatable {
    private(set) var session:String?,turn:String?
    mutating func reconcile(_ catalog:[TokenDetailSessionChoice]) {
        guard session==nil,let first=catalog.first else{return}
        choose(session:first.session,catalog:catalog)
    }
    mutating func choose(session:String,catalog:[TokenDetailSessionChoice]) {
        guard let choice=catalog.first(where:{$0.session==session}) else{return}
        self.session=session;turn=choice.tasks.first?.turn
    }
    mutating func choose(turn:String?){self.turn=turn}
}
struct TokenDetailRollup {
    let composition:TokenDetailSummary
    let tasks:Int
    let tools:Int?
    let wall:Double?,toolSeconds:Double?,modelSeconds:Double?,speed:Double?
    let partial:Bool
    let rows:[TokenDetailRow]
}
struct TokenDetailRow {
    let number:Int,composition:TokenDetailSummary
    let phase:TokenTaskPhase
    let duration:Double?,tools:Int?,outputSpeed:Double?
    let speedPartial:Bool
    let sessionID:String?,turnID:String?,start:Double,startKnown:Bool
    private static func oneDecimal(_ value:Double)->String {
        let number=String(format:"%.1f",locale:Locale(identifier:"en_US_POSIX"),value)
        return number.hasSuffix(".0") ? String(number.dropLast(2)):number
    }
    static func cacheText(_ ratio:Double?)->String {
        guard let ratio,ratio.isFinite,ratio>=0,ratio<=1 else{return "—"}
        return Self.oneDecimal(ratio*100)+"%"
    }
    static func speedText(_ speed:Double?,partial:Bool)->String {
        guard let speed,speed.isFinite,speed>0,speed<=10000 else{return "—"}
        return (speed<0.05 ? "<0.1":"≈"+Self.oneDecimal(speed))+(partial ? "*":"")
    }
    var cacheHitText:String {Self.cacheText(composition.cacheRatio)}
    var outputSpeedText:String {Self.speedText(outputSpeed,partial:speedPartial)}
    func timeLabel(calendar:Calendar = .current)->String {
        guard start.isFinite,start>=0 else{return "时间未知"}
        let f=DateFormatter();f.locale=Locale(identifier:"en_US_POSIX");f.calendar=calendar;f.timeZone=calendar.timeZone;f.dateFormat="MM-dd HH:mm"
        return f.string(from:Date(timeIntervalSince1970:start))
    }
    func title(_ names:[String:String],calendar:Calendar = .current)->String {
        sessionID.flatMap{names[$0]} ?? ("未命名会话 · "+timeLabel(calendar:calendar))
    }
    func subtitle(calendar:Calendar = .current)->String {
        (startKnown ? "开始 ":"记录 ")+timeLabel(calendar:calendar)
    }
}
struct TokenDetailCollection {
    private struct Identity:Hashable {let session:String,turn:String}
    private var ledger=TokenDetailLedger()
    private var reports:[Identity:TokenTaskReport]=[:]
    private var incomplete=false
    mutating func ingest(_ report:TokenTaskReport?,_ event:TokenDetailEvent?) {
        if let event {ledger.accept(event)}
        if let report,let session=report.sessionID,let turn=report.turnID {
            let key=Identity(session:session,turn:turn)
            if let old=reports[key] {
                if old.lastAt>report.lastAt{return}
                if old.knownTotal != nil,report.knownTotal==nil {incomplete=true;return}
            } else if reports.count>=1024 {incomplete=true;return}
            reports[key]=report
        }
    }
    mutating func noteGap(){incomplete=true;ledger.noteGap()}
    func composition(from:Double,through:Double)->TokenDetailSummary {ledger.summary(from:from,through:through)}
    func sessionChoices(now:Date)->[TokenDetailSessionChoice] {
        let stamp=now.timeIntervalSince1970
        var sessions:[String:[TokenDetailTaskChoice]]=[:]
        for report in reports.values {
            guard let session=report.sessionID,let turn=report.turnID,
                  report.start.isFinite,report.lastAt.isFinite,report.start<=stamp else{continue}
            let active=report.end==nil && stamp-report.lastAt<=1800 && stamp>=report.lastAt
            sessions[session,default:[]].append(.init(turn:turn,start:report.start,lastAt:report.lastAt,startKnown:report.timingKnown,active:active))
        }
        func recent(_ a:TokenDetailTaskChoice,_ b:TokenDetailTaskChoice)->Bool {
            if a.active != b.active{return a.active}
            if a.lastAt != b.lastAt{return a.lastAt>b.lastAt}
            if a.start != b.start{return a.start>b.start}
            return a.turn<b.turn
        }
        return sessions.map{TokenDetailSessionChoice(session:$0.key,tasks:$0.value.sorted(by:recent))}.sorted{
            let a=$0.tasks[0],b=$1.tasks[0]
            if a.active != b.active{return a.active}
            if a.lastAt != b.lastAt{return a.lastAt>b.lastAt}
            if a.start != b.start{return a.start>b.start}
            return $0.session<$1.session
        }
    }
    func rollup(_ scope:TokenDetailScope,now:Date,calendar:Calendar = .current,selection:TokenDetailSelection?=nil)->TokenDetailRollup {
        let stamp=now.timeIntervalSince1970
        let ordered=reports.values.sorted{($0.start,$0.lastAt)<($1.start,$1.lastAt)}
        var selected:[TokenTaskReport],from=0.0
        var selection=selection ?? TokenDetailSelection()
        switch scope {
        case .conversation:
            selection.reconcile(sessionChoices(now:now))
            selected=ordered.filter{report in
                selection.session != nil && report.sessionID==selection.session && (selection.turn==nil || report.turnID==selection.turn) && report.start<=stamp
            }
        case .today,.seven,.thirty:
            let days=scope == .today ? 1:scope.days
            from=(calendar.date(byAdding:.day,value:1-days,to:calendar.startOfDay(for:now)) ?? now).timeIntervalSince1970
            selected=ordered.filter{($0.end ?? stamp)>=from && $0.start<=stamp}
        }
        var scoped=TokenDetailLedger()
        let keys=Set(selected.compactMap{report -> Identity? in guard let s=report.sessionID,let t=report.turnID else{return nil};return Identity(session:s,turn:t)})
        for event in ledger.events.values where event.stamp>=from && event.stamp<=stamp &&
            (scope != .conversation || keys.contains(Identity(session:event.session,turn:event.turn))) {scoped.accept(event)}
        if incomplete || ledger.partial || (scope == .conversation && selection.turn==nil) || selected.contains(where:{$0.partial || $0.efficiency?.partial==true || $0.start<from || !$0.timingKnown}){scoped.noteGap()}
        let total=scoped.summary(from:from,through:stamp)
        let walls=selected.compactMap{r -> TokenTimeSpan? in
            guard r.timingKnown else{return nil};let start=max(from,r.start),end=min(stamp,r.end ?? stamp)
            return end>=start ? TokenTimeSpan(start:start,end:end):nil
        }
        let toolIntervals=selected.flatMap{$0.efficiency?.toolIntervals ?? []}.compactMap{s -> TokenTimeSpan? in
            let start=max(from,s.start),end=min(stamp,s.end);return end>=start ? TokenTimeSpan(start:start,end:end):nil
        }
        let completeRange=selected.filter{$0.start>=from}
        let toolCounts=completeRange.compactMap(\.efficiency?.toolCount)
        let model=completeRange.reduce(GenerationTotals()){acc,r in var n=acc;n.output+=r.generation.output;n.seconds+=r.generation.seconds;return n}
        // The scoped ledger has already applied the same temporal/identity
        // filters. Group it once instead of scanning all 8,192 events per row.
        let byTurn=Dictionary(grouping:scoped.events.values,by:{Identity(session:$0.session,turn:$0.turn)})
        let rows=selected.enumerated().map{index,r in
            let events=r.sessionID.flatMap{s in r.turnID.flatMap{t in byTurn[Identity(session:s,turn:t)]}} ?? []
            return TokenDetailRow(number:index+1,composition:TokenDetailLedger.summarize(events,partial:scoped.partial),phase:r.phase,duration:r.duration(at:stamp),tools:r.efficiency?.toolCount,outputSpeed:r.generation.average,
                speedPartial:r.partial || !r.timingKnown || r.generation.incomplete || r.start<from || incomplete,sessionID:r.sessionID,turnID:r.turnID,start:r.start,startKnown:r.timingKnown)
        }
        return TokenDetailRollup(composition:total,tasks:selected.count,tools:toolCounts.isEmpty ? nil:toolCounts.reduce(0,+),
            wall:TokenDetailLedger.union(walls),toolSeconds:toolIntervals.isEmpty ? (toolCounts.count==selected.count && !toolCounts.isEmpty && toolCounts.allSatisfy{$0==0} ? 0:nil):TokenDetailLedger.union(toolIntervals),
            modelSeconds:model.seconds>0 ? model.seconds:nil,speed:model.average,
            partial:total.partial || selected.contains{$0.generation.incomplete || ($0.efficiency?.partial ?? true)},rows:rows)
    }
}

/// Per-scan cancellation is checked before traversal and each bounded record.
final class DetailScanLease: @unchecked Sendable {
    private let lock=NSLock()
    private var stopped=false
    func cancel(){lock.lock();stopped=true;lock.unlock()}
    func cancelled()->Bool {lock.lock();defer{lock.unlock()};return stopped}
}
