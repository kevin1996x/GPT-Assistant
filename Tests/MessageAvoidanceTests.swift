import Foundation

@main struct MessageAvoidanceTests {
    static func main(){
        var state=HeadMessageObservation()
        let current=NativeHeadTarget(window:42,owner:100), next=NativeHeadTarget(window:43,owner:100), recycled=NativeHeadTarget(window:42,owner:101)
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:0))
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:0.45),"no initial frame by 0.45 seconds")
        precondition(state.needsSafeSide(enabled:true,permitted:false,target:current,now:1),"TCC denied")
        state.record(target:current,occupied:false,at:1)
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:1.1),"brief empty sample still settles")
        precondition(!state.needsSafeSide(enabled:true,permitted:true,target:current,now:1.25),"confirmed stable empty")
        precondition(state.needsSafeSide(enabled:true,permitted:false,target:current,now:1.1),"permission revoked after clear frame")
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:next,now:1.1),"proxy/window changed")
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:recycled,now:1.1),"same window number/new process")
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:1.8),"stale clear frame")
        state.record(target:current,occupied:true,at:2)
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:2.1),"confirmed message")
        state.record(target:current,occupied:nil,at:2.2)
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:2.2),"invalid or unavailable capture")
        precondition(!state.needsSafeSide(enabled:false,permitted:false,target:current,now:3),"explicitly disabled")
        precondition(!state.needsSafeSide(enabled:true,permitted:false,target:nil,now:3),"no native anchor")
        state.reset();precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:4),"new card does not reuse previous frame")
        // SCFrameStatus.idle means a live stream's content has not changed.
        // Only an uninterrupted chain from a verified alpha sample may extend it.
        state.recordIdle(target:current,at:10)
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:10.3),"idle alone cannot certify clear")
        state.record(target:current,occupied:false,at:11)
        for t in [11.25,11.5,11.75,12,12.25,12.5,12.75,13] {
            state.recordIdle(target:current,at:t)
            precondition(!state.needsSafeSide(enabled:true,permitted:true,target:current,now:t),"continuous idle keeps verified transparent head stable")
        }
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:13.8),"missing frames still expire")
        state.recordIdle(target:current,at:13.9)
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:14.2),"late idle cannot revive stale alpha")
        state.record(target:current,occupied:false,at:15)
        state.recordIdle(target:recycled,at:15.2)
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:recycled,now:15.5),"new owner idle cannot inherit old alpha")
        state.record(target:current,occupied:false,at:16)
        state.recordIdle(target:current,at:16.3)
        precondition(!state.needsSafeSide(enabled:true,permitted:true,target:current,now:16.3))
        state.record(target:current,occupied:true,at:16.4)
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:16.4),"real occupied sample immediately moves aside")
        state.recordIdle(target:current,at:16.7)
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:16.8),"unchanged occupied is not clear")
        state.record(target:current,occupied:false,at:17)
        precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:17.05),"clear after occupancy must settle")
        for t in [17.1,17.25,17.4] {
            state.record(target:current,occupied:nil,at:t)
            state.record(target:current,occupied:false,at:t+0.04)
            precondition(state.needsSafeSide(enabled:true,permitted:true,target:current,now:t+0.1),"alternating invalid/clear frames cannot bounce")
        }
        state.recordIdle(target:current,at:17.7)
        precondition(!state.needsSafeSide(enabled:true,permitted:true,target:current,now:17.7),"continuous valid empty recovers head")
        precondition(state.needsSafeSide(enabled:true,permitted:false,target:current,now:17.7),"permission revocation is immediate")
        // First visible frame follows the decision, not provisional layout.
        var initial=HeadMessageObservation()
        precondition(initial.firstReveal(enabled:true,permitted:true,target:current,now:1,timedOut:false) == .wait)
        initial.record(target:current,occupied:false,at:1.2)
        precondition(initial.firstReveal(enabled:true,permitted:true,target:current,now:1.25,timedOut:false) == .wait)
        precondition(initial.firstReveal(enabled:true,permitted:true,target:current,now:1.4,timedOut:false) == .head)
        precondition(initial.firstReveal(enabled:true,permitted:true,target:current,now:2,timedOut:true) == .safeSide)
        initial.record(target:current,occupied:true,at:3)
        precondition(initial.firstReveal(enabled:true,permitted:true,target:current,now:3,timedOut:false) == .safeSide)
        initial.record(target:current,occupied:nil,at:4)
        precondition(initial.firstReveal(enabled:true,permitted:true,target:current,now:4,timedOut:false) == .wait)
        precondition(initial.firstReveal(enabled:true,permitted:true,target:current,now:4.82,timedOut:true) == .safeSide)
        precondition(initial.firstReveal(enabled:true,permitted:false,target:current,now:4,timedOut:false) == .safeSide)
        precondition(initial.firstReveal(enabled:false,permitted:false,target:current,now:4,timedOut:false) == .head)
        initial.record(target:current,occupied:false,at:5)
        precondition(initial.firstReveal(enabled:true,permitted:true,target:next,now:5.3,timedOut:false) == .wait)
        precondition(initial.firstReveal(enabled:true,permitted:true,target:next,now:5.82,timedOut:true) == .safeSide)
        // Manual update results and settings consent use AppKit modal
        // tracking. A stationary target may stop sending useful frames.
        // Before expiry request a fresh real alpha; no stale or late idle
        // may move a card from side to head. The same policy is used for
        // menu/normal/statistics/host activation and recovery.
        var recovery=HeadMessageObservation()
        precondition(recovery.shouldRefreshCapture(target:current,active:nil,at:20,retryNotBefore:20))
        precondition(!recovery.shouldRefreshCapture(target:current,active:current,at:20.2,retryNotBefore:21),"startup gets bounded time")
        recovery.record(target:current,occupied:false,at:20.1)
        precondition(!recovery.shouldRefreshCapture(target:current,active:current,at:20.3,retryNotBefore:20.6))
        precondition(recovery.shouldRefreshCapture(target:current,active:current,at:20.62,retryNotBefore:20.6),"reacquire before 0.75 seconds")
        precondition(!recovery.needsSafeSide(enabled:true,permitted:true,target:current,now:20.62),"reacquiring doesn't erase still-valid same-window clear")
        recovery.record(target:current,occupied:false,at:20.76)
        precondition(!recovery.needsSafeSide(enabled:true,permitted:true,target:current,now:20.76),"fresh complete maintains clear without side transition")
        recovery.recordIdle(target:current,at:21.0)
        precondition(!recovery.shouldRefreshCapture(target:current,active:current,at:21.2,retryNotBefore:21.0),"continuous idle avoids unnecessary restart")
        precondition(recovery.needsSafeSide(enabled:true,permitted:true,target:current,now:21.8),"real silence still fails closed")
        precondition(recovery.shouldRefreshCapture(target:current,active:current,at:21.8,retryNotBefore:21.7),"same target recovers from actual silence")
        recovery.record(target:current,occupied:nil,at:21.81)
        precondition(recovery.needsSafeSide(enabled:true,permitted:true,target:current,now:21.81))
        precondition(!recovery.shouldRefreshCapture(target:current,active:current,at:21.82,retryNotBefore:22.5),"invalid output cannot spin restarts")
        precondition(recovery.shouldRefreshCapture(target:current,active:current,at:22.5,retryNotBefore:22.5))
        recovery.record(target:current,occupied:true,at:22.6)
        precondition(recovery.needsSafeSide(enabled:true,permitted:true,target:current,now:22.6),"occupied is immediate during modal")
        precondition(recovery.shouldRefreshCapture(target:next,active:current,at:23,retryNotBefore:23),"host window recreation changes target")
        precondition(recovery.needsSafeSide(enabled:true,permitted:false,target:current,now:22.6),"permission revoked during prompt")
        let proposed=CGRect(x:0,y:0,width:100,height:100)
        precondition(AuxiliaryCardClearance.allows(proposed,frames:[CGRect(x:110,y:0,width:100,height:100)]),"unrelated auxiliary window never affects placement")
        precondition(AuxiliaryCardClearance.allows(proposed,frames:[CGRect(x:100,y:0,width:100,height:100)]),"edge touch is not actual overlap")
        precondition(!AuxiliaryCardClearance.allows(proposed,frames:[CGRect(x:90,y:90,width:100,height:100)]),"actual overlap requires fallback")
        let visible=CGRect(x:120,y:120,width:50,height:50), overlap=CGRect(x:90,y:90,width:50,height:50)
        let geometry=[
            AuxiliaryWindowGeometry(frame:visible,visible:true,minimized:false,activeSpace:true,helperSurface:false),
            AuxiliaryWindowGeometry(frame:overlap,visible:true,minimized:true,activeSpace:true,helperSurface:false),
            AuxiliaryWindowGeometry(frame:overlap,visible:false,minimized:false,activeSpace:true,helperSurface:false),
            AuxiliaryWindowGeometry(frame:overlap,visible:true,minimized:false,activeSpace:false,helperSurface:false),
            AuxiliaryWindowGeometry(frame:proposed,visible:true,minimized:false,activeSpace:true,helperSurface:true)]
        precondition(AuxiliaryCardClearance.visibleFrames(geometry)==[visible],"non-overlapping ordinary/alert/statistics, hidden/minimized/other Space and our own card")
        precondition(AuxiliaryCardClearance.allows(proposed,frames:AuxiliaryCardClearance.visibleFrames(geometry)))
        let realAlert=AuxiliaryWindowGeometry(frame:overlap,visible:true,minimized:false,activeSpace:true,helperSurface:false)
        precondition(!AuxiliaryCardClearance.allows(proposed,frames:AuxiliaryCardClearance.visibleFrames(geometry+[realAlert])),"actual visible modal overlaps")
        // User reproduction: a non-overlapping update-result modal interrupts
        // sampling; the already visible card must not jump to the side.
        var modalObservation=HeadMessageObservation(),layout=VisibleHeadPlacement()
        func at(_ time:Double, _ target:NativeHeadTarget=current, visible:Bool=true,
                permitted:Bool=true,enabled:Bool=true)->HeadPlacementDecision {
            layout.resolve(enabled:enabled,permitted:permitted,target:target,
                           evidence:modalObservation.evidence(target:target,now:time),alreadyVisible:visible)
        }
        precondition(at(99,visible:false).reason == .awaitingEvidence)
        modalObservation.record(target:current,occupied:false,at:100)
        precondition(at(100.25,visible:false) == HeadPlacementDecision(safeSide:false,reason:.clear))
        modalObservation.record(target:current,occupied:nil,at:100.30)
        precondition(at(100.30) == HeadPlacementDecision(safeSide:false,reason:.holdingHead),
                     "visible head card must not side-jump when an unrelated modal interrupts alpha")
        // Modal may last much longer than the sampling freshness window.
        for t in [101.0,102.0,105.0,120.0] {
            precondition(at(t).reason == .holdingHead,"missing evidence is not an overlap")
        }
        modalObservation.record(target:current,occupied:false,at:121)
        precondition(at(121.05).reason == .holdingHead)
        precondition(at(121.25).reason == .clear)
        modalObservation.record(target:current,occupied:true,at:121.26)
        precondition(at(121.26) == HeadPlacementDecision(safeSide:true,reason:.occupied),"actual native message still avoids immediately")
        modalObservation.record(target:current,occupied:nil,at:121.30)
        precondition(at(121.30) == HeadPlacementDecision(safeSide:true,reason:.holdingSide))
        modalObservation.record(target:current,occupied:false,at:121.40)
        precondition(at(121.50).safeSide,"brief clear must not return to head while settling")
        precondition(!at(121.65).safeSide,"confirmed clear returns to head")
        precondition(at(121.70,permitted:false).reason == .permissionMissing,"permission revocation remains conservative")
        modalObservation.reset()
        precondition(at(121.8).reason == .awaitingEvidence,"reauthorization must not inherit evidence")
        modalObservation.record(target:current,occupied:false,at:122)
        precondition(!at(122.25).safeSide)
        precondition(at(122.3,recycled).reason == .awaitingEvidence,"new owner must not inherit previous layout")
        modalObservation.record(target:recycled,occupied:false,at:123)
        precondition(!at(123.25,recycled).safeSide)
        precondition(at(124,recycled,visible:false).reason == .awaitingEvidence,"unrevealed card cannot borrow stale evidence")
        precondition(!at(124,recycled,enabled:false).safeSide,"explicit disable returns normal")
        print("PASS visible head remains stable across non-overlapping update modal, menu, invalid/stale frames; confirmed obstruction, clear, permission and identity transitions")
        print("PASS stale same-target recovery, update/modal/settings/menu continuity, fresh alpha and actual window geometry")
        print("PASS continuous same-stream idle, no stale resurrection, owner change, true occupancy, clear hysteresis and independent auxiliary geometry")
        print("PASS conservative head avoidance: initial timeout, denied/revoked permission, stale/invalid frame, target change, occupied/empty and disabled")
    }
}
