import Foundation
@main struct CardPresentationTests {
    static func main(){
        let name="gptassistant-card-policy-"+UUID().uuidString
        let prefs=UserDefaults(suiteName:name)!
        defer{prefs.removePersistentDomain(forName:name)}
        let original=CardPresentationSettings.read(prefs)
        precondition(original.completion && original.click && !original.periodic && original.intervalMinutes==15)
        var selected=original
        selected.completion=false;selected.click=false;selected.periodic=true
        selected.intervalMinutes=30
        selected.save(prefs)
        precondition(CardPresentationSettings.read(prefs)==selected)
        selected.completion=true;selected.save(prefs)
        precondition(CardPresentationSettings.read(prefs).completion && CardPresentationSettings.read(prefs).periodic)
        precondition(CardPresentationSettings.presets==[5,10,15,30,60])
        selected.intervalMinutes=7;selected.save(prefs)
        precondition(CardPresentationSettings.read(prefs).intervalMinutes==7)
        prefs.set(0,forKey:CardPresentationSettings.intervalKey)
        precondition(CardPresentationSettings.read(prefs).intervalMinutes==15)
        prefs.set(1441,forKey:CardPresentationSettings.intervalKey)
        precondition(CardPresentationSettings.read(prefs).intervalMinutes==15)
        prefs.set(true,forKey:CardPresentationSettings.intervalKey)
        precondition(CardPresentationSettings.read(prefs).intervalMinutes==15)
        print("PASS card defaults, independent multi-selection, custom interval, persistence and invalid values")
        var policy=CardPresentationPolicy()
        let now=1000.0
        policy.configure(original,at:now)
        precondition(policy.nextPeriodic==nil)
        precondition(!policy.shouldPresent(.periodic,at:now,cardOpen:false,menuOpen:false))
        precondition(policy.shouldPresent(.completion,at:now,cardOpen:false,menuOpen:false))
        precondition(!policy.shouldPresent(.completion,at:now+3,cardOpen:false,menuOpen:false))
        precondition(!policy.shouldPresent(.completion,at:now+11,cardOpen:true,menuOpen:false))
        precondition(!policy.shouldPresent(.completion,at:now+12,cardOpen:false,menuOpen:true))
        precondition(policy.shouldPresent(.click,at:now+4,cardOpen:false,menuOpen:false))
        precondition(policy.shouldPresent(.explicit,at:now+4,cardOpen:false,menuOpen:false))
        selected.completion=false;selected.click=false;selected.periodic=true;selected.intervalMinutes=5
        policy.configure(selected,at:now)
        precondition(!policy.shouldPresent(.completion,at:now+30,cardOpen:false,menuOpen:false))
        precondition(!policy.shouldPresent(.click,at:now+30,cardOpen:false,menuOpen:false))
        precondition(policy.shouldPresent(.explicit,at:now+30,cardOpen:false,menuOpen:false))
        precondition(policy.nextPeriodic==now+300)
        precondition(!policy.periodicDue(at:now+299))
        precondition(policy.periodicDue(at:now+300))
        precondition(policy.nextPeriodic==now+600)
        precondition(policy.shouldPresent(.periodic,at:now+300,cardOpen:false,menuOpen:false))
        precondition(!policy.periodicDue(at:now+300))
        // A late timer fires once only rather than replaying missed intervals.
        precondition(policy.periodicDue(at:now+2000))
        precondition(policy.nextPeriodic==now+2300 && !policy.periodicDue(at:now+2000))
        policy.suspend()
        precondition(policy.nextPeriodic==nil && !policy.periodicDue(at:now+2500))
        policy.resume(at:now+2500)
        precondition(policy.nextPeriodic==now+2800)
        precondition(!policy.periodicDue(at:now+2500))
        selected.periodic=false
        policy.configure(selected,at:now+2501)
        precondition(policy.nextPeriodic==nil)
        print("PASS card event routing, cooldown, in-place protection, one-shot periodic, sleep resume, explicit access")
    }
}
