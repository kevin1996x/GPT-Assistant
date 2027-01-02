import Foundation

// NextReset public records, not personal usage or account quota.
// https://nextreset.org/developers/
struct ResetNotice: Codable, Equatable {
    let id: String
    let revision: Int
    let kind: String
    let stage: String
    let post: String
    let published: Date
    let expected: Date?
    let plans: [String]
    // A valid, explicit empty plan array on a global reset is unqualified.
    // Old cached rows or unknown/invalid scope never imply all users.
    var unqualifiedGlobal: Bool? = nil
    var sourceGroup: String? = nil
    var scopeText:String {
        if !plans.isEmpty {return plans.joined(separator:", ")}
        return kind=="automatic_global" && unqualifiedGlobal==true ? "全员重置（未限定范围）":"未明确"
    }
    var stageGroup: String { ["announced","scheduled"].contains(stage) ? "announcement" : (["rollout","rolling_out"].contains(stage) ? "rollout" : stage) }
    var timingKey: Int64 { stageGroup == "announcement" ? Int64((expected?.timeIntervalSince1970 ?? 0) / 60) : 0 }
    var key: String { "\(kind)|\(stageGroup)|\(post)|\(timingKey)" }
    var eventKey: String { "\(kind)|\(stageGroup)|\(id)|\(timingKey)" }
}

struct ResetNoticeFeed {
    static let endpoint = URL(string: "https://nextreset.org/api/v1/events.json")!
    static let attribution = "NextReset (independent public tracker)"
    static let maxBytes = 2 * 1024 * 1024
    let asOf: Date
    let records: [ResetNotice]
    // All revisions, including retractions and unknown stages, suppress older notices.
    let revisions: [String: Int]
    static func date(_ value: String?) -> Date? {
        guard let value, value.hasSuffix("Z"), value.count <= 32 else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: value) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: value)
    }
    static func trustedPost(_ value: String) -> Bool {
        value.range(of: #"\Ahttps://x\.com/thsottiaux/status/[0-9]{1,20}\z"#, options: .regularExpression) != nil
    }
    static func parse(_ data: Data, now: Date) -> ResetNoticeFeed? {
        guard data.count <= maxBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["schemaVersion"] as? String == "1.0",
              let asOf = date(root["dataAsOf"] as? String), now.timeIntervalSince(asOf) <= 7200,
              asOf.timeIntervalSince(now) <= 300,
              let events = root["events"] as? [[String: Any]], events.count <= 2000 else { return nil }
        var revisions: [String: Int] = [:]
        var rows: [ResetNotice] = []
        // Identical duplicate rows do not increase counts. A current revision
        // supersedes older ones; contradictory rows at the same revision fail
        // closed, preserving the previous trusted snapshot.
        var unique:[String:[String:Any]]=[:]
        for event in events {
            guard let id=event["eventId"] as? String,
                  id.range(of:#"\Areset-[A-Za-z0-9-]{1,100}\z"#,options:.regularExpression) != nil,
                  let revision=event["revision"] as? Int,(1...1000000).contains(revision) else{return nil}
            if let previous=unique[id],let old=previous["revision"] as? Int {
                if revision<old {continue}
                if revision==old {
                    guard NSDictionary(dictionary:previous).isEqual(NSDictionary(dictionary:event)) else{return nil}
                    continue
                }
            }
            unique[id]=event;revisions[id]=revision
        }
        for (id,e) in unique {
            let revision=revisions[id]!
            guard e["verificationStatus"] as? String == "primary_verified",
                  let kind = e["resetType"] as? String, ["automatic_global","banked"].contains(kind),
                  let stage = e["lifecycle"] as? String,
                  let post = e["sourceUrl"] as? String, trustedPost(post),
                  let evidence = e["evidence"] as? [[String: Any]], evidence.count <= 100 else { continue }
            let roles: [String]
            switch stage {
            case "announced", "scheduled": roles = ["announcement", "timing_update"]
            case "rollout", "rolling_out": roles = ["rollout"]
            case "confirmed": roles = ["confirmation"]
            default: continue
            }
            let matching = evidence.compactMap { p -> Date? in
                guard p["tier"] as? String == "primary", p["verificationStatus"] as? String == "primary_verified",
                      p["sourceUrl"] as? String == post,
                      let role = p["role"] as? String, roles.contains(role),
                      let d = date(p["publishedAt"] as? String), d <= now, d <= asOf.addingTimeInterval(300) else { return nil }
                return d
            }
            // Same original trusted URL may appear in several revisions. Use
            // its earliest verified publication field, not discovery/revision/snapshot time.
            guard let published = matching.min() else { continue }
            if stage == "confirmed" {
                guard let confirmed = date(e["confirmedAt"] as? String), abs(confirmed.timeIntervalSince(published)) <= 300 else { continue }
            }
            let expected = date(e["expectedAt"] as? String)
            if roles.contains("announcement"), let expected, expected < now { continue }
            let rawPlans=e["affectedPlans"] as? [String]
            let plans = (rawPlans ?? []).filter {
                ["free","go","plus","pro","team","business","enterprise","edu"].contains($0.lowercased())
            }
            let group=(e["sourceGroupId"] as? String).flatMap{
                $0.range(of:#"\Asource-[0-9]{1,20}\z"#,options:.regularExpression) != nil ? $0:nil
            }
            rows.append(ResetNotice(id:id, revision:revision, kind:kind, stage:stage, post:post, published:published, expected:expected, plans:plans,
                unqualifiedGlobal:kind=="automatic_global" && rawPlans?.isEmpty==true,sourceGroup:group))
        }
        return ResetNoticeFeed(asOf:asOf, records:rows.sorted { ($0.published,$0.id) < ($1.published,$1.id) }, revisions:revisions)
    }
}

struct ResetNoticeState: Codable {
    var baseline: Date?
    var newestSnapshot: Date?
    var revisions: [String:Int] = [:]
    var delivered: [String:Date] = [:]
    // Display history is deliberately separate from delivered notification keys.
    // Optional fields preserve compatibility with existing persisted state.
    var latestForDisplay: ResetNotice?
    var latestSnapshot: Date?
    var lastSuccessfulCheck: Date?
    // Cached independently of the most recent alert. Nil means this version
    // has not successfully queried statistics; empty records means verified
    // empty snapshot, not complete historical coverage.
    var statisticsSnapshot: ResetNoticeStatisticsSnapshot?
    // Quiet hours: leave eligible events pending, revalidate on a later fresh feed.
    mutating func evaluate(_ feed: ResetNoticeFeed, now: Date, mayNotify: Bool) -> [ResetNotice] {
        if let newestSnapshot, feed.asOf < newestSnapshot { return [] }
        newestSnapshot = feed.asOf
        let candidates = feed.records.filter {
            $0.revision >= (revisions[$0.id] ?? 0)
        }
        if !candidates.isEmpty { lastSuccessfulCheck = now }
        // A lower event revision can never resurrect a previous confirmation.
        // Treat an inconsistent revision watermark as a failed statistics
        // refresh, without changing alert processing on the rest of the feed.
        if !feed.revisions.contains(where:{$0.value < (revisions[$0.key] ?? 0)}) {
            statisticsSnapshot=ResetNoticeStatisticsSnapshot(asOf:feed.asOf,records:candidates.filter{$0.stage=="confirmed"})
        }
        if let remembered=latestForDisplay, let revision=feed.revisions[remembered.id],
           revision >= remembered.revision,
           !candidates.contains(where:{$0.id==remembered.id && $0.revision>=revision}) {
            // Explicit replacement/retraction or an expired record invalidates
            // its cache. Mere omission from a partial snapshot does not.
            latestForDisplay=nil;latestSnapshot=nil
        }
        if let candidate=candidates.last,
           latestForDisplay.map({candidate.id==$0.id || candidate.published >= $0.published}) ?? true {
            latestForDisplay=candidate;latestSnapshot=feed.asOf
        }
        let first = baseline == nil
        if first { baseline = now }
        delivered = delivered.filter { now.timeIntervalSince($0.value) < 7 * 86400 }
        var eligible: [ResetNotice] = []
        for record in feed.records {
            guard record.revision >= (revisions[record.id] ?? 0) else { continue }
            if first || record.published <= baseline! { delivered[record.key] = record.published; delivered[record.eventKey] = record.published; continue }
            guard now.timeIntervalSince(record.published) <= 48 * 3600,
                  delivered[record.key] == nil, delivered[record.eventKey] == nil, mayNotify else { continue }
            delivered[record.key] = record.published
            delivered[record.eventKey] = record.published
            eligible.append(record)
        }
        for (id, revision) in feed.revisions { revisions[id] = max(revisions[id] ?? 0, revision) }
        return eligible
    }
}

/// Shared scheduling decisions used by manual and automatic checks. Never use a
/// manual query to circumvent the provider cache or an active failure backoff.
enum ResetNoticePollPolicy {
    static func delay(now:Date,lastAttempt:Date?,failures:Int,manual:Bool)->TimeInterval {
        let delays:[TimeInterval]=[1200,1200,2400,3600,7200]
        let index=min(4,max(0,failures))
        let interval=manual && index==0 ? 300:delays[index]
        guard let lastAttempt else{return 0}
        return max(0,interval-max(0,now.timeIntervalSince(lastAttempt)))
    }
}

enum ResetNoticePresentation {
    /// Only a public pending phase has a countdown. The expected time is not
    /// evidence of completion, even after it has passed.
    static func expectedCountdown(_ notice:ResetNotice,now:Date)->String? {
        guard ["announcement","rollout"].contains(notice.stageGroup),let expected=notice.expected else{return nil}
        let remaining=expected.timeIntervalSince(now)
        guard remaining.isFinite else{return nil}
        guard remaining>0 else{return "等待确认"}
        if remaining<60 {
            guard let seconds=Int(exactly:ceil(remaining)) else{return nil}
            return "还有 \(seconds) 秒"
        }
        guard let minutes=Int(exactly:ceil(remaining/60)) else{return nil}
        let days=minutes/1440,hours=minutes/60%24,rest=minutes%60
        var pieces=[String]()
        if days>0 {pieces.append("\(days) 天")}
        if hours>0 {pieces.append("\(hours) 小时")}
        if rest>0 {pieces.append("\(rest) 分")}
        return "还有 "+pieces.joined(separator:" ")
    }

    static func localDateText(_ date:Date,timeZone:TimeZone = .current)->String {
        let formatter=DateFormatter()
        formatter.locale=Locale(identifier:"en_US_POSIX")
        formatter.calendar=Calendar(identifier:.gregorian)
        formatter.timeZone=timeZone
        formatter.dateFormat="yyyy-MM-dd HH:mm:ss"
        return formatter.string(from:date)
    }
    static func dateText(_ date:Date,timeZone:TimeZone = .current)->String {
        let offset=timeZone.secondsFromGMT(for:date)
        let sign=offset<0 ? "-":"+"
        let minutes=abs(offset)/60
        let zone:String
        if offset==8*3600 && ["Asia/Shanghai","Asia/Chongqing","Asia/Harbin","PRC","Asia/Chungking"].contains(timeZone.identifier) {
            zone="北京时间 (UTC+8)"
        }else{
            zone=String(format:"UTC%@%02d:%02d",sign,minutes/60,minutes%60)
        }
        return localDateText(date,timeZone:timeZone)+" "+zone
    }
}


struct ResetNoticeStatisticsSnapshot:Codable,Equatable {
    let asOf:Date
    // Preserve verified source metadata for provenance, including typed source
    // grouping and revision. The existing feed limits the maximum to 2000.
    let records:[ResetNotice]
    struct Counts:Equatable {
        var global=0,banked=0
        var total:Int {global+banked}
    }
    struct Report:Equatable {
        let year:Int
        let yearCount:Counts
        let recentCount:Counts
        let contributing:[ResetNotice]
    }
    func report(now:Date,calendar:Calendar = .current)->Report? {
        guard now.timeIntervalSince1970.isFinite,records.count<=2000 else{return nil}
        var local=Calendar(identifier:.gregorian);local.timeZone=calendar.timeZone
        let year=local.component(.year,from:now)
        guard let first=local.date(from:DateComponents(year:year,month:1,day:1)),
              let recent=local.date(byAdding:.day,value:-29,to:local.startOfDay(for:now)) else{return nil}
        let eligible=records.filter {
            $0.stage=="confirmed" && ["automatic_global","banked"].contains($0.kind) &&
                ResetNoticeFeed.trustedPost($0.post) && $0.published<=now && $0.published<=asOf.addingTimeInterval(300)
        }
        // Union by typed event ID, original post, or sourceGroupId, including
        // transitive aliases. Different actual events on the same day remain
        // distinct. A source discussing both reset types may identify two
        // typed events; neither is counted as the other.
        var parents=Array(eligible.indices)
        func root(_ index:Int)->Int {
            var i=index
            while parents[i] != i {i=parents[i]}
            return i
        }
        var keys=[String:Int]()
        for (i,record) in eligible.enumerated() {
            var aliases=["event:"+record.id,"post:"+record.post]
            if let group=record.sourceGroup {
                // A source group can include genuinely independent
                // confirmations; group aliases only corroborate an identical
                // original confirmation instant, not merely a shared day.
                aliases.append("group:"+group+"|"+String(record.published.timeIntervalSince1970))
            }
            for alias in aliases {
                let key=record.kind+"|"+alias
                if let previous=keys[key] {parents[root(i)]=root(previous)}
                else{keys[key]=i}
            }
        }
        var representatives=[Int:ResetNotice]()
        for (i,record) in eligible.enumerated() {
            let key=root(i)
            if let old=representatives[key],(old.published,old.id)<=(record.published,record.id) {continue}
            representatives[key]=record
        }
        let canonical=representatives.values.sorted{($0.published,$0.id)<($1.published,$1.id)}
        func count(since date:Date)->Counts {
            var result=Counts()
            for record in canonical where record.published>=date {
                if record.kind=="automatic_global" {result.global+=1}
                else{result.banked+=1}
            }
            return result
        }
        return Report(year:year,yearCount:count(since:first),recentCount:count(since:recent),
                      contributing:canonical.filter{$0.published>=min(first,recent)})
    }
}
