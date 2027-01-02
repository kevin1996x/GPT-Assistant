import Foundation
@main struct StatisticsOptionsTests {
    static func main() {
        let key="local.gptassistant.stats-fixture."+UUID().uuidString
        let prefs=UserDefaults(suiteName:key)!;defer{prefs.removePersistentDomain(forName:key)}
        prefs.set(true,forKey:"privacy.sessions.v1");prefs.set(true,forKey:"privacy.online.v1")
        precondition(StatisticsOptions.read(prefs)==StatisticsOptions())
        for feature in StatisticsFeature.allCases {
            prefs.set(true,forKey:feature.key)
            let options=StatisticsOptions.read(prefs)
            for other in StatisticsFeature.allCases {precondition(options[other]==(feature==other))}
            prefs.set(false,forKey:feature.key)
        }
        // Foundation on Darwin may bridge numeric NSNumber(1) to Swift Bool;
        // only genuine CFBoolean/Swift Bool is an explicit opt-in.
        precondition(StatisticsOptions.isExplicitlyEnabled(true))
        precondition(StatisticsOptions.isExplicitlyEnabled(NSNumber(value:true)))
        precondition(!StatisticsOptions.isExplicitlyEnabled(false))
        precondition(!StatisticsOptions.isExplicitlyEnabled(NSNumber(value:false)))
        for bad:Any? in [nil, NSNumber(value:1), NSNumber(value:0), NSNumber(value:-1),
                         NSNumber(value:1.0), 1, 0, 1.0, "true", "1", Data([1]), [true], ["enabled":true]] {
            precondition(!StatisticsOptions.isExplicitlyEnabled(bad),"only a genuine Boolean true is an opt-in")
        }
        for bad in [1 as Any, NSNumber(value:1), 1.0, 0, "true", "1", Data([1])] {
            prefs.set(bad,forKey:StatisticsFeature.dailyHistory.key)
            precondition(!StatisticsOptions.read(prefs).dailyHistory)
        }
        prefs.removeObject(forKey:StatisticsFeature.dailyHistory.key)
        for key in ["stats.v1.ipCheck","stats.v1.resetReminder"] {prefs.set(true,forKey:key)}
        precondition(StatisticsOptions.read(prefs)==StatisticsOptions(),"future network preferences ignored")
        precondition(prefs.bool(forKey:"privacy.sessions.v1") && prefs.bool(forKey:"privacy.online.v1"))
        precondition(StatisticsFeature.plusWindowUsage.label=="Plus 5 小时触底用量")
        precondition(StatisticsFeature.plusExhaustion.label != StatisticsFeature.plusWindowUsage.label)
        var options=StatisticsOptions()
        let none=StatisticsAccess(options:options,sessions:true,online:true,hostVerified:true)
        precondition(StatisticsFeature.allCases.allSatisfy{!none.allows($0)})
        options.taskUsage=true;options.dailyHistory=true;options.plusExhaustion=true
        options.subscriptionDate=true;options.resetCredits=true;options.plusWindowUsage=true;options.tokenDetails=true
        let offline=StatisticsAccess(options:options,sessions:false,online:false,hostVerified:false)
        precondition(!offline.allows(.taskUsage) && !offline.allows(.dailyHistory) && !offline.allows(.plusExhaustion) && !offline.allows(.resetCredits))
        precondition(offline.allows(.subscriptionDate) && !offline.allows(.plusWindowUsage) && !offline.allows(.tokenDetails))
        precondition(!StatisticsAccess(options:options,sessions:true,online:false,hostVerified:true).allows(.plusWindowUsage))
        let independent=StatisticsAccess(options:options,sessions:true,online:true,hostVerified:false)
        precondition(!independent.allows(.taskUsage) && independent.allows(.dailyHistory))
        let linked=StatisticsAccess(options:options,sessions:true,online:true,hostVerified:true)
        precondition(StatisticsFeature.allCases.allSatisfy{linked.allows($0)})
        // New display options are independent of historical/plan statistics.
        prefs.removeObject(forKey:StatisticsFeature.taskUsage.key)
        for item in TaskMetric.allCases {prefs.removeObject(forKey:item.key)}
        precondition(TaskMetric.selected(prefs).isEmpty)
        prefs.set(true,forKey:StatisticsFeature.taskUsage.key)
        precondition(TaskMetric.selected(prefs)==[.speed],"preserve legacy enabled speed")
        prefs.removeObject(forKey:StatisticsFeature.taskUsage.key)
        for item in TaskMetric.allCases {
            TaskMetric.toggle(item,prefs)
            precondition(TaskMetric.selected(prefs)==[item] && StatisticsOptions.read(prefs).taskUsage)
            precondition(!StatisticsOptions.read(prefs).dailyHistory,"display does not enable history")
            TaskMetric.toggle(item,prefs)
            precondition(TaskMetric.selected(prefs).isEmpty && !StatisticsOptions.read(prefs).taskUsage)
        }
        for item in TaskMetric.allCases {TaskMetric.toggle(item,prefs)}
        precondition(TaskMetric.selected(prefs).count==4)
        prefs.set(true,forKey:StatisticsFeature.dailyHistory.key)
        for item in TaskMetric.allCases {TaskMetric.toggle(item,prefs)}
        precondition(TaskMetric.selected(prefs).isEmpty && StatisticsOptions.read(prefs).dailyHistory)
        print("PASS all new statistics default off and independently toggle without changing old authorizations")
    }
}
