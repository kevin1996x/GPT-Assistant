import Foundation

@main struct RunModeTests {
    static func main() {
        let name="local.remielle.runmode.fixture."+UUID().uuidString
        let prefs=UserDefaults(suiteName:name)!;defer{prefs.removePersistentDomain(forName:name)}
        precondition(RunMode.read(prefs) == .followCodex)
        prefs.set("invalid",forKey:RunMode.key);precondition(RunMode.read(prefs) == .followCodex)
        prefs.set(RunMode.independent.rawValue,forKey:RunMode.key);precondition(RunMode.read(prefs) == .independent)
        precondition(!RunMode.followCodex.permitsLaunch(host:.absent))
        precondition(RunMode.independent.permitsLaunch(host:.absent))
        precondition(RunMode.followCodex.permitsLaunch(host:.unknown))
        precondition(RunMode.independent.needsStatusFallback(host:.absent))
        precondition(RunMode.followCodex.needsStatusFallback(host:.unknown))
        precondition(!RunMode.followCodex.needsStatusFallback(host:.verified))
        var life=HostLifecycle()
        precondition(!life.shouldExit(mode:.followCodex,host:.absent,now:0))
        precondition(!life.shouldExit(mode:.followCodex,host:.verified,now:1))
        precondition(!life.shouldExit(mode:.followCodex,host:.verified,now:5)) // minimized/hidden still running
        precondition(!life.shouldExit(mode:.followCodex,host:.absent,now:6))
        precondition(!life.shouldExit(mode:.followCodex,host:.verified,now:7)) // reopen during grace
        precondition(!life.shouldExit(mode:.followCodex,host:.absent,now:8))
        precondition(!life.shouldExit(mode:.followCodex,host:.unknown,now:12))
        precondition(!life.shouldExit(mode:.followCodex,host:.absent,now:13))
        precondition(life.shouldExit(mode:.followCodex,host:.absent,now:15))
        precondition(!life.shouldExit(mode:.independent,host:.absent,now:20))
        precondition(!life.shouldExit(mode:.followCodex,host:.absent,now:25)) // reset after mode switch
        print("PASS Mac run mode legacy defaults, verified host exit, reopen, uncertainty and independent operation")
    }
}
