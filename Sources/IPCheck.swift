import Foundation
import CoreFoundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// One manually requested IPQuery observation; not Codex's own network path.
/// No Codable conformance, cache, preferences or telemetry. Avoid printing it.
struct IPCheckResult: CustomStringConvertible, CustomDebugStringConvertible {
    let address: String
    let family: String
    let country: String?
    let countryCode: String?
    let region: String?
    let city: String?
    let asn: UInt32?
    let isp: String?
    let organization: String?
    let networkType: String?
    let checkedAt: Date
    // False means not matched by this provider, not proof of absence.
    let vpn: Bool?
    let proxy: Bool?
    let tor: Bool?
    let mobile: Bool?
    let datacenter: Bool?
    let riskScore: Int?
    var bot: Bool? { nil }
    var abuse: Bool? { nil }
    var maskedAddress: String { "•••• (" + family + ")" }
    var description: String { "IPCheckResult(redacted)" }
    var debugDescription: String { description }
}

enum IPCheckParser {
    static let provider = "IPQuery"
    static let website = URL(string:"https://ipquery.io/developers/fields/")!
    static let endpoint = URL(string:"https://api.ipquery.io/?format=json")!
    static let limit = 32 * 1024
    static func text(_ value: Any?, max: Int=160) -> String? {
        guard let s=value as? String, !s.isEmpty, s.utf8.count <= max,
              !s.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0) || CharacterSet.illegalCharacters.contains($0) ||
                ($0.value >= 0x202A && $0.value <= 0x202E) || ($0.value >= 0x2066 && $0.value <= 0x2069)}) else { return nil }
        let trimmed=s.trimmingCharacters(in:.whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
    private static func exactBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
    static func parse(_ data: Data, now: Date = Date()) -> IPCheckResult? {
        guard data.count<=limit,
              let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              root["error"] == nil,
              let rawAddress=root["ip"] as? String, let address=text(rawAddress,max:64), address==rawAddress else { return nil }
        let family: String
        if validAddress(address,family:"IPv4") { family="IPv4" }
        else if validAddress(address,family:"IPv6") { family="IPv6" }
        else { return nil }
        let connection=root["isp"] as? [String:Any] ?? [:]
        let location=root["location"] as? [String:Any] ?? [:]
        let risk=root["risk"] as? [String:Any] ?? [:]
        let asn=text(connection["asn"],max:12).flatMap { value -> UInt32? in
            guard value.range(of:#"\AAS[0-9]{1,10}\z"#,options:.regularExpression) != nil,
                  let number=UInt32(value.dropFirst(2)),number>0 else { return nil }
            return number
        }
        let code=text(location["country_code"],max:2).flatMap { value in
            value.range(of:#"\A[A-Z]{2}\z"#,options:.regularExpression) == nil ? nil : value
        }
        let mobile=exactBool(risk["is_mobile"]), datacenter=exactBool(risk["is_datacenter"])
        let network: String?
        switch (mobile,datacenter) {
        case (.some(true),.some(true)): network="mobile_datacenter"
        case (.some(true),_): network="mobile"
        case (_,.some(true)): network="datacenter"
        default: network=nil
        }
        var score:Int?
        if let n=risk["risk_score"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
           n.doubleValue>=0,n.doubleValue<=100,n.doubleValue.rounded(.towardZero)==n.doubleValue {
            score=Int(n.doubleValue)
        }
        return IPCheckResult(address:address,family:family,country:text(location["country"]),countryCode:code,
                             region:text(location["state"]),city:text(location["city"]),asn:asn,isp:text(connection["isp"]),
                             organization:text(connection["org"]),networkType:network,checkedAt:now,
                             vpn:exactBool(risk["is_vpn"]),proxy:exactBool(risk["is_proxy"]),tor:exactBool(risk["is_tor"]),
                             mobile:mobile,datacenter:datacenter,riskScore:score)
    }
    static func validAddress(_ s: String, family:String) -> Bool {
        guard s.utf8.count<=64, !s.contains("%"), !s.contains("["),
              s.unicodeScalars.allSatisfy({$0.isASCII && ("0123456789abcdefABCDEF:.".unicodeScalars.contains($0))}) else {return false}
        if family=="IPv4" {
            var destination=in_addr()
            return s.withCString { inet_pton(AF_INET,$0,&destination) == 1 }
        } else if family=="IPv6" {
            var destination=in6_addr()
            return s.withCString { inet_pton(AF_INET6,$0,&destination) == 1 }
        }
        return false
    }
}

/// Local presentation only. Never convert a provider risk score into another
/// site's trust score or infer that a lookup's negative match proves absence.
enum IPCheckDisplay {
    static let unsupported="未提供"
    static let riskExplanation="IPQuery 风险指标越高表示该来源评估风险越高；它与其他网站的可信度（TRUST SCORE）不是同一指标。该分数取威胁证据与匿名性背景中较高的策略分，非账号风险或封禁概率；低分也不证明安全。位置为估计。"
    static func network(_ value:String?)->String {
        switch value {
        case "datacenter":return "数据中心"
        case "mobile":return "移动网络"
        case "mobile_datacenter":return "移动网络 / 数据中心（来源同时匹配）"
        default:return "未知（未分类）"
        }
    }
    static func match(_ value:Bool?)->String {
        value.map{$0 ? "已匹配":"未匹配（不代表不存在）"} ?? "未知"
    }
    static func risk(_ score:Int?)->String {
        guard let score,(0...100).contains(score) else{return "未知"}
        return "\(score) / 100"
    }
}
