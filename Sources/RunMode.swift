import Foundation

enum RunMode:String,CaseIterable {
    case followCodex, independent
    static let key="runMode.v1"
    static func read(_ preferences:UserDefaults)->Self {
        preferences.string(forKey:key).flatMap(Self.init(rawValue:)) ?? .followCodex
    }
    func permitsLaunch(host:DesktopHostObservation)->Bool {self == .independent || host != .absent}
    func needsStatusFallback(host:DesktopHostObservation)->Bool {self == .independent || host == .unknown}
    var label:String {self == .followCodex ? "随 Codex 运行":"独立运行"}
}
enum DesktopHostObservation {case verified,absent,unknown}
struct HostLifecycle {
    private(set) var seen=false
    private var absentSince:TimeInterval?
    mutating func reset(){seen=false;absentSince=nil}
    // Only a verified previously running desktop host may trigger a graceful
    // follow-mode exit; lack of an accessible/verifiable process is not proof.
    mutating func shouldExit(mode:RunMode,host:DesktopHostObservation,now:TimeInterval)->Bool {
        guard mode == .followCodex else{reset();return false}
        switch host {
        case .verified:seen=true;absentSince=nil
        case .unknown:absentSince=nil
        case .absent:
            guard seen else{return false}
            if let since=absentSince,now>=since,now-since>=2{return true}
            if absentSince==nil || now<absentSince! {absentSince=now}
        }
        return false
    }
}
