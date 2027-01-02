import Foundation
@main struct IPCheckTests {
    static func main() async throws {
        func data(_ body:String)->Data {Data(body.utf8)}
        let v4=IPCheckParser.parse(data(#"{"ip":"192.0.2.3","location":{"country":"Example","country_code":"US","city":"Test City"},"isp":{"asn":"AS64500","isp":"Example ISP","org":"Example Org"},"risk":{"is_vpn":false,"is_proxy":true,"is_tor":false,"is_mobile":false,"is_datacenter":true,"risk_score":0}}"#))!
        precondition(v4.family=="IPv4" && v4.asn==64500 && v4.networkType=="datacenter")
        precondition(v4.maskedAddress=="•••• (IPv4)" && !String(describing:v4).contains("192.0.2.3"))
        precondition(v4.vpn==false && v4.proxy==true && v4.tor==false && v4.riskScore==0 && v4.bot==nil && v4.abuse==nil)
        let v6=IPCheckParser.parse(data(#"{"ip":"2001:db8::1","isp":{}}"#))!
        precondition(v6.family=="IPv6" && v6.networkType==nil && v6.country==nil && v6.asn==nil && v6.vpn==nil && v6.riskScore==nil)
        for body in [
            #"{"error":"unavailable","ip":"192.0.2.3"}"#,
            #"{"ip":"999.0.0.1"}"#,
            #"{"ip":"https://example.org"}"#,
            #"{"ip":"fe80::1%en0"}"#,
            #"{"ip":" 192.0.2.3"}"#,
            #"{"ip":"127.1"}"#,
            "not json"] { precondition(IPCheckParser.parse(data(body))==nil) }
        let partial=IPCheckParser.parse(data(#"{"ip":"192.0.2.4","location":{"country_code":"bad","city":"evil\u202Etext"},"isp":{"asn":true},"risk":{"is_vpn":1,"is_proxy":"false","is_tor":null,"risk_score":101}}"#))!
        precondition(partial.city==nil && partial.countryCode==nil && partial.asn==nil && partial.networkType==nil && partial.vpn==nil && partial.proxy==nil && partial.tor==nil && partial.riskScore==nil)
        precondition(IPCheckParser.parse(Data(repeating:0,count:32769))==nil)
        let client=IPCheckClient()
        do { _=try await client.check(userConfirmed:false);preconditionFailure("network without consent") }
        catch IPCheckFailure.consentRequired { }
        let cancelled=Task { () throws -> IPCheckResult in
            while !Task.isCancelled { await Task.yield() }
            return try await client.check(userConfirmed:true)
        }
        cancelled.cancel()
        do { _=try await cancelled.value;preconditionFailure("network despite cancellation") }
        catch IPCheckFailure.cancelled { }
        print("IPQuery Swift synthetic parser and consent/cancellation fixtures passed")
    }
}
