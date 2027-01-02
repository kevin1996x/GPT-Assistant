import Foundation

// Only numeric metadata, ephemeral turn/model/call identifiers and timestamps.
// Output includes reasoning; cached input and reasoning output are subsets.
struct TokenUsageCounts:Equatable {
    let input:Int64,output:Int64
    let cached:Int64?,reasoning:Int64?
    var total:Int64 {input+output}
    init?(input:Int64?,output:Int64?,total:Int64?=nil,cached:Int64?=nil,reasoning:Int64?=nil){
        guard let input=input,let output=output,(0...1_000_000_000_000).contains(input),(0...1_000_000_000_000).contains(output),
              total==nil || total==input+output,
              cached==nil || (0...input).contains(cached!),
              reasoning==nil || (0...output).contains(reasoning!) else{return nil}
        self.input=input;self.output=output;self.cached=cached;self.reasoning=reasoning
    }
    static let zero=TokenUsageCounts(input:0,output:0,cached:0,reasoning:0)!
    func delta(from old:Self)->Self? {
        guard input>=old.input,output>=old.output else{return nil}
        let di=input-old.input,dy=output-old.output
        let dc=(cached != nil && old.cached != nil) ? cached!-old.cached!:nil
        let dr=(reasoning != nil && old.reasoning != nil) ? reasoning!-old.reasoning!:nil
        return Self(input:di,output:dy,cached:dc,reasoning:dr)
    }
    func sameUsage(_ other:Self)->Bool {input==other.input && output==other.output}
    func agrees(with other:Self)->Bool {
        sameUsage(other) && (cached==nil || other.cached==nil || cached==other.cached) &&
            (reasoning==nil || other.reasoning==nil || reasoning==other.reasoning)
    }
}

// Only a verified standalone Desktop session can map an outer turn to
// a different local turn. Never infer the pair from a context or completion.
struct DesktopTurnScope {
    private struct Header:Decodable {
        let type:String
        let payload:Metadata
        struct Metadata:Decodable {
            let source,originator,thread_source,id,session_id:String?
            let parent_thread_id,forked_from_id,parent_session_id,subagent,guardian_review:Marker?
            struct Marker:Decodable {init(from decoder:Decoder)throws{}}
        }
    }
    private(set) var desktop=false
    private(set) var excluded=false
    private var local:String?,outer:String?
    private static func valid(_ value:String)->Bool {
        !value.isEmpty && value.utf8.count<=256 && !value.contains(where:{$0.isWhitespace}) && value.rangeOfCharacter(from:.controlCharacters)==nil
    }
    mutating func classify(_ data:Data) {
        guard let row=try? JSONDecoder().decode(Header.self,from:data),row.type=="session_meta" else{excluded=true;return}
        let p=row.payload
        let agent=p.thread_source=="agent_created_thread"
        desktop=agent && (p.source=="vscode" || p.source=="root") && p.originator=="Codex Desktop"
            && p.id==p.session_id && p.id.map(Self.valid)==true
        if (agent && !desktop) || p.parent_thread_id != nil || p.parent_session_id != nil ||
            p.forked_from_id != nil || p.subagent != nil || p.guardian_review != nil ||
            [p.source,p.thread_source].contains(where:{$0?.lowercased().contains("subagent")==true || $0?.lowercased().contains("guardian")==true}) {
            excluded=true
        }
    }
    mutating func accepts(_ id:String?,_ root:String?,type:String,kind:String?)->Bool {
        guard !excluded else{return false}
        guard desktop else{return root==nil || root==id}
        if type=="event_msg",kind=="task_started" {
            guard local==nil,let id,Self.valid(id),let root,Self.valid(root) else{excluded=true;return false}
            local=id;outer=root
            return true
        }
        let ending=type=="event_msg" && (kind=="task_complete" || kind=="turn_aborted")
        if local==nil {return false}
        guard let local, id==nil || id==local, root==nil || root==outer,
              !(ending || type=="turn_context") || id==local else{excluded=true;return false}
        if ending {self.local=nil;outer=nil}
        return true
    }
}

private struct TokenUsageRow:Decodable {
    let type:String
    let timestamp:String?
    let payload:Payload
    struct Origin:Decodable {
        let subagent:Bool
        let root:Bool
        init(from decoder:Decoder)throws {
            if let value=try? decoder.singleValueContainer().decode(String.self) {
                subagent=value.lowercased().contains("subagent")
                root = !value.isEmpty && !subagent && value.utf8.count<=128
            }
            else if let keys=try? decoder.container(keyedBy:Key.self) {subagent=keys.contains(.subagent);root=false}
            else {root=false;subagent=false}
        }
        enum Key:String,CodingKey {case subagent}
    }
    struct Raw:Decodable {
        let counts:TokenUsageCounts?
        enum CodingKeys:String,CodingKey {case input_tokens,output_tokens,total_tokens,cached_input_tokens,reasoning_output_tokens}
        init(from decoder:Decoder)throws {
            let c=try decoder.container(keyedBy:CodingKeys.self)
            func value(_ key:CodingKeys)->Int64? {try? c.decode(Int64.self,forKey:key)}
            // Present but unparseable optional numeric fields are not trustworthy.
            for key in [CodingKeys.total_tokens,.cached_input_tokens,.reasoning_output_tokens] where c.contains(key) {
                if !(try c.decodeNil(forKey:key)) && value(key)==nil {counts=nil;return}
            }
            counts=TokenUsageCounts(input:value(.input_tokens),output:value(.output_tokens),total:value(.total_tokens),
                                    cached:value(.cached_input_tokens),reasoning:value(.reasoning_output_tokens))
        }
    }
    struct Info:Decodable {
        let total_token_usage:Raw?
        let last_token_usage:Raw?
    }
    struct Payload:Decodable {
        let type:String?
        let turn_id,root_turn_id,model,role,name,call_id:String?
        let source:Origin?
        let info:Info?
    }
    static func decode(_ data:Data)->Self? {
        guard data.count<=TokenUsageTracker.readLimit else{return nil}
        return try? JSONDecoder().decode(Self.self,from:data)
    }
}

enum TokenTaskPhase:Equatable {case calculating,generating,paused,finished,unavailable}
struct TokenRateEstimate:Equatable {
    let output:Int64
    let start:Double,end:Double,observed:Double
    var value:Double {Double(output)/(end-start)}
    var valid:Bool {output>0 && end-start>=0.25 && end-start<=120 && value.isFinite && value<=10000 && observed>=end}
}
// Fold only validated, non-duplicate output deltas. No event history is retained.
struct GenerationTotals:Equatable {
    var output=0.0,seconds=0.0
    var incomplete=false
    var average:Double? {
        guard seconds>0,seconds.isFinite else{return nil}
        let speed=output/seconds
        return speed>0 && speed.isFinite && speed<=10000 ? speed:nil
    }
    mutating func record(_ estimate:TokenRateEstimate?) {
        guard let estimate,estimate.valid else{incomplete=true;return}
        output+=Double(estimate.output);seconds+=estimate.end-estimate.start
    }
    static func label(_ speed:Double,partial:Bool,short:Bool=false,card:Bool=false)->String {
        let prefix=(short || card) ? (partial ? "均* ":"均 "):(partial ? "部分平均 ":"平均 ")
        let number=speed<0.5 ? "<1":"≈"+String(Int(speed.rounded()))
        return prefix+number+(short ? " /s":" tok/s")
    }
}
struct TokenTaskReport:Equatable {
    let key:UUID
    let start:Double
    var lastAt:Double
    var end:Double?
    var knownTotal:Int64?
    var partial:Bool
    var phase:TokenTaskPhase
    var estimate:TokenRateEstimate?
    var sessionID:String?=nil
    var turnID:String?=nil
    var conversationTotal:Int64?=nil
    var timingKnown:Bool=true
    var conversationPartial=false
    var generation=GenerationTotals()
    var efficiency:TokenEfficiencyObservation?=nil
    func duration(at now:Double)->Double? {
        let finish=end ?? now
        guard timingKnown,start.isFinite,finish.isFinite,finish>=start else{return nil}
        return finish-start
    }
}

struct TokenUsageTracker {
    // Use the same cap for the incremental window and its metadata decoder.
    // Valid tool output records can exceed 64 KiB. Their bodies are not fields
    // of TokenUsageRow and must never be decoded as strings or retained.
    static let readLimit=2*1024*1024
    private let detailEnabled:Bool
    private(set) var detailEvent:TokenDetailEvent?
    private var detailTools:[String:Double]=[:]
    private var seenDetailTools=Set<String>()
    init(detailEnabled:Bool=false){self.detailEnabled=detailEnabled}
    private mutating func recordDetail(_ stamp:Double,counts:TokenUsageCounts,delta:TokenUsageCounts){
        guard detailEnabled,let sessionID,let turn else{return}
        detailEvent=TokenDetailEvent(session:sessionID,turn:turn,stamp:stamp,cumulative:counts,delta:delta)
    }
    private var scope=DesktopTurnScope()
    private var previous:TokenUsageCounts?
    private var identifiedRoot=false,ignored=false,fresh=false,sawTurn=false
    private var turn:String?,model:String?,sessionID:String?
    private struct SessionIdentity:Decodable {struct Metadata:Decodable {let id:String?};let payload:Metadata}
    // Only structural metadata from the bounded tail, never a prior turn's usage.
    private var pendingTurn:String?,pendingModel:String?
    private(set) var current:TokenTaskReport?
    private var broken=false
    private var segmentStart:Double?,terminal:Double?
    private var tools=Set<String>(),toolCalls=Set<String>(),approvals=Set<String>()
    private var blocking=false,invalidSegment=false,usageWhileBlocked=false,awaitingToolSnapshot=false
    private var lastStamp:Double?
    private static let approval:Set<String>=["exec_approval_request","apply_patch_approval_request","request_user_input","request_permissions"]
    private static let toolKinds:Set<String>=["function_call","custom_tool_call","web_search_call","mcp_tool_call","computer_call","local_shell_call"]
    private static let toolOutputs:Set<String>=["function_call_output","custom_tool_call_output","mcp_tool_call_output","computer_call_output","local_shell_call_output"]

    mutating func inspectOrigin(_ line:Data,fullFileStart:Bool) {
        guard let row=TokenUsageRow.decode(line),row.type=="session_meta" else{return}
        scope.classify(line)
        guard let source=row.payload.source else{return}
        if source.subagent || scope.excluded {ignored=true;current=nil}
        if source.root {identifiedRoot=true;sessionID=usable((try? JSONDecoder().decode(SessionIdentity.self,from:line))?.payload.id);if fullFileStart,!sawTurn,previous==nil {fresh=true}}
    }
    private mutating func resetSegment(_ start:Double?){
        segmentStart=start;terminal=nil;tools.removeAll();toolCalls.removeAll()
        approvals.removeAll();blocking=false;invalidSegment=false;usageWhileBlocked=false;awaitingToolSnapshot=false
    }
    private mutating func touch(_ stamp:Double,_ phase:TokenTaskPhase?=nil) {
        let last=max(current?.lastAt ?? stamp,stamp);current?.lastAt=last
        if let phase=phase,!broken {current?.phase=phase}
    }
    mutating func invalidate(at stamp:Double,ending:Bool)->TokenTaskReport? {
        previous=nil;fresh=false;broken=true;resetSegment(nil)
        guard current != nil else{return nil}
        current?.efficiency?.partial=true
        current?.partial=true;current?.timingKnown=false;current?.conversationTotal=nil;current?.phase = .unavailable;current?.estimate=nil;touch(stamp)
        if ending {let end=max(current!.start,stamp);current?.end=end;let ended=current;current=nil;turn=nil;model=nil;return ended}
        return current
    }
    private mutating func markBroken(_ stamp:Double){_=invalidate(at:stamp,ending:false)}
    private func usable(_ id:String?)->String? {
        guard let id=id,!id.isEmpty,id.utf8.count<=256 else{return nil}
        return id
    }
    private mutating func begin(_ id:String,stamp:Double,timingKnown:Bool=true)->[TokenTaskReport]{
        var results=[TokenTaskReport]()
        // Overlapping turns in the same file are ambiguous. Retain the known
        // old partial result but never attribute later usage to either blindly.
        let overlapping=current != nil
        if overlapping,let old=invalidate(at:stamp,ending:true){results.append(old)}
        let baselineKnown=previous != nil || (fresh && !sawTurn && identifiedRoot)
        if previous==nil && baselineKnown {previous = .zero}
        sawTurn=true;fresh=false;turn=id;model=nil;broken=overlapping;resetSegment(nil)
        current=TokenTaskReport(key:UUID(),start:stamp,lastAt:stamp,end:nil,knownTotal:nil,partial:!baselineKnown || overlapping,
                                phase:overlapping ? .unavailable:.calculating,estimate:nil,sessionID:sessionID,turnID:id,conversationTotal:nil,timingKnown:timingKnown && !overlapping)
        detailTools.removeAll();seenDetailTools.removeAll()
        if detailEnabled { current?.efficiency=TokenEfficiencyObservation(partial:!baselineKnown || overlapping || !timingKnown) }
        results.append(current!)
        return results
    }
    private mutating func pause(_ stamp:Double){touch(stamp,.paused)}
    private mutating func completeTool(_ id:String?,stamp:Double) {
        guard let id=id,tools.remove(id) != nil else{invalidSegment=true;pause(stamp);return}
        if tools.isEmpty && usageWhileBlocked && !blocking {
            resetSegment(stamp);touch(stamp,.generating)
        } else {pause(stamp)}
    }
    mutating func ingest(_ data:Data,since:Double,now:Double,time:(String)->Double)->[TokenTaskReport] {
        detailEvent=nil
        if ignored{return []}
        if data.count>Self.readLimit {
            // Bounded read lost a potentially significant event. Do not invent
            // a turn or carry a stale timer across the unknown record.
            return invalidate(at:now,ending:false).map{[$0]} ?? []
        }
        guard let row=TokenUsageRow.decode(data) else{
            // A malformed structural record can hide a tool/wait boundary.
            // Preserve known partial totals but never bridge it for tok/s.
            if current != nil {markBroken(now);return [current!]}
            previous=nil;fresh=false;pendingTurn=nil;pendingModel=nil
            return []
        }
        let p=row.payload
        if row.type=="session_meta" {
            inspectOrigin(data,fullFileStart:previous==nil && !sawTurn);return []
        }
        let stamp=time(row.timestamp ?? "")
        guard stamp.isFinite,stamp>0,stamp<=now+5 else {
            if current != nil {markBroken(now);return [current!]}
            return []
        }
        let id=usable(p.turn_id)
        if !scope.accepts(p.turn_id,p.root_turn_id,type:row.type,kind:p.type) {
            // These snapshots may be child activity. Explicitly exclude the
            // event; if it interrupts the current root scope, fail closed.
            if scope.excluded || pendingTurn != nil {pendingTurn=nil;pendingModel=nil;previous=nil;fresh=false}
            if current != nil {markBroken(stamp);return [current!]}
            return []
        }
        // Old metadata can establish a prior cumulative baseline, but prior
        // turns before opt-in/observer start are never reconstructed.
        if stamp<since {
            if current != nil {markBroken(now);return [current!]}
            if row.type=="event_msg",p.type=="task_started" {
                sawTurn=true;fresh=false;pendingModel=nil
                pendingTurn=(identifiedRoot || p.root_turn_id==id) ? id:nil
            }
            if row.type=="turn_context",let id=id, pendingTurn==id {pendingModel=usable(p.model)}
            if row.type=="event_msg",p.type=="task_complete" || p.type=="turn_aborted" {
                pendingTurn=nil;pendingModel=nil
            }
            if row.type=="event_msg",p.type=="token_count",let counts=p.info?.total_token_usage?.counts {previous=counts;fresh=false}
            return []
        }
        // Only lifecycle/usage/response structure matters. Never time generic
        // text records or use file modification time as a generation timestamp.
        guard row.type=="event_msg" || row.type=="turn_context" || row.type=="response_item" else{return []}
        if let previousStamp=lastStamp,stamp<previousStamp {
            if current != nil {markBroken(now);return [current!]}
            previous=nil;return []
        }
        lastStamp=stamp
        if current==nil,let candidate=pendingTurn {
            if row.type=="turn_context",id==candidate {pendingModel=usable(p.model)}
            if row.type=="event_msg",p.type=="task_started" || p.type=="task_complete" || p.type=="turn_aborted" {
                pendingTurn=nil;pendingModel=nil
            } else if row.type=="event_msg",p.type=="token_count",let counts=p.info?.total_token_usage?.counts,
                      id==nil || id==candidate,let resumedModel=pendingModel {
                pendingTurn=nil;pendingModel=nil;previous=nil;fresh=false
                _=begin(candidate,stamp:stamp,timingKnown:false)
                model=resumedModel;previous=counts;resetSegment(stamp)
                current?.conversationTotal=sessionID != nil ? counts.total:nil
                return current.map{[$0]} ?? []
            }
        }
        if row.type=="event_msg",p.type=="task_started",let id=id {
            guard identifiedRoot || p.root_turn_id==id else{return []}
            return begin(id,stamp:stamp)
        }
        if row.type=="event_msg",p.type=="token_count" {
            guard let info=p.info,let raw=info.total_token_usage else{return []} // quota-only update
            guard let counts=raw.counts else {
                if current != nil {markBroken(stamp);return [current!]}
                previous=nil;return []
            }
            let baseline=previous;previous=counts
            if current==nil {fresh=false;return []}
            guard id==nil || id==turn else{markBroken(stamp);return [current!]}
            touch(stamp)
            guard !broken else{return [current!]}
            current?.conversationTotal=sessionID != nil ? counts.total:nil
            guard let old=baseline else {
                current?.partial=true;current?.phase = .calculating
                resetSegment(stamp);return [current!]
            }
            guard let delta=counts.delta(from:old) else{markBroken(stamp);return [current!]}
            if delta.total==0 {
                // A repeated quota snapshot with stale or missing usage is not a zero observation.
                if current?.knownTotal==nil,info.last_token_usage?.counts?.total==0 {
                    current?.knownTotal=0
                    recordDetail(stamp,counts:counts,delta:.zero)
                }
                return [current!]
            }
            // Even if timing is unavailable, accept a consistent observed
            // cumulative difference for this root task only.
            if let last=info.last_token_usage {
                guard let value=last.counts,delta.agrees(with:value) else{markBroken(stamp);return [current!]}
            }
            guard model != nil else{markBroken(stamp);return [current!]}
            let subtotal=(current?.knownTotal ?? 0).addingReportingOverflow(delta.total)
            guard !subtotal.overflow else{markBroken(stamp);return [current!]}
            current?.knownTotal=subtotal.partialValue
            recordDetail(stamp,counts:counts,delta:delta)
            // Newer Codex builds may report usage before the corresponding
            // assistant item. With a verified continuous, non-waiting model
            // segment, the usage-event boundary is a conservative estimate
            // (includes model/request overhead). Never bridge a tool or approval.
            let snapshotBoundary = tools.isEmpty && toolCalls.isEmpty && !awaitingToolSnapshot && current?.phase == .generating ? stamp:nil
            if !invalidSegment,!blocking,toolCalls.count<=1,info.last_token_usage?.counts != nil,
               let start=segmentStart,let end=terminal ?? snapshotBoundary,end<=stamp {
                let estimate=TokenRateEstimate(output:delta.output,start:start,end:end,observed:stamp)
                if estimate.valid {current?.estimate=estimate}
                else {current?.estimate=nil}
            } else {current?.estimate=nil}
            if delta.output>0 {
                let sample=current?.estimate
                current?.generation.record(sample)
            }
            if !tools.isEmpty || blocking {
                usageWhileBlocked=true;segmentStart=nil;terminal=nil;pause(stamp)
            } else {
                resetSegment(stamp);touch(stamp,.generating)
            }
            return [current!]
        }
        guard current != nil,let turn=turn,id==nil || id==turn else{return []}
        if row.type=="turn_context" {
            guard id==turn,let next=usable(p.model) else{markBroken(stamp);return [current!]}
            if let old=model,old != next {markBroken(stamp);return [current!]}
            if model==nil {model=next;resetSegment(stamp);touch(stamp,.generating)}
            return [current!]
        }
        if row.type=="event_msg" {
            if p.type=="task_complete" || p.type=="turn_aborted" {
                guard id==turn else{return []}
                if p.type=="turn_aborted" || invalidSegment {current?.generation.incomplete=true}
                if !detailTools.isEmpty || p.type=="turn_aborted" {current?.efficiency?.partial=true}
                current?.estimate=nil
                touch(stamp);current?.end=stamp;current?.phase = .finished
                let ended=current!;current=nil;self.turn=nil;model=nil;resetSegment(nil);return [ended]
            }
            if let type=p.type,Self.approval.contains(type) {
                let key=usable(p.call_id) ?? "unknown"
                if approvals.count<64 {approvals.insert(key)}
                blocking=true;invalidSegment=true;pause(stamp);return [current!]
            }
            if p.type=="approval_response" || p.type=="request_resolved" {
                if let call=usable(p.call_id){approvals.remove(call)}
                else if approvals.count==1 {approvals.removeAll()}
                blocking = !approvals.isEmpty;invalidSegment=true
                if usageWhileBlocked && tools.isEmpty && !blocking {resetSegment(stamp);touch(stamp,.generating)}
                else {pause(stamp)}
                return [current!]
            }
            if let kind=p.type,(kind.hasSuffix("_begin")||kind.hasSuffix("_end")) &&
                (kind.contains("tool")||kind.contains("exec")||kind.contains("patch")||kind.contains("search")) {
                // Native begin/end messages can duplicate response-item tool
                // boundaries. Without a matched known tool ID do not assume a rate.
                if let call=usable(p.call_id),toolCalls.contains(call) {return []}
                invalidSegment=true;awaitingToolSnapshot=true;pause(stamp);return [current!]
            }
            return []
        }
        guard row.type=="response_item",let kind=p.type else{return []}
        if Self.toolKinds.contains(kind) {
            let call=usable(p.call_id)
            if let call=call,toolCalls.contains(call) {return []}
            if terminal==nil || toolCalls.isEmpty {terminal=stamp}
            if detailEnabled {
                if let call {
                    if !seenDetailTools.contains(call) {
                        if seenDetailTools.count<256 {
                            seenDetailTools.insert(call);detailTools[call]=stamp;current?.efficiency?.toolCount += 1
                        } else {current?.efficiency?.partial=true}
                    }
                } else {current?.efficiency?.partial=true}
            }
            if let call=call,toolCalls.count<64 {toolCalls.insert(call);tools.insert(call)}
            else {invalidSegment=true;awaitingToolSnapshot=true}
            if toolCalls.count>1 {invalidSegment=true}
            if let name=p.name,["request_user_input_async","request_user_input","request_permissions"].contains(name) {
                if approvals.count<64 {approvals.insert(call ?? "unknown")}
                blocking=true;invalidSegment=true
            }
            pause(stamp);return [current!]
        }
        if Self.toolOutputs.contains(kind) {
            if detailEnabled {
                if let call=usable(p.call_id),let start=detailTools.removeValue(forKey:call),stamp>=start {
                    current?.efficiency?.toolIntervals.append(TokenTimeSpan(start:start,end:stamp))
                } else {current?.efficiency?.partial=true}
            }
            completeTool(usable(p.call_id),stamp:stamp);return [current!]
        }
        if kind=="message",p.role=="assistant" {
            if tools.isEmpty && !blocking && !awaitingToolSnapshot {terminal=stamp}
            else {invalidSegment=true}
            touch(stamp);return [current!]
        }
        if kind=="message",p.role=="user" {
            // No message body or marker is decoded. An unlabelled user reply
            // during an active turn invalidates the speed boundary.
            current?.estimate=nil
            if blocking {if approvals.count==1 {approvals.removeAll()};blocking = !approvals.isEmpty;invalidSegment=true;if usageWhileBlocked && tools.isEmpty && !blocking {resetSegment(stamp);touch(stamp,.generating)}}
            else {invalidSegment=true}
            touch(stamp);return [current!]
        }
        return []
    }
}

struct TokenBatchDetail {
    let name:String
    let total:Int64?
    let partial:Bool
    let phase:TokenTaskPhase
    let rate:TokenRateEstimate?
    var conversationTotal:Int64?=nil
    var duration:Double?=nil
    var conversationPartial=false
    var averageLabel:String?=nil
    func text(_ selected:Set<TaskMetric>)->String {
        var fields=[name]
        if selected.contains(.speed){fields.append(averageLabel ?? rate.map{"≈\(Int($0.value.rounded())) tok/s"} ?? "— tok/s")}
        if selected.contains(.turnTotal){fields.append("本次 "+(total.map{(partial ? "≥":"")+TokenBatchSnapshot.number($0)} ?? "—"))}
        if selected.contains(.conversationTotal){fields.append("对话累计 "+(conversationTotal.map{(conversationPartial ? "≥":"")+TokenBatchSnapshot.number($0)} ?? "—"))}
        if selected.contains(.duration){fields.append("运行 "+TokenBatchSnapshot.timeText(duration))}
        return fields.joined(separator:" · ")
    }
    var text:String {
        let tokens=total.map{(partial ? "≥":"")+TokenBatchSnapshot.number($0)+" tok"} ?? "-- tok"
        let estimate=averageLabel ?? rate.map{"约 "+String(Int($0.value.rounded()))+" tok/s（最近阶段）"} ?? "— tok/s"
        let state=phase == .paused ? "暂停" : phase == .finished ? "已结束" : phase == .unavailable ? "无法确认":"执行中"
        let conversation=conversationTotal.map{(conversationPartial ? "≥":"")+TokenBatchSnapshot.number($0)+" tok"} ?? "未知"
        return "\(name) · 本次 \(tokens) · 对话累计 \(conversation) · 运行 \(TokenBatchSnapshot.timeText(duration)) · \(state) · \(estimate)"
    }
}
struct TokenBatchSnapshot {
    let knownTotal:Int64?
    let partial:Bool
    let aggregateRate:Double?
    let ratePartial:Bool
    let phaseLabel:String
    let details:[TokenBatchDetail]
    var conversationTotal:Int64?=nil
    var conversationPartial:Bool=true
    var elapsed:Double?=nil
    static let empty=Self(knownTotal:nil,partial:true,aggregateRate:nil,ratePartial:true,phaseLabel:"计算中",details:[])
    static func number(_ value:Int64)->String {
        let exact=value.formatted(.number.locale(Locale(identifier:"en_US")))
        guard let approximate=approximate(value) else{return exact}
        return exact+"（约"+approximate+"）"
    }
    private static func approximate(_ value:Int64)->String? {
        guard value>=10_000 else{return nil}
        // Move to the next unit as soon as rounding at one decimal would
        // produce ten 千万 or a thousand 万.
        let unit:Int64=value>=99_500_000 ? 100_000_000:value>=9_999_500 ? 10_000_000:10_000
        let suffix=unit==100_000_000 ? "亿":unit==10_000_000 ? "千万":"万"
        let step=unit/10
        let n=value/step+(value%step>=step/2 ? 1:0)
        return String(n/10)+(n%10==0 ? "":"."+String(n%10))+suffix
    }
    static func short(_ value:Int64)->String {
        approximate(value) ?? String(value)
    }
    static func timeText(_ duration:Double?)->String {
        guard let duration,duration.isFinite,duration>=0,duration<1e12 else{return "—"}
        let seconds=Int(duration)
        return seconds<60 ? "\(seconds)秒":"\(seconds/60)分"+(seconds%60==0 ? "":"\(seconds%60)秒")
    }
    private var speedExplanation:String {
        phaseLabel=="已完成" ? "有效阶段输出（含推理）÷各任务有效生成秒数之和，含请求开销，排除工具和等待。均* 表示部分平均：只有有效生成区间计入平均速度。" : "速度为最近生成阶段估算。"
    }
    func cardMetric(_ metric:TaskMetric,short:Bool=false)->String {
        if metric == .speed,phaseLabel=="已完成",let aggregateRate {
            return GenerationTotals.label(aggregateRate,partial:ratePartial,card:true)
        }
        return metricText(metric,short:short)
    }
    func metricText(_ metric:TaskMetric,short:Bool=false)->String {
        switch metric {
        case .speed:
            if phaseLabel=="已完成",let aggregateRate {return GenerationTotals.label(aggregateRate,partial:ratePartial,short:short)}
            return aggregateRate.map{"≈"+String(Int($0.rounded()))+(short ? " /s":" tok/s")} ?? (short ? "— /s":"— tok/s")
        case .turnTotal:return (short ? "本 ":"本次 ")+(knownTotal.map{(partial ? "≥":"")+Self.short($0)} ?? "—")
        case .conversationTotal:return (short ? "话 ":"累计 ")+(conversationTotal.map{(conversationPartial ? "≥":"")+Self.short($0)} ?? "—")
        case .duration:
            if short,let elapsed,elapsed.isFinite,elapsed>=0,elapsed<1e12 {
                return "时 "+(elapsed<60 ? "\(Int(elapsed))s":"\(Int(elapsed)/60)m")
            }
            return (short ? "时 ":"运行 ")+Self.timeText(elapsed)
        }
    }
    func explanation(_ selected:Set<TaskMetric>)->String {
        let fields=TaskMetric.allCases.filter{selected.contains($0)}.map{metricText($0)}
        return fields.joined(separator:"；")+"。缓存和推理不重复计；非套餐扣减。— 表示未知，≥ 表示部分已知。"+(selected.contains(.speed) ? speedExplanation:"")+"运行时间为批次起止跨度，包含工具和等待。累计按不同会话取最近权威快照，不累加同会话多轮。"+(details.isEmpty ? "":"\n"+details.prefix(8).map{$0.text(selected)}.joined(separator:"\n"))
    }
    var compact:String {
        let total=knownTotal.map{(partial ? "≥":"")+Self.short($0)} ?? "--"
        let rate=phaseLabel=="已完成" ? metricText(.speed):aggregateRate.map{"≈"+String(Int($0.rounded()))+" tok/s"} ?? (phaseLabel=="计算中" ? "— tok/s":phaseLabel)
        return total+"·"+rate
    }
    var explanation:String {
        let amount=knownTotal.map{(partial ? "已知至少 ":"本批 ")+Self.number($0)+" tokens"} ?? "本批 Token 消耗未知"
        let speed=phaseLabel=="已完成" ? metricText(.speed)+"（"+speedExplanation+"）":aggregateRate.map{(ratePartial ? "部分任务重叠阶段估算 ":"最近重叠阶段估算 ")+String(format:"%.1f",$0)+" tok/s（输出含推理）"} ?? "生成速度："+phaseLabel
        return amount+"；"+speed+"。缓存输入、推理输出不重复加；非套餐扣减。估算含请求开销，不是纯模型解码速度。"+(details.isEmpty ? "":"\n"+details.prefix(8).map(\.text).joined(separator:"\n")+(details.count>8 ? "\n右键任务统计查看全部":""))
    }
}
struct TokenBatchBook {
    private var reports=[UUID:TokenTaskReport]()
    private var lostCoverage=false
    mutating func clear(){reports.removeAll();lostCoverage=false}
    mutating func noteGap(){lostCoverage=true}
    mutating func accept(_ update:TokenTaskReport) {
        var report=update
        var prior=reports[report.key]
        if prior==nil,let session=report.sessionID,let turn=report.turnID {
            prior=reports.values.first{$0.sessionID==session && $0.turnID==turn}
        }
        if let old=prior {
            guard old.lastAt<=report.lastAt,old.end==nil || report.end != nil else{return}
            // A partial mirror can supply a later lifecycle event without the
            // original counters. Keep only proven lower bounds, never add two
            // views of one turn or transfer a rate across a boundary.
            if report.partial || report.knownTotal==nil {
                if let known=old.knownTotal,known>(report.knownTotal ?? -1) {
                    report.knownTotal=known;report.partial=true
                }
                if report.conversationTotal==nil,report.phase != .unavailable,old.conversationTotal != nil {
                    report.conversationTotal=old.conversationTotal
                    report.conversationPartial=true
                }
            }
            // A lifecycle-only mirror may replace the report. Select one
            // cumulative observation, never sum two views of the same turn.
            if old.generation.output>report.generation.output {
                report.generation=old.generation
                report.generation.incomplete=true
            }
            if old.key != report.key {reports[old.key]=nil}
        }
        reports[report.key]=report
        if reports.count>128 {
            let ordered=reports.values.sorted{($0.end ?? .infinity)<($1.end ?? .infinity)}
            if let first=ordered.first {
                lostCoverage=true
                reports[first.key]=nil
            }
        }
    }
    func snapshot(at now:Double)->TokenBatchSnapshot{
        let ordered=reports.values.sorted{($0.start,$0.key.uuidString)<($1.start,$1.key.uuidString)}
        var batch=[TokenTaskReport](),end:Double = -.infinity
        for report in ordered where report.start<=now+5 {
            if !batch.isEmpty,report.start>=end {batch.removeAll();end = -.infinity}
            batch.append(report);end=max(end,report.end ?? .infinity)
        }
        guard !batch.isEmpty,end.isInfinite || now-end<=600 else{return .empty}
        let active=batch.filter{$0.end==nil}
        let known=batch.compactMap(\.knownTotal)
        func sum(_ values:[Int64])->Int64? {
            guard !values.isEmpty else{return nil}
            var total:Int64=0
            for n in values {
                let next=total.addingReportingOverflow(n)
                guard !next.overflow else{return nil}
                total=next.partialValue
            }
            return total
        }
        let total=sum(known)
        let partial=lostCoverage || total==nil || batch.contains{$0.partial || $0.knownTotal==nil}
        let generating=active.filter{$0.phase == .generating}
        func liveRate(_ report:TokenTaskReport)->TokenRateEstimate? {
            guard report.end==nil,report.phase == .generating,
                  let rate=report.estimate,rate.valid,now>=rate.end,now-rate.end<=20 else{return nil}
            return rate
        }
        let estimates=generating.compactMap(liveRate)
        var rate:Double?
        if let first=estimates.first {
            let lower=estimates.map(\.start).max() ?? first.start
            let upper=estimates.map(\.end).min() ?? first.end
            if lower<upper {rate=estimates.reduce(0){$0+$1.value}}
        }
        var ratePartial=lostCoverage || estimates.count != generating.count || active.contains{$0.phase == .calculating || $0.phase == .unavailable}
        if active.isEmpty {
            var totals=GenerationTotals()
            for report in batch {
                totals.output+=report.generation.output
                totals.seconds+=report.generation.seconds
            }
            rate=totals.average
            ratePartial=partial || batch.contains{$0.generation.incomplete || !$0.timingKnown}
        }
        let phase=active.isEmpty ? "已完成":active.allSatisfy{$0.phase == .paused} ? "暂停":
            (active.allSatisfy{$0.phase == .unavailable} ? "不可用":"计算中")
        var sessions=[String:TokenTaskReport]()
        for item in batch {
            guard let session=item.sessionID else{continue}
            if sessions[session].map({$0.lastAt<=item.lastAt}) ?? true {sessions[session]=item}
        }
        let cumulative=sessions.values.compactMap(\.conversationTotal)
        let conversation:Int64?=sum(cumulative)
        let conversationPartial=lostCoverage || conversation==nil || batch.contains{$0.sessionID==nil} || cumulative.count != sessions.count || sessions.values.contains{$0.conversationPartial}
        let elapsed:Double? = !lostCoverage && batch.allSatisfy({$0.duration(at:now) != nil}) ? max(0,(active.isEmpty ? end:now)-batch.map(\.start).min()!):nil
        let details=batch.enumerated().map{index,report in
            let average=active.isEmpty ? report.generation.average.map {
                GenerationTotals.label($0,partial:lostCoverage || report.partial || !report.timingKnown || report.generation.incomplete)
            }:nil
            return TokenBatchDetail(name:"任务\(index+1)",total:report.knownTotal,partial:report.partial,phase:report.phase,rate:liveRate(report),conversationTotal:report.conversationTotal,duration:report.duration(at:now),conversationPartial:report.conversationPartial,averageLabel:average)
        }
        return TokenBatchSnapshot(knownTotal:total,partial:partial,aggregateRate:rate,ratePartial:ratePartial,
                                  phaseLabel:phase,details:details,conversationTotal:conversation,conversationPartial:conversationPartial,elapsed:elapsed)
    }
}
