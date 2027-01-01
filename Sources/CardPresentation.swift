import Foundation
import CoreFoundation

/// Display preferences are independent of privacy authorization.
struct CardPresentationSettings:Equatable {
    static let completionKey="card.presentation.completion.v1"
    static let clickKey="card.presentation.click.v1"
    static let periodicKey="card.presentation.periodic.v1"
    static let intervalKey="card.presentation.intervalMinutes.v1"
    static let presets=[5,10,15,30,60]
    static let customRange=1...1440
    static let defaultInterval=15
    var completion=true
    var click=true
    var periodic=false
    var intervalMinutes=CardPresentationSettings.defaultInterval

    private static func flag(_ prefs:UserDefaults,_ key:String,fallback:Bool)->Bool {
        guard let n=prefs.object(forKey:key) as? NSNumber,CFGetTypeID(n)==CFBooleanGetTypeID() else{return fallback}
        return n.boolValue
    }
    static func read(_ prefs:UserDefaults)->Self {
        var interval=defaultInterval
        if let n=prefs.object(forKey:intervalKey) as? NSNumber,
           CFGetTypeID(n) != CFBooleanGetTypeID(),
           n.doubleValue.isFinite,let exact=Int(exactly:n.doubleValue),customRange.contains(exact) {
            interval=exact
        }
        return Self(completion:flag(prefs,completionKey,fallback:true),
                    click:flag(prefs,clickKey,fallback:true),
                    periodic:flag(prefs,periodicKey,fallback:false),intervalMinutes:interval)
    }
    func save(_ prefs:UserDefaults){
        prefs.set(completion,forKey:Self.completionKey)
        prefs.set(click,forKey:Self.clickKey)
        prefs.set(periodic,forKey:Self.periodicKey)
        prefs.set(Self.customRange.contains(intervalMinutes) ? intervalMinutes:Self.defaultInterval,forKey:Self.intervalKey)
    }
}

enum CardPresentationTrigger:Equatable { case completion, click, periodic, explicit }

/// A one-shot timer policy separate from quota refresh. A late timer fires once;
/// missed periods are never replayed. Call on the AppKit main thread.
struct CardPresentationPolicy {
    private(set) var settings=CardPresentationSettings()
    private(set) var nextPeriodic:TimeInterval?
    private var lastAutomatic:TimeInterval?
    private var suspended=false
    private static let automaticCooldown:TimeInterval=10

    mutating func configure(_ newSettings:CardPresentationSettings,at now:TimeInterval) {
        var normalized=newSettings
        if !CardPresentationSettings.customRange.contains(normalized.intervalMinutes) {
            normalized.intervalMinutes=CardPresentationSettings.defaultInterval
        }
        let changed=settings.periodic != normalized.periodic || settings.intervalMinutes != normalized.intervalMinutes
        settings=normalized
        if changed || nextPeriodic==nil {resetInterval(at:now)}
    }
    private mutating func resetInterval(at now:TimeInterval){
        nextPeriodic = settings.periodic && !suspended ? now+Double(settings.intervalMinutes)*60:nil
    }
    mutating func suspend(){suspended=true;nextPeriodic=nil}
    mutating func resume(at now:TimeInterval){suspended=false;resetInterval(at:now)}
    mutating func periodicDue(at now:TimeInterval)->Bool {
        guard !suspended,settings.periodic,let deadline=nextPeriodic,now>=deadline else{return false}
        resetInterval(at:now)
        return true
    }
    mutating func shouldPresent(_ trigger:CardPresentationTrigger,at now:TimeInterval,cardOpen:Bool,menuOpen:Bool)->Bool {
        guard !suspended,!cardOpen,!menuOpen else{return false}
        switch trigger {
        case .explicit:return true
        case .click:return settings.click
        case .completion,.periodic:
            guard (trigger == .completion ? settings.completion:settings.periodic) else{return false}
            if let last=lastAutomatic,now>=last,now-last<Self.automaticCooldown {return false}
            lastAutomatic=now
            return true
        }
    }
}
