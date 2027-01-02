import Foundation
import CoreFoundation

enum StatisticsFeature:String,CaseIterable {
    case taskUsage,dailyHistory,plusExhaustion,subscriptionDate,resetCredits,plusWindowUsage,tokenDetails
    var key:String {"stats.v1."+rawValue}
    var label:String {
        switch self {
        case .taskUsage:return "任务 Token 与速度"
        case .dailyHistory:return "每日 Token 图"
        case .plusExhaustion:return "Plus 5小时触底次数"
        case .subscriptionDate:return "套餐续费／到期日期"
        case .resetCredits:return "可用重置次数"
        case .plusWindowUsage:return "Plus 5 小时触底用量"
        case .tokenDetails:return "Token 详情统计"
        }
    }
}
struct StatisticsOptions:Equatable {
    var taskUsage=false,dailyHistory=false,plusExhaustion=false,subscriptionDate=false,resetCredits=false,plusWindowUsage=false,tokenDetails=false
    /// UserDefaults is an Objective-C property list. Darwin Foundation may
    /// bridge NSNumber(1) to Swift Bool; test the actual CFBoolean identity
    /// before reading the boolean value so corrupted numeric preferences fail closed.
    static func isExplicitlyEnabled(_ value:Any?)->Bool {
        guard let number=value as? NSNumber,CFGetTypeID(number)==CFBooleanGetTypeID() else{return false}
        return number.boolValue
    }
    static func read(_ preferences:UserDefaults)->Self {
        // Explicit independent opt-ins; missing and corrupted legacy keys
        // never enable new collection or display.
        var result=Self()
        for feature in StatisticsFeature.allCases {result[feature]=isExplicitlyEnabled(preferences.object(forKey:feature.key))}
        return result
    }
    subscript(_ feature:StatisticsFeature)->Bool {
        get {
            switch feature {
            case .taskUsage:return taskUsage
            case .dailyHistory:return dailyHistory
            case .plusExhaustion:return plusExhaustion
            case .subscriptionDate:return subscriptionDate
            case .resetCredits:return resetCredits
            case .plusWindowUsage:return plusWindowUsage
            case .tokenDetails:return tokenDetails
            }
        }
        set {
            switch feature {
            case .taskUsage:taskUsage=newValue
            case .dailyHistory:dailyHistory=newValue
            case .plusExhaustion:plusExhaustion=newValue
            case .subscriptionDate:subscriptionDate=newValue
            case .resetCredits:resetCredits=newValue
            case .plusWindowUsage:plusWindowUsage=newValue
            case .tokenDetails:tokenDetails=newValue
            }
        }
    }
}

struct StatisticsAccess {
    let options:StatisticsOptions
    let sessions,online,hostVerified:Bool
    func allows(_ feature:StatisticsFeature)->Bool {
        guard options[feature] else{return false}
        switch feature {
        case .taskUsage:return sessions && hostVerified
        case .dailyHistory,.tokenDetails:return sessions
        case .plusWindowUsage:return sessions && online
        case .plusExhaustion,.resetCredits:return online
        case .subscriptionDate:return true
        }
    }
}

enum TaskMetric:String,CaseIterable {
    case speed,turnTotal,conversationTotal,duration
    var key:String {"stats.card.v1."+rawValue}
    var label:String {switch self {case .speed:return "tok/s";case .turnTotal:return "本次消耗";case .conversationTotal:return "对话累计";case .duration:return "运行时间"}}
    func enabled(_ prefs:UserDefaults)->Bool {
        let value=prefs.object(forKey:key)
        if self == .speed && value==nil {return StatisticsOptions.isExplicitlyEnabled(prefs.object(forKey:StatisticsFeature.taskUsage.key))}
        return StatisticsOptions.isExplicitlyEnabled(value)
    }
    static func selected(_ prefs:UserDefaults)->Set<Self> {Set(allCases.filter{$0.enabled(prefs)})}
    static func toggle(_ metric:Self,_ prefs:UserDefaults) {
        // Materialize the legacy speed display before changing its old enable
        // bit, so enabling another metric never implicitly enables speed.
        let old=selected(prefs)
        for item in allCases {prefs.set(item==metric ? !old.contains(item):old.contains(item),forKey:item.key)}
        prefs.set(!selected(prefs).isEmpty,forKey:StatisticsFeature.taskUsage.key)
    }
}
