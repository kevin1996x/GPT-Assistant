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
    func needsSafeSide(enabled:Bool,permitted:Bool,target current:NativeHeadTarget?,now:TimeInterval)->Bool {
        guard enabled,let current else{return false}
        guard permitted,occupied==false,continuous(current,at:now),
              let clearSince,now>=clearSince,now-clearSince>=Self.clearSettle else{return true}
        return false
    }
}

/// An auxiliary panel is not native Codex message evidence. Only its actual
/// positive-area screen overlap can rule out that particular card placement.
enum AuxiliaryCardClearance {
    static func allows(_ frame:CGRect,frames:[CGRect])->Bool {
        !frames.contains { other in
            let overlap=frame.intersection(other)
            return !overlap.isNull && overlap.width>0 && overlap.height>0
        }
    }
}
