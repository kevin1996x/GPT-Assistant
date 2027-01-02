using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace GptAssistant.Core;

/// One user-requested observation from IPQuery. Not Codex's own network path.
/// Deliberately not a record, no persistence or telemetry; ToString redacts.
public sealed class IPCheckResult
{
    public required string Address {get; init;}
    public required string Family {get; init;}
    public string? Country {get; init;}
    public string? CountryCode {get; init;}
    public string? Region {get; init;}
    public string? City {get; init;}
    public uint? Asn {get; init;}
    public string? Isp {get; init;}
    public string? Organization {get; init;}
    public string? NetworkType {get; init;}
    public DateTimeOffset CheckedAt {get; init;}
    public bool? Vpn {get; init;}
    public bool? Proxy {get; init;}
    public bool? Tor {get; init;}
    public bool? Mobile {get; init;}
    public bool? Datacenter {get; init;}
    public int? RiskScore {get; init;}
    public bool? Bot => null;
    public bool? Abuse => null;
    public string MaskedAddress => $"•••• ({Family})";
    public override string ToString() => "IPCheckResult(redacted)";
}

public static class IPCheckParser
{
    public const string Provider="IPQuery";
    public static readonly Uri Website=new("https://ipquery.io/developers/fields/");
    public static readonly Uri Endpoint=new("https://api.ipquery.io/?format=json");
    public const int Limit=32*1024;
    static bool? Bool(JsonElement v) => v.ValueKind switch { JsonValueKind.True=>true,JsonValueKind.False=>false,_=>null };
    static JsonElement Get(JsonElement e,string key) => e.ValueKind==JsonValueKind.Object && e.TryGetProperty(key,out var v) ? v:default;
    static string? Text(JsonElement v,int max=160)
    {
        if(v.ValueKind!=JsonValueKind.String) return null;
        var s=v.GetString()!;
        if(s.Length==0 || Encoding.UTF8.GetByteCount(s)>max ||
            s.Any(c=>char.IsControl(c) || (c>=0x202A && c<=0x202E) || (c>=0x2066 && c<=0x2069))) return null;
        s=s.Trim(); return s.Length>0?s:null;
    }
    public static IPCheckResult? Parse(byte[] data,DateTimeOffset? now=null)
    {
        if(data.Length>Limit)return null;
        try
        {
            using var doc=JsonDocument.Parse(data,new JsonDocumentOptions{MaxDepth=16});
            var root=doc.RootElement;var addr=Get(root,"ip");var ip=Text(addr,64);
            if(Get(root,"error").ValueKind!=JsonValueKind.Undefined || ip is null || addr.GetString()!=ip) return null;
            string family=ValidAddress(ip,"IPv4")?"IPv4":ValidAddress(ip,"IPv6")?"IPv6":"";
            if(family.Length==0)return null;
            var connection=Get(root,"isp");var location=Get(root,"location");var risk=Get(root,"risk");
            var number=Text(Get(connection,"asn"),12);
            uint? asn=number is not null && Regex.IsMatch(number,@"\AAS[0-9]{1,10}\z") &&
                uint.TryParse(number.AsSpan(2),out uint n) && n>0?n:null;
            var code=Text(Get(location,"country_code"),2);
            if(code is not null && !Regex.IsMatch(code,@"\A[A-Z]{2}\z"))code=null;
            bool? mobile=Bool(Get(risk,"is_mobile")), datacenter=Bool(Get(risk,"is_datacenter"));
            var network=(mobile,datacenter) switch {(true,true)=>"mobile_datacenter",(true,_)=>"mobile",(_,true)=>"datacenter",_=>null};
            var score=Get(risk,"risk_score");
            int? value=score.ValueKind==JsonValueKind.Number && score.TryGetInt32(out int integer) && integer>=0 && integer<=100 ? integer:null;
            return new IPCheckResult { Address=ip,Family=family,Country=Text(Get(location,"country")),CountryCode=code,
                Region=Text(Get(location,"state")),City=Text(Get(location,"city")),Asn=asn,Isp=Text(Get(connection,"isp")),
                Organization=Text(Get(connection,"org")),NetworkType=network,CheckedAt=now??DateTimeOffset.UtcNow,
                Vpn=Bool(Get(risk,"is_vpn")),Proxy=Bool(Get(risk,"is_proxy")),Tor=Bool(Get(risk,"is_tor")),
                Mobile=mobile,Datacenter=datacenter,RiskScore=value };
        }
        catch(JsonException){return null;} catch(InvalidOperationException){return null;}
    }
    public static bool ValidAddress(string s,string family)
    {
        if(s.Length>64 || !Regex.IsMatch(s,@"\A[0-9a-fA-F:.]+\z"))return false;
        if(family=="IPv4")
        {
            var octets=s.Split('.');
            if(octets.Length!=4 || octets.Any(x=>!Regex.IsMatch(x,@"\A(?:0|[1-9][0-9]{0,2})\z") || !byte.TryParse(x,out _)))return false;
            return IPAddress.TryParse(s,out var a) && a.AddressFamily==AddressFamily.InterNetwork;
        }
        if(family=="IPv6")return IPAddress.TryParse(s,out var v6) && v6.AddressFamily==AddressFamily.InterNetworkV6;
        return false;
    }
}

/// Provider-specific presentation. No derived trust, account safety or region claims.
public static class IPCheckPresentation
{
    public static string Flag(bool? value)=>value is true?"匹配":value is false?"未匹配":"未知";
    public static string Risk(int? value)=>value is >=0 and <=100?$"{value} / 100":"未知";
    public static string Network(string? value)=>value switch
    {
        "mobile"=>"移动网络", "datacenter"=>"数据中心", "mobile_datacenter"=>"移动 / 数据中心", _=>"未知"
    };
}
