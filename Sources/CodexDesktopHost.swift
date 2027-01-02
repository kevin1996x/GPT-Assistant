import AppKit
import Security

/// Verifies the live desktop application's signature (not a process name,
/// CLI, window state or untrusted Info.plist). Cache only PID + launch date.
final class CodexDesktopHost {
    private struct Identity:Hashable {let pid:pid_t;let launched:Date}
    private var cache=[Identity:Bool]()
    private(set) var verifiedPIDs=Set<pid_t>()
    func observe()->DesktopHostObservation {
        let candidates=NSRunningApplication.runningApplications(withBundleIdentifier:"com.openai.codex").filter{!$0.isTerminated}
        verifiedPIDs.removeAll()
        if candidates.isEmpty {cache.removeAll();return .absent}
        var running=false,unknown=false,live=Set<Identity>()
        for application in candidates {
            guard let start=application.launchDate else{unknown=true;continue}
            let identity=Identity(pid:application.processIdentifier,launched:start)
            live.insert(identity)
            let valid=cache[identity] ?? Self.verify(identity.pid)
            // Do not permanently cache a transient trust failure.
            if valid {cache[identity]=true;running=true;verifiedPIDs.insert(identity.pid)} else{unknown=true}
        }
        cache=cache.filter{live.contains($0.key)}
        return running ? .verified:(unknown ? .unknown:.absent)
    }
    private static func verify(_ pid:pid_t)->Bool {
        var code:SecCode?,requirement:SecRequirement?
        let rule="anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\" and identifier \"com.openai.codex\""
        let attributes=[kSecGuestAttributePid as String:NSNumber(value:pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil,attributes,SecCSFlags(),&code)==errSecSuccess,
              SecRequirementCreateWithString(rule as CFString,SecCSFlags(),&requirement)==errSecSuccess,
              let code=code,let requirement=requirement else{return false}
        return SecCodeCheckValidity(code,SecCSFlags(),requirement)==errSecSuccess
    }
}
