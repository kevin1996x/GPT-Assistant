import Foundation
// Model a defaults backend that coalesces equal NSNumbers or drops a write.
private final class CoalescingDefaults:UserDefaults {
    var dropWrites=false
    override func set(_ value:Bool,forKey key:String) {
        if dropWrites {return}
        if let old=object(forKey:key) as? NSNumber,old.isEqual(NSNumber(value:value)) {return}
        super.set(value,forKey:key)
    }
}

@main struct OpenAIServiceStatusTests {
 @MainActor static func main() async throws {
    let now=Date(timeIntervalSince1970:1_800_000_000), iso=ISO8601DateFormatter()
    let page=["id":OpenAIServiceParser.pageID,"url":OpenAIServiceParser.website.absoluteString]
    let known=Set(OpenAIServiceGroup.allCases.flatMap(\.ids))
    func summary(_ codes:[String:String], indicator:String="none", pageOverride:[String:String]?=nil)throws->OpenAIStatusSummary? {
        let object:[String:Any]=["page":pageOverride ?? page,"status":["indicator":indicator],
            "components":codes.sorted{$0.key<$1.key}.map{["id":$0.key,"status":$0.value,"name":"Login"]}]
        return OpenAIServiceParser.summary(try JSONSerialization.data(withJSONObject:object),now:now)
    }
    var codes=Dictionary(uniqueKeysWithValues:known.map{($0,"operational")})
    let healthy=try summary(codes)!
    precondition(OpenAIServiceGroup.allCases.allSatisfy{healthy.health($0) == .operational})
    let desktop=OpenAIServiceGroup.desktop.ids[0]
    codes[desktop]="degraded_performance"
    let degraded=try summary(codes,indicator:"minor")!
    precondition(degraded.health(.desktop) == .degraded && degraded.health(.codex) == .degraded && degraded.health(.chatGPT) == .degraded)
    codes.removeValue(forKey:desktop)
    let missing=try summary(codes,indicator:"minor")!
    precondition(missing.health(.desktop) == .unknown && missing.health(.codex) == .unknown)
    let wrong=try summary(codes,pageOverride:["id":"wrong","url":page["url"]!]);precondition(wrong==nil)
    func feed(_ stage:String,include:Bool=true)throws->OpenAIStatusIncidents? {
        let row:[String:Any]=["id":"fixture1","name":"Synthetic incident","status":stage,
            "created_at":iso.string(from:now.addingTimeInterval(-3600)),"updated_at":iso.string(from:now)]
        return OpenAIServiceParser.incidents(try JSONSerialization.data(withJSONObject:["page":page,"incidents":include ? [row]:[]]),now:now)
    }
    let active=try feed("investigating")!, resolved=try feed("resolved")!, empty=try feed("resolved",include:false)!
    precondition(active.records.first?.stage.active==true && resolved.records.first?.stage.recovered==true)
    precondition(active.records.first?.published==now.addingTimeInterval(-3600))
    precondition(active.records.first?.officialURL.host=="status.openai.com")
    var notice=OpenAIStatusNoticeMemory()
    precondition(notice.evaluate(summary:healthy,incidents:empty).isEmpty,"first baseline silent")
    let changes=notice.evaluate(summary:degraded,incidents:active)
    precondition(changes.contains(where:{$0.contains("Codex 桌面端")}) && changes.contains(where:{$0.contains("Synthetic incident")}))
    precondition(notice.evaluate(summary:degraded,incidents:active).isEmpty,"dedup unchanged")
    precondition(notice.evaluate(summary:nil,incidents:nil).isEmpty,"network failure does not describe recovery")
    precondition(notice.evaluate(summary:missing,incidents:empty).isEmpty,"missing desktop/omitted incident is not healthy/recovered")
    let recovery=notice.evaluate(summary:healthy,incidents:resolved)
    precondition(recovery.contains(where:{$0.contains("已恢复")}) && recovery.contains(where:{$0.contains("正常")}))
    precondition(notice.evaluate(summary:healthy,incidents:resolved).isEmpty)
    var cache=OpenAIStatusCache()
    precondition(cache.summaryStale(at:now) && cache.incidentsStale(at:now))
    cache.accept(summary:healthy,incidents:active,at:now)
    precondition(!cache.summaryStale(at:now) && !cache.incidentsStale(at:now))
    cache.accept(summary:nil,incidents:resolved,at:now)
    precondition(cache.summaryStale(at:now) && !cache.incidentsStale(at:now) && cache.summary==healthy)
    func delay(_ seconds:TimeInterval,_ failures:Int=0,manual:Bool=false)->TimeInterval {
        OpenAIStatusPollPolicy.delay(now:now.addingTimeInterval(seconds),lastAttempt:now,failures:failures,manual:manual)
    }
    precondition(OpenAIStatusPollPolicy.delay(now:now,lastAttempt:nil,failures:0,manual:false)==0)
    precondition(delay(0)==900 && delay(899)==1 && delay(900)==0)
    precondition(delay(299,manual:true)==1 && delay(300,manual:true)==0)
    for (failures,original) in [300.0,600,1200,2400,3600].enumerated() {
        precondition(delay(0,failures,manual:true)==original)
        precondition(delay(0,failures)==max(900,original))
    }
    precondition(delay(60,4)==3540)
    let name="public-tool-fixture."+UUID().uuidString,prefs=UserDefaults(suiteName:name)!
    defer {prefs.removePersistentDomain(forName:name)}
    prefs.set(true,forKey:"stats.v1.resetReminder");prefs.set(true,forKey:"stats.v1.ipCheck")
    precondition(PublicUtility.allCases.allSatisfy{!$0.reminderEnabled(prefs)})
    let ip=await PublicUtility.ip.changeReminder(prefs){preconditionFailure("IP has no reminder")}
    precondition(!ip && PublicUtility.ip.reminderKey==nil)
    let coalescing=CoalescingDefaults(suiteName:name)!
    for utility in [PublicUtility.service,.reset] {
        let key=utility.reminderKey!
        let other:PublicUtility=utility == .service ? .reset:.service
        coalescing.set(1,forKey:key)
        coalescing.set(true,forKey:key)
        precondition(!utility.reminderEnabled(coalescing),"numeric 1 survives an equal-value write")
        let denied=await utility.changeReminder(coalescing){false}
        let failed=await utility.changeReminder(coalescing){throw CocoaError(.userCancelled)}
        let cancelled=await Task { @MainActor in
            await utility.changeReminder(coalescing){
                withUnsafeCurrentTask{$0?.cancel()}
                return true
            }
        }.value
        precondition(!denied && !failed && !cancelled && !utility.reminderEnabled(coalescing))
        precondition((coalescing.object(forKey:key) as? NSNumber)?.intValue==1,"no repair without consent")
        let enabled=await utility.changeReminder(coalescing){true}
        precondition(enabled && utility.reminderEnabled(coalescing) && !other.reminderEnabled(coalescing))
        precondition(StatisticsOptions.isExplicitlyEnabled(coalescing.persistentDomain(forName:name)?[key]))
        let revoked=await utility.changeReminder(coalescing){preconditionFailure("revocation cannot prompt")}
        precondition(!revoked && !utility.reminderEnabled(coalescing))
        coalescing.dropWrites=true
        let dropped=await utility.changeReminder(coalescing){true}
        precondition(!dropped && !utility.reminderEnabled(coalescing))
        coalescing.dropWrites=false
        let optedIn=await utility.changeReminder(coalescing){true}
        precondition(optedIn)
        coalescing.dropWrites=true
        let stopped=await utility.changeReminder(coalescing){preconditionFailure("revocation cannot prompt")}
        precondition(!stopped && !utility.reminderEnabled(coalescing),"failed false write must not preserve consent")
        coalescing.dropWrites=false

        // Exercise the unmodified Darwin implementation and a fresh suite reader.
        prefs.set(1,forKey:key)
        precondition(!utility.reminderEnabled(prefs))
        let saved=await utility.changeReminder(prefs){true}
        precondition(saved && utility.reminderEnabled(UserDefaults(suiteName:name)!) && !other.reminderEnabled(prefs))
        let off=await utility.changeReminder(prefs){preconditionFailure("revocation cannot prompt")}
        precondition(!off && !utility.reminderEnabled(UserDefaults(suiteName:name)!))
    }
    let manualKey=ResetManualConsent.key
    precondition(!ResetManualConsent.allowed(prefs))
    coalescing.set(1,forKey:manualKey)
    precondition(!ResetManualConsent.allowed(coalescing))
    precondition(!ResetManualConsent.authorize(coalescing){false})
    precondition(!ResetManualConsent.allowed(coalescing))
    var prompts=0
    precondition(ResetManualConsent.authorize(coalescing){prompts+=1;return true})
    precondition(ResetManualConsent.authorize(UserDefaults(suiteName:name)!){preconditionFailure("repeat prompt")})
    precondition(prompts==1 && PublicUtility.allCases.allSatisfy{!$0.reminderEnabled(prefs)})
    ResetManualConsent.revoke(coalescing)
    precondition(!ResetManualConsent.allowed(UserDefaults(suiteName:name)!))
    coalescing.dropWrites=true
    precondition(!ResetManualConsent.authorize(coalescing){true})
    coalescing.dropWrites=false
    print("PASS separate remembered reset manual consent, corrupt type, cancel, persistence, revoke and no reminders")
    print("PASS both reminders: strict consent, equal-number repair, denial, error, cancellation, dropped write, persistence and revocation")
    print("PASS official status health/desktop mapping, first-check silence, transitions/recovery/dedup, missing/failure, cache, polling backoff and independent consent")
 }
}
