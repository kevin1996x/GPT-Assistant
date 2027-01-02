import Foundation

/// Official aggregate service status, independent of local usage/account data.
enum OpenAIHealth:String,Codable,CaseIterable {
    case unknown,operational,maintenance,degraded,partial,major
    var severity:Int {switch self {case .unknown:return -1;case .operational:return 0;case .maintenance:return 1;case .degraded:return 2;case .partial:return 3;case .major:return 4}}
    var label:String {switch self {case .unknown:return "未知";case .operational:return "正常";case .maintenance:return "维护中";case .degraded:return "性能下降";case .partial:return "部分故障";case .major:return "重大故障"}}
    static func component(_ raw:String?)->Self {
        switch raw {case "operational":return .operational;case "under_maintenance":return .maintenance;case "degraded_performance":return .degraded;case "partial_outage":return .partial;case "major_outage":return .major;default:return .unknown}
    }
    static func overall(_ raw:String?)->Self {
        switch raw {case "none":return .operational;case "maintenance":return .maintenance;case "minor":return .degraded;case "major":return .partial;case "critical":return .major;default:return .unknown}
    }
}
enum OpenAIServiceGroup:String,CaseIterable,Codable {
    case overall,chatGPT,codex,api,desktop
    var label:String {switch self {case .overall:return "整体";case .chatGPT:return "ChatGPT";case .codex:return "Codex";case .api:return "API";case .desktop:return "Codex 桌面端"}}
    // IDs from official summary.json cross-checked against the official status
    // site's API/ChatGPT/Codex headings. Desktop belongs to ChatGPT in the
    // official listing and also participates in our Codex aggregate.
    // Never map by list order or Login name.
    var ids:[String] {
        switch self {
        case .overall:return []
        case .desktop:return ["01KMKFAMWKQ81YWSE1Z18R6VHR"]
        case .codex:return ["01JVCV8YSWZFRSM1G5CVP253SK","01KMP3KP5MGE23B80K1EK4S8PV","01KMKFAMWKNQ84Z1766MV08ZDE","01KMP3KP5M8X0EBTVW6KN327EE","01KMKFAMWKQ81YWSE1Z18R6VHR"]
        case .api:return [
            "01JMXBRMFE6N2NNT7DG6XZQ6PW","01JP8CD9JR3HR6Y7G4Q75N4DVW","01M3Q6W0264T1RJS1YEM47CAQJ","01M3Q6W0262E8VW5DE1MJMMN0T",
            "01JMXBRMFEMZK0HPK19RYET250","01JMXBRMFEV0AJ0VVS68N9CD6R","01JMXBRMFE4MAP2BHSJNZ787WX","01JMXBRMFE5ESNNV8JDHVCGSRD",
            "01JMXBRMFEKVBWKK82B44QFMCE","01JMXBRMFEVZ7E0X9GD9FWR9WX","01JMXBRMFEQW613TFE89F45035","01JMXBRMFESJCBGJR10PDD3WCQ",
            "01JSM5RTJWHRWDTS6Q604VEW3B","01M534EG9N1SYV22NNJPRGYESP"]
        case .chatGPT:return [
            "01JMXBNJXGV1T5GT2M9XA83XNG","01JMXBNJXG1S2D9V65P1ZZTD94","01KX45G1SH21AX5DT93D4HMF0P",
            "01KMKFAMWKQ81YWSE1Z18R6VHR","01JNKS9D9S72PMP1938PVFFQN4","01JMXBNJXGKKP51D4DEJ2HZJ8Q","01JMXBNJXG1YMQPPCPCQX3MPA2",
            "01JMXBNJXGGT5SR5DB9J7GYY48","01JQ7EKW990MSPSWVXC7VPV2ZJ","01JSYVYQSWMJ9QG35XHP08BHA7","01JSG1XMJ9RVJJQ0E85NVSJ2AZ",
            "01M3Q6NERHVE2WPPAQRHBAC6XB","01M3Q6NERHS4BG0HQ85VAR1SRH","01KX45G1SHQQ9DTAX9S4W7FV8G","01K6TVGGGDCP0PPGCHXAG3AQX8"]
        }
    }
    func health(components:[String:OpenAIHealth],overall:OpenAIHealth)->OpenAIHealth {
        if self == .overall {return overall}
        let values=ids.map{components[$0] ?? .unknown}
        let worst=values.max(by:{$0.severity<$1.severity}) ?? .unknown
        // A verified degraded component is useful even if another is missing.
        // But incomplete coverage can never prove the group healthy.
        return worst == .operational && values.contains(.unknown) ? .unknown:worst
    }
}
struct OpenAIStatusSummary:Equatable {
    let fetchedAt:Date
    let overall:OpenAIHealth
    let components:[String:OpenAIHealth]
    func health(_ group:OpenAIServiceGroup)->OpenAIHealth {group.health(components:components,overall:overall)}
}
enum OpenAIIncidentStage:String,Codable {
    case investigating,identified,monitoring,resolved,postmortem,scheduled,in_progress,verifying,completed,unknown
    var active:Bool {[.investigating,.identified,.monitoring,.in_progress,.verifying].contains(self)}
    var recovered:Bool {[.resolved,.postmortem,.completed].contains(self)}
    var label:String {switch self {case .investigating:return "调查中";case .identified:return "已定位";case .monitoring:return "监控中";case .resolved,.postmortem,.completed:return "已恢复";case .scheduled:return "计划维护";case .in_progress:return "维护中";case .verifying:return "验证中";case .unknown:return "未知"}}
}
struct OpenAIServiceIncident:Equatable {
    let id,title:String
    let stage:OpenAIIncidentStage
    let published,updated:Date
    var officialURL:URL {URL(string:"https://status.openai.com/incidents/"+id)!}
}
struct OpenAIStatusIncidents:Equatable {
    let fetchedAt:Date
    let records:[OpenAIServiceIncident]
    var display:[OpenAIServiceIncident] {
        Array(records.sorted{ a,b in
            if a.stage.active != b.stage.active {return a.stage.active}
            return (a.published,a.id)>(b.published,b.id)
        }.prefix(10))
    }
}
enum OpenAIServiceParser {
    static let summaryURL=URL(string:"https://status.openai.com/api/v2/summary.json")!
    static let incidentsURL=URL(string:"https://status.openai.com/api/v2/incidents.json")!
    static let website=URL(string:"https://status.openai.com/")!
    static let pageID="01JMDK9XYNY6RXSED6SDWW50WY"
    static let summaryLimit=256*1024,incidentLimit=2*1024*1024
    static func id(_ value:String?)->String? {
        guard let value,value.range(of:#"\A[A-Za-z0-9]{1,64}\z"#,options:.regularExpression) != nil else{return nil}
        return value
    }
    static func title(_ value:String?)->String? {
        guard let value,value.utf8.count<=800,!value.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0) || ($0.value>=0x202A && $0.value<=0x202E) || ($0.value>=0x2066 && $0.value<=0x2069)}) else{return nil}
        let text=value.trimmingCharacters(in:.whitespacesAndNewlines)
        return text.isEmpty ? nil:String(text.prefix(180))
    }
    static func date(_ value:String?)->Date? {
        guard let value,value.utf8.count<=40 else{return nil}
        let f=ISO8601DateFormatter();f.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        if let date=f.date(from:value) {return date}
        f.formatOptions=[.withInternetDateTime];return f.date(from:value)
    }
    private static func root(_ data:Data,limit:Int)->[String:Any]? {
        guard data.count<=limit,let root=try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let page=root["page"] as? [String:Any],page["id"] as? String==pageID,
              let url=page["url"] as? String,[website.absoluteString,"https://status.openai.com"].contains(url) else{return nil}
        return root
    }
    static func summary(_ data:Data,now:Date)->OpenAIStatusSummary? {
        guard let root=root(data,limit:summaryLimit),let status=root["status"] as? [String:Any],
              let components=root["components"] as? [[String:Any]],components.count<=200 else{return nil}
        var result:[String:OpenAIHealth]=[:]
        for component in components {
            guard let key=id(component["id"] as? String),result[key]==nil else{return nil}
            result[key]=OpenAIHealth.component(component["status"] as? String)
        }
        return OpenAIStatusSummary(fetchedAt:now,overall:OpenAIHealth.overall(status["indicator"] as? String),components:result)
    }
    static func incidents(_ data:Data,now:Date)->OpenAIStatusIncidents? {
        guard let root=root(data,limit:incidentLimit),let rows=root["incidents"] as? [[String:Any]],rows.count<=200 else{return nil}
        var ids=Set<String>(),records=[OpenAIServiceIncident]()
        for row in rows {
            guard let key=id(row["id"] as? String),ids.insert(key).inserted,
                  let name=title(row["name"] as? String),let created=date(row["created_at"] as? String),
                  let updated=date(row["updated_at"] as? String),created<=updated,updated<=now.addingTimeInterval(300) else{return nil}
            // The incident's creation and update timestamps are the authoritative
            // fields. Never turn retrieval time or summary timestamp into them.
            let stage=OpenAIIncidentStage(rawValue:row["status"] as? String ?? "") ?? .unknown
            records.append(OpenAIServiceIncident(id:key,title:name,stage:stage,published:created,updated:updated))
        }
        return OpenAIStatusIncidents(fetchedAt:now,records:records)
    }
}

/// Last successful endpoint results are separate. A partial or failed update
/// is always displayed as cached/unknown, never inferred to be healthy.
struct OpenAIStatusCache {
    var summary:OpenAIStatusSummary?
    var incidents:OpenAIStatusIncidents?
    var summaryFailed=false,incidentsFailed=false
    var attemptedAt:Date?
    mutating func accept(summary:OpenAIStatusSummary?,incidents:OpenAIStatusIncidents?,at now:Date){
        attemptedAt=now;summaryFailed=summary==nil;incidentsFailed=incidents==nil
        if let summary {self.summary=summary}
        if let incidents {self.incidents=incidents}
    }
    func summaryStale(at now:Date)->Bool {
        summaryFailed || (summary.map{now<$0.fetchedAt || now.timeIntervalSince($0.fetchedAt)>900} ?? true)
    }
    func incidentsStale(at now:Date)->Bool {
        incidentsFailed || (incidents.map{now<$0.fetchedAt || now.timeIntervalSince($0.fetchedAt)>900} ?? true)
    }
}
struct OpenAIStatusNoticeMemory:Codable {
    var groups:[String:OpenAIHealth]?
    var incidents:[String:OpenAIIncidentStage]?
    mutating func evaluate(summary:OpenAIStatusSummary?,incidents feed:OpenAIStatusIncidents?)->[String] {
        var changes=[String]()
        // Independent initial baselines for endpoints. Missing/unknown never
        // advances a known state, and omission never means recovery.
        if let summary {
            let initial=groups==nil
            var old=groups ?? [:]
            for group in OpenAIServiceGroup.allCases {
                let status=summary.health(group)
                guard status != .unknown else{continue}
                if !initial,let prior=old[group.rawValue],prior != status {
                    changes.append(group.label+"："+status.label)
                }
                old[group.rawValue]=status
            }
            groups=old
        }
        if let feed {
            let initial=incidents==nil
            var old=incidents ?? [:]
            for record in feed.records where record.stage != .unknown {
                let prior=old[record.id]
                if !initial,prior != record.stage,
                   record.stage.active || (record.stage.recovered && prior?.active==true) {
                    changes.append(record.title+"："+record.stage.label)
                }
                old[record.id]=record.stage
            }
            // Bounded provider history. Keep active records and the current
            // feed's resolved entries; omission is not interpreted as resolved.
            let current=Set(feed.records.map(\.id))
            old=old.filter{current.contains($0.key) || $0.value.active}
            if old.count>400 {old=old.filter{current.contains($0.key)}}
            incidents=old
        }
        return changes
    }
}
enum OpenAIStatusPollPolicy {
    static func delay(now:Date,lastAttempt:Date?,failures:Int,manual:Bool)->TimeInterval {
        let intervals:[TimeInterval]=[300,600,1200,2400,3600]
        guard let lastAttempt else{return 0}
        let backoff=intervals[min(max(0,failures),4)]
        let interval=manual ? backoff:max(900,backoff)
        return max(0,interval-max(0,now.timeIntervalSince(lastAttempt)))
    }
}
