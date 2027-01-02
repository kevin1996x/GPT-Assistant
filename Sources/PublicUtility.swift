import Foundation
import CoreFoundation

/// Public tools are independent of quota and local-account statistics.
enum PublicUtility:String,CaseIterable {
    case ip,reset,service
    var label:String {switch self {case .ip:return "检测出口 IP…";case .reset:return "查看特殊额度重置公告…";case .service:return "查看 OpenAI 服务状态…"}}
    var reminderLabel:String? {switch self {case .ip:return nil;case .reset:return "特殊额度重置公告提醒";case .service:return "OpenAI 服务状态提醒"}}
    var reminderKey:String? {switch self {case .ip:return nil;case .reset:return "public.reset.reminder.v1";case .service:return "public.openai.reminder.v1"}}
    func reminderEnabled(_ prefs:UserDefaults)->Bool {
        guard let reminderKey else{return false}
        return StatisticsOptions.isExplicitlyEnabled(prefs.object(forKey:reminderKey))
    }
    /// Only a fresh affirmative decision may replace a malformed preference.
    @MainActor func changeReminder(_ prefs:UserDefaults, confirm:() async throws -> Bool) async -> Bool {
        guard let reminderKey, !Task.isCancelled else{return false}
        if reminderEnabled(prefs) {
            prefs.set(false,forKey:reminderKey)
            if reminderEnabled(prefs) {prefs.removeObject(forKey:reminderKey)}
            return false
        }
        guard (try? await confirm()) == true, !Task.isCancelled else{return false}
        // NSNumber(1) compares equal to true. An equal-value write can leave
        // the old type in place, so remove it only after explicit consent.
        if let old=prefs.object(forKey:reminderKey),CFGetTypeID(old as CFTypeRef) != CFBooleanGetTypeID() {
            prefs.removeObject(forKey:reminderKey)
        }
        prefs.set(true,forKey:reminderKey)
        return reminderEnabled(prefs)
    }
}


// Consent tied to this provider and data flow. Bump this key and reconfirm
// if the source or collection scope changes; it never enables reminders.
enum ResetManualConsent {
    static let key="public.reset.manual.nextreset.v1"
    static let label="重置公告查询授权"
    static func allowed(_ prefs:UserDefaults)->Bool {
        StatisticsOptions.isExplicitlyEnabled(prefs.object(forKey:key))
    }
    @MainActor static func authorize(_ prefs:UserDefaults,confirm:()->Bool)->Bool {
        if allowed(prefs) {return true}
        guard confirm() else{return false}
        if let old=prefs.object(forKey:key),CFGetTypeID(old as CFTypeRef) != CFBooleanGetTypeID() {prefs.removeObject(forKey:key)}
        prefs.set(true,forKey:key)
        return allowed(prefs)
    }
    static func revoke(_ prefs:UserDefaults) {
        prefs.set(false,forKey:key)
        if allowed(prefs) {prefs.removeObject(forKey:key)}
    }
}
