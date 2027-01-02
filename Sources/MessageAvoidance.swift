import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A negative answer is usable only for the exact current native pet window,
/// with permission still present and a recent verified alpha sample or a
/// continuously live, unchanged stream.
struct NativeHeadTarget:Equatable {let window:UInt32;let owner:Int32}
enum NativeHeadFrame {case sample(Bool?),idle}
enum FirstCardReveal:Equatable {
    case wait,head,safeSide
    func present(apply:()->Bool,reveal:()->Void) {
        guard self != .wait,apply() else{return}
        reveal()
    }
}

enum HeadEvidence:Equatable {case clear,occupied,unknown}
enum HeadPlacementReason:String {
    case disabled,noTarget,permissionMissing,clear,occupied,awaitingEvidence,holdingHead,holdingSide
}
struct HeadPlacementDecision:Equatable {
    let safeSide:Bool
    let reason:HeadPlacementReason
}
/// Layout and capture validity are separate. Unknown is not a new message.
/// A visible card holds its last verified same-target layout while sampling
/// recovers. Only real occupancy, an identity/permission change, or actual
/// auxiliary-window intersection can change that layout.
struct VisibleHeadPlacement {
    private var target:NativeHeadTarget?
    private var confirmed:Bool?
    mutating func reset(){target=nil;confirmed=nil}
    mutating func resolve(enabled:Bool,permitted:Bool,target current:NativeHeadTarget?,
                          evidence:HeadEvidence,alreadyVisible:Bool)->HeadPlacementDecision {
        guard enabled else{reset();return HeadPlacementDecision(safeSide:false,reason:.disabled)}
        guard let current else{reset();return HeadPlacementDecision(safeSide:false,reason:.noTarget)}
        if target != current {reset();target=current}
        guard permitted else{confirmed=nil;return HeadPlacementDecision(safeSide:true,reason:.permissionMissing)}
        switch evidence {
        case .clear:
            confirmed=false;return HeadPlacementDecision(safeSide:false,reason:.clear)
        case .occupied:
            confirmed=true;return HeadPlacementDecision(safeSide:true,reason:.occupied)
        case .unknown:
            if alreadyVisible,let confirmed {
                return HeadPlacementDecision(safeSide:confirmed,reason:confirmed ? .holdingSide:.holdingHead)
            }
            // A not-yet-shown card cannot borrow a previous observation.
            if !alreadyVisible {confirmed=nil}
            return HeadPlacementDecision(safeSide:true,reason:.awaitingEvidence)
        }
    }
}

struct HeadMessageObservation {
    static let freshness:TimeInterval=0.75
    static let clearSettle:TimeInterval=0.18
    private(set) var target:NativeHeadTarget?
    private(set) var occupied:Bool?
    private(set) var receivedAt:TimeInterval?
    private var clearSince:TimeInterval?
    mutating func reset(){target=nil;occupied=nil;receivedAt=nil;clearSince=nil}
    private func continuous(_ current:NativeHeadTarget,at now:TimeInterval)->Bool {
        guard current==target,let previous=receivedAt,previous.isFinite,now.isFinite,
              now>=previous,now-previous<=Self.freshness else{return false}
        return true
    }
    mutating func record(target:NativeHeadTarget,occupied:Bool?,at now:TimeInterval){
        let continuedClear=occupied==false && self.occupied==false && continuous(target,at:now)
        self.target=target;self.occupied=now.isFinite ? occupied:nil;receivedAt=now.isFinite ? now:nil
        if self.occupied==false {if !continuedClear {clearSince=now}}
        else{clearSince=nil}
    }
    mutating func recordIdle(target:NativeHeadTarget,at now:TimeInterval){
        // Idle is unchanged content on this active source, not new alpha.
        // It may extend a continuous known observation, never invent one.
        guard occupied != nil,continuous(target,at:now) else{
            record(target:target,occupied:nil,at:now);return
        }
        receivedAt=now
    }
    /// An unchanged target can still lose a stream (modal loops, static
    /// content, window activation). Reacquire only when evidence is nearing
    /// expiry or unknown, bounded by the caller's startup/retry deadline.
    /// Do not confuse this scheduling decision with valid negative evidence.
    func shouldRefreshCapture(target current:NativeHeadTarget,active:NativeHeadTarget?,at now:TimeInterval,retryNotBefore:TimeInterval)->Bool {
        guard now.isFinite,retryNotBefore.isFinite,now>=retryNotBefore else{return false}
        guard active==current,target==current,occupied != nil,let last=receivedAt,
              last.isFinite,now>=last else{return true}
        return now-last>=0.48
    }
    /// Before the first visible frame, keep the provisional safe-side layout
    /// hidden until it is definitely needed or stable clear is established.
    /// Timeout is bounded by the caller; it never declares unknown clear.
    func firstReveal(enabled:Bool,permitted:Bool,target current:NativeHeadTarget?,now:TimeInterval,timedOut:Bool)->FirstCardReveal {
        guard enabled,let current else{return .head}
        guard permitted else{return .safeSide}
        if occupied==true && continuous(current,at:now) {return .safeSide}
        if !needsSafeSide(enabled:true,permitted:true,target:current,now:now) {return .head}
        return timedOut ? .safeSide:.wait
    }
    func evidence(target current:NativeHeadTarget?,now:TimeInterval)->HeadEvidence {
        guard let current,continuous(current,at:now),let occupied else{return .unknown}
        if occupied {return .occupied}
        guard let clearSince,now>=clearSince,now-clearSince>=Self.clearSettle else{return .unknown}
        return .clear
    }
    func needsSafeSide(enabled:Bool,permitted:Bool,target current:NativeHeadTarget?,now:TimeInterval)->Bool {
        guard enabled,let current else{return false}
        return !permitted || evidence(target:current,now:now) != .clear
    }
}

/// An auxiliary panel is not native Codex message evidence. Only its actual
/// positive-area screen overlap can rule out that particular card placement.
struct AuxiliaryWindowGeometry {
    let frame:CGRect
    let visible,minimized,activeSpace,helperSurface:Bool
}
enum AuxiliaryCardClearance {
    static func visibleFrames(_ windows:[AuxiliaryWindowGeometry])->[CGRect] {
        windows.filter{$0.visible && !$0.minimized && $0.activeSpace && !$0.helperSurface}
            .map(\.frame)
    }
    static func allows(_ frame:CGRect,frames:[CGRect])->Bool {
        !frames.contains { other in
            let overlap=frame.intersection(other)
            return !overlap.isNull && overlap.width>0 && overlap.height>0
        }
    }
}
