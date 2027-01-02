import Foundation
@main struct StatusIconTests {
    static func main() {
        let name="local.remimate.statusicon.fixture."+UUID().uuidString
        let prefs=UserDefaults(suiteName:name)!;defer{prefs.removePersistentDomain(forName:name)}
        precondition(!StatusIconPreference.hidden(prefs),"default remains visible")
        precondition(RunMode.independent.needsStatusFallback(host:.absent,hidden:StatusIconPreference.hidden(prefs),recoveryAvailable:true))
        StatusIconPreference.toggle(prefs)
        precondition(StatusIconPreference.hidden(prefs))
        precondition(!RunMode.independent.needsStatusFallback(host:.absent,hidden:true,recoveryAvailable:true),"independent sprite can restore")
        precondition(!RunMode.independent.needsStatusFallback(host:.verified,hidden:true,recoveryAvailable:true),"native direct click can restore")
        precondition(RunMode.independent.needsStatusFallback(host:.absent,hidden:true,recoveryAvailable:false),"missing sprite forces fallback")
        precondition(RunMode.independent.needsStatusFallback(host:.verified,hidden:true,recoveryAvailable:false),"no click access forces fallback")
        precondition(RunMode.independent.needsStatusFallback(host:.unknown,hidden:true,recoveryAvailable:true),"unverified host must have recovery route")
        precondition(!RunMode.followCodex.needsStatusFallback(host:.verified,hidden:false,recoveryAvailable:true))
        precondition(RunMode.followCodex.needsStatusFallback(host:.unknown,hidden:true,recoveryAvailable:false))
        let reopened=UserDefaults(suiteName:name)!;precondition(StatusIconPreference.hidden(reopened),"setting persists")
        StatusIconPreference.toggle(reopened);precondition(!StatusIconPreference.hidden(reopened))
        precondition(RunMode.independent.needsStatusFallback(host:.absent,hidden:StatusIconPreference.hidden(reopened),recoveryAvailable:true))
        print("PASS status icon visible default, persistent hide/reveal, native and standalone restore, forced fallback for unknown/missing pet")
    }
}
