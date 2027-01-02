using System.Text;
using System.Text.Json;
using GptAssistant.Core;

internal static class OptionalFixtures
{
    public static async Task CheckIP()
    {
        void Check(bool value){if(!value)throw new Exception("IP check fixture failed");}
        IPCheckResult? Parse(string s)=>IPCheckParser.Parse(Encoding.UTF8.GetBytes(s));
        var v4=Parse("""{"ip":"192.0.2.3","location":{"country":"Example","country_code":"US","city":"Test City"},"isp":{"asn":"AS64500","isp":"Example ISP","org":"Example Org"},"risk":{"is_vpn":false,"is_proxy":true,"is_tor":false,"is_mobile":false,"is_datacenter":true,"risk_score":0}}""")!;
        Check(v4.Family=="IPv4"&&v4.Asn==64500&&v4.NetworkType=="datacenter");
        Check(v4.MaskedAddress=="•••• (IPv4)"&&!v4.ToString().Contains("192.0.2.3"));
        Check(v4.Vpn==false&&v4.Proxy==true&&v4.Tor==false&&v4.RiskScore==0&&v4.Bot is null&&v4.Abuse is null);
        var v6=Parse("""{"ip":"2001:db8::1","isp":{}}""")!;
        Check(v6.Family=="IPv6"&&v6.NetworkType is null&&v6.Country is null&&v6.Asn is null&&v6.Vpn is null&&v6.RiskScore is null);
        foreach(var body in new[]{
         """{"error":"unavailable","ip":"192.0.2.3"}""",
         """{"ip":"999.0.0.1"}""",
         """{"ip":"https://example.org"}""",
         """{"ip":"fe80::1%en0"}""",
         """{"ip":" 192.0.2.3"}""",
         """{"ip":"127.1"}""",
         "not json"})Check(Parse(body)==null);
        var partial=Parse("""{"ip":"192.0.2.4","location":{"country_code":"bad","city":"evil\u202Etext"},"isp":{"asn":true},"risk":{"is_vpn":1,"is_proxy":"false","is_tor":null,"risk_score":101}}""")!;
        Check(partial.City is null&&partial.CountryCode is null&&partial.Asn is null&&partial.NetworkType is null&&partial.Vpn is null&&partial.Proxy is null&&partial.Tor is null&&partial.RiskScore is null);
        Check(IPCheckParser.Parse(new byte[32769])==null);
        var client=new IPCheckClient();
        try{await client.CheckAsync(false,CancellationToken.None);throw new Exception("network without consent");}
        catch(IPCheckException e){Check(e.Failure==IPCheckFailure.ConsentRequired);}
        using var cancelled=new CancellationTokenSource();cancelled.Cancel();
        try{await client.CheckAsync(true,cancelled.Token);throw new Exception("network despite cancellation");}
        catch(IPCheckException e){Check(e.Failure==IPCheckFailure.Cancelled);}
        Check(IPCheckPresentation.Flag(false)=="未匹配" && IPCheckPresentation.Flag(null)=="未知" && IPCheckPresentation.Flag(true)=="匹配");
        Check(IPCheckPresentation.Risk(64)=="64 / 100" && IPCheckPresentation.Risk(0)=="0 / 100" && IPCheckPresentation.Risk(null)=="未知");
        Check(IPCheckPresentation.Network("mobile_datacenter")=="移动 / 数据中心" && IPCheckPresentation.Network(null)=="未知");
        Console.WriteLine("IPQuery C# synthetic parser, provider semantics and local consent/cancel fixtures passed");
    }
    public static void Panel()
    {
        static void Assert(bool ok, string name){ if(!ok)throw new Exception(name); }
        var panel = new IPCheckPanelState();
        var fixture = new IPCheckResult{Address="192.0.2.3",Family="IPv4",CheckedAt=DateTimeOffset.UtcNow};
        Assert(!panel.IsOpen && panel.Result==null && panel.Begin(true)==null,"closed cannot begin");
        panel.Open();
        Assert(panel.IsOpen && panel.Phase==IPPanelPhase.Idle && panel.Begin(false)==null,"opening or refusing cannot begin");
        Assert(panel.Begin(false)==null&&panel.Result==null&&panel.Phase==IPPanelPhase.Idle,"repeated refusal never starts a request");
        var first=panel.Begin(true)!.Value;
        Assert(panel.Phase==IPPanelPhase.Checking && panel.Begin(true)==null,"once per confirmation, no overlap");
        Assert(panel.Complete(first,fixture) && panel.Phase==IPPanelPhase.Ready,"current completion appears");
        Assert(panel.DisplayAddress=="•••• (IPv4)" && panel.AddressForCopy(false)==null,"masked/no implicit copy");
        Assert(panel.Begin(false)==null&&panel.Phase==IPPanelPhase.Ready&&ReferenceEquals(panel.Result,fixture),"prior consent cannot authorize another request");
        panel.ToggleReveal();
        Assert(panel.DisplayAddress==fixture.Address && panel.AddressForCopy(true)==fixture.Address,"explicit reveal/copy");
        var next=panel.Begin(true)!.Value;
        Assert(panel.DisplayAddress==null && panel.Result==null && !panel.IsRevealed,"new check purges old display");
        Assert(!panel.Complete(first,fixture),"stale completion rejected");
        panel.Close();
        Assert(!panel.IsOpen && panel.Result==null && !panel.Complete(next,fixture),"close clears; late response ignored");
        panel.Open();
        var third=panel.Begin(true)!.Value;
        Assert(!panel.Fail(next),"old failure ignored");
        Assert(panel.Fail(third) && panel.Phase==IPPanelPhase.Failed && panel.AddressForCopy(true)==null,"failure no stale copy");
        panel.Close();
        panel.Open();
        var fourth=panel.Begin(true)!.Value;
        Assert(panel.Complete(fourth,fixture),"new check after reopening");
        panel.Close();
        Assert(panel.Result==null && panel.DisplayAddress==null && panel.AddressForCopy(true)==null,"disable/close clears result and fields");
        Console.WriteLine("IP panel synthetic lifecycle passed");
        foreach(var bad in new[]{"0.0.0.0","0.1.2.3","10.1.2.3","100.64.0.1","100.127.255.255","127.0.0.1","169.254.3.4","172.16.0.1","172.31.255.255","192.168.0.1","192.0.0.1","192.0.2.3","192.88.99.1","198.18.0.1","198.19.255.255","198.51.100.3","203.0.113.5","224.0.0.1","255.255.255.255","::","::1","::ffff:8.8.8.8","fe80::1","fc00::1","fd00::1","ff02::1","2001:db8::1","2001::1","2002::1","3fff::1","foo"})
            Assert(!IPPublicAddress.IsPublic(bad), "non-public address rejected");
        foreach(var good in new[]{"1.1.1.1","8.8.8.8","100.63.255.255","100.128.0.0","172.15.0.1","172.32.0.1","2001:4860:4860::8888","2606:4700:4700::1111"})
            Assert(IPPublicAddress.IsPublic(good), "public-address boundary");
        Console.WriteLine("IP public-address synthetic classification passed");
    }
    public static void Notices()
    {
        var now=DateTimeOffset.Parse("2027-01-01T01:12:00Z");
        void Check(bool pass){if(!pass)throw new Exception("assertion failed");}
        byte[] Data(string published,string stage="confirmed",int rev=1,string post="https://x.com/thsottiaux/status/2138805081932001443",string time="2027-01-01T01:12:00Z") =>
         JsonSerializer.SerializeToUtf8Bytes(new {schemaVersion="1.0",dataAsOf=time,events=new []{new {eventId="reset-2027-01-01-c001443",revision=rev,resetType="automatic_global",lifecycle=stage,verificationStatus="primary_verified",sourceUrl=post,confirmedAt=published,evidence=new []{new {role=stage=="confirmed"?"confirmation":"announcement",tier="primary",verificationStatus="primary_verified",sourceUrl=post,publishedAt=published}}}}});
        Check(ResetNoticePollPolicy.CanStart(null,0,now,false));
        Check(!ResetNoticePollPolicy.CanStart(now,0,now.AddMinutes(4),true));
        Check(ResetNoticePollPolicy.CanStart(now,0,now.AddMinutes(5),true));
        Check(!ResetNoticePollPolicy.CanStart(now,0,now.AddMinutes(19),false));
        Check(ResetNoticePollPolicy.CanStart(now,0,now.AddMinutes(20),false));
        Check(!ResetNoticePollPolicy.CanStart(now,4,now.AddMinutes(119),true));
        Check(ResetNoticePollPolicy.CanStart(now,4,now.AddMinutes(120),true));
        Check(!ResetNoticePollPolicy.CanStart(now,0,now.AddSeconds(-1),true));
        byte[] ScopeData(string kind,string? scope)=>Encoding.UTF8.GetBytes(
            "{\"schemaVersion\":\"1.0\",\"dataAsOf\":\"2027-01-01T01:12:00Z\",\"events\":[{\"eventId\":\"reset-scope\",\"revision\":2,"+
            "\"resetType\":"+JsonSerializer.Serialize(kind)+",\"lifecycle\":\"announced\",\"verificationStatus\":\"primary_verified\",\"sourceUrl\":\"https://x.com/thsottiaux/status/3\","+
            "\"evidence\":[{\"tier\":\"primary\",\"role\":\"announcement\",\"verificationStatus\":\"primary_verified\",\"sourceUrl\":\"https://x.com/thsottiaux/status/3\",\"publishedAt\":\"2027-01-01T01:10:00Z\"},{\"tier\":\"primary\",\"role\":\"announcement\",\"verificationStatus\":\"primary_verified\",\"sourceUrl\":\"https://x.com/thsottiaux/status/3\",\"publishedAt\":\"2027-01-01T01:11:00Z\"}]"+
            (scope is null?"":",\"affectedPlans\":"+scope)+"}]}");
        ResetNotice Scope(string kind,string? scope)=>ResetNoticeFeed.Parse(ScopeData(kind,scope),now)!.Records.Single();
        Check(ResetNoticePresentation.Scope(Scope("automatic_global","[]"))=="全员重置（原帖未限定）");
        Check(ResetNoticePresentation.Scope(Scope("banked","[]"))=="范围未说明");
        Check(ResetNoticePresentation.Scope(Scope("automatic_global",null))=="范围未说明");
        Check(ResetNoticePresentation.Scope(Scope("automatic_global","[\"plus\",\"pro\"]"))=="Plus、Pro");
        Check(ResetNoticePresentation.Scope(Scope("automatic_global","[\"mystery\"]"))=="范围未说明");
        Check(ResetNoticePresentation.Scope(Scope("automatic_global","[\"plus\",\"mystery\"]")).Contains("范围未说明"));
        Check(Scope("automatic_global","[]").Published==DateTimeOffset.Parse("2027-01-01T01:10:00Z"));
        var china=TimeZoneInfo.CreateCustomTimeZone("China Standard Time",TimeSpan.FromHours(8),"China","China");
        Check(ResetNoticePresentation.LocalTime(DateTimeOffset.Parse("2027-01-01T01:10:00Z"),china)=="2027-01-01 09:10 (北京时间 UTC+08:00)");
        var other=TimeZoneInfo.CreateCustomTimeZone("Example",TimeSpan.FromMinutes(-210),"Example","Example");
        Check(ResetNoticePresentation.LocalTime(DateTimeOffset.Parse("2027-01-01T01:10:00Z"),other)=="2026-12-31 21:40 (UTC-03:30)");
        var confirm=ResetNoticeFeed.Parse(Data("2027-01-01T01:10:43Z"),now)!;
        Check(confirm.Records.Count==1);
        var s=new ResetNoticeState(); Check(s.Evaluate(confirm,now,true).Count==0);
        var checkedState=new ResetNoticeState();
        checkedState.Evaluate(new ResetNoticeFeed(confirm.AsOf,[],new()),now,false);
        Check(checkedState.LastSuccessfulCheck is null);
        checkedState.Evaluate(confirm,now.AddMinutes(5),false);
        checkedState.Evaluate(confirm,now.AddMinutes(10),false);
        Check(checkedState.LastSuccessfulCheck==now.AddMinutes(10));
        checkedState.Evaluate(new ResetNoticeFeed(confirm.AsOf,[],new()),now.AddMinutes(15),false);
        checkedState.Evaluate(confirm with {AsOf=confirm.AsOf.AddMinutes(-1)},now.AddMinutes(20),false);
        Check(checkedState.LastSuccessfulCheck==now.AddMinutes(10));
        var before=now.AddMinutes(-3); var old=new ResetNoticeState{Baseline=before};
        Check(old.Evaluate(confirm,now,false).Count==0); Check(old.Evaluate(confirm,now,true).Count==1); Check(old.Evaluate(confirm,now,true).Count==0);
        var plan=ResetNoticeFeed.Parse(Data("2027-01-01T01:10:00Z","announced",1,"https://x.com/thsottiaux/status/2138805081932001442"),now)!;
        // A tracker may re-key the same original announcement. A new ID alone
        // is not new evidence; a genuinely distinct original post is.
        var baseline=new ResetNoticeState();
        Check(baseline.Evaluate(plan,now,true).Count==0);
        var later=now.AddMinutes(20);
        var alias=plan.Records.Single() with {Id="reset-alias",Published=later};
        ResetNoticeFeed Single(ResetNotice row)=>new(later,[row],new(){{row.Id,row.Revision}});
        Check(baseline.Evaluate(Single(alias),later,true).Count==0);
        var fresh=alias with {Id="reset-distinct",Post="https://x.com/thsottiaux/status/2138805081932001446"};
        Check(baseline.Evaluate(Single(fresh),later,false).Count==0);
        Check(baseline.Evaluate(Single(fresh),later,false).Count==0);
        Check(baseline.Evaluate(Single(fresh),later,true).Count==1);
        Check(baseline.Evaluate(Single(fresh),later,true).Count==0);
        var phases=new ResetNoticeState{Baseline=before};Check(phases.Evaluate(plan,now,true).Count==1);Check(phases.Evaluate(confirm,now,true).Count==1);
        Check(ResetNoticeFeed.Parse(Data("2027-01-01T01:10:43Z","confirmed",1,"https://x.com.evil/thsottiaux/status/1"),now)!.Records.Count==0);
        Check(ResetNoticeFeed.Parse(Data("2027-01-01T01:10:43Z","confirmed",1,"https://x.com/thsottiaux/status/1","2026-12-31T12:00:00Z"),now)==null);
        Check(ResetNoticeFeed.Parse(Data("2027-01-01T01:20:00Z"),now)!.Records.Count==0);
        Check(ResetNoticeFeed.Parse(Data("2027-01-01T01:10:43Z","possible"),now)!.Records.Count==0);
        var newer=ResetNoticeFeed.Parse(Data("2027-01-01T01:10:43Z","confirmed",3),now)!;
        var lower=ResetNoticeFeed.Parse(Data("2027-01-01T01:10:44Z","announced",2,"https://x.com/thsottiaux/status/2138805081932001445"),now)!;
        var restored=JsonSerializer.Deserialize<ResetNoticeState>(JsonSerializer.Serialize(phases))!;
        Check(restored.Evaluate(confirm,now,true).Count==0 && restored.Evaluate(plan,now,true).Count==0);
        ResetStatistics();
        Console.WriteLine("PASS reset notices: baseline, quiet, stage deduplication, public counts and persisted restart");
        var ordered=new ResetNoticeState{Baseline=before};Check(ordered.Evaluate(newer,now,true).Count==1);Check(ordered.Evaluate(lower,now,true).Count==0);
    }
    private static void ResetStatistics()
    {
        var now=DateTimeOffset.Parse("2027-01-02T03:00:00Z");
        var zone=TimeZoneInfo.CreateCustomTimeZone("China Standard Time",TimeSpan.FromHours(8),"China","China");
        void Check(bool pass,string label){if(!pass)throw new Exception("public reset statistics: "+label);}
        object E(string id,int post,string time,string kind="automatic_global",string stage="confirmed",int revision=1,string? group=null,string role="confirmation",string verify="primary_verified") =>
            new {eventId="reset-"+id,revision,resetType=kind,lifecycle=stage,verificationStatus="primary_verified",
                sourceUrl="https://x.com/thsottiaux/status/"+post,sourceGroupId=group,confirmedAt=time,affectedPlans=Array.Empty<string>(),
                evidence=new[]{new {role,tier="primary",verificationStatus=verify,sourceUrl="https://x.com/thsottiaux/status/"+post,publishedAt=time}}};
        object[] entries=[
            E("year",1,"2026-12-31T17:00:00Z",group:"source-1"),
            E("alias",1,"2026-12-31T17:00:00Z",revision:3,group:"source-1"),
            E("group-alias",13,"2026-12-31T17:00:00Z",revision:2,group:"source-1"),
            E("same-day",2,"2027-01-01T02:00:00Z",group:"source-1"),
            E("banked",3,"2027-01-01T03:00:00Z","banked"),
            E("prior-year",4,"2026-12-31T15:59:59Z"),
            E("30-boundary",5,"2026-12-03T16:00:00Z","banked"),
            E("outside-30",6,"2026-12-03T15:59:59Z"),
            E("future",7,"2027-01-02T03:01:00Z"),
            E("announced",8,"2027-01-02T01:00:00Z",stage:"announced",role:"announcement"),
            E("expired",9,"2027-01-02T01:00:00Z",stage:"expired_unconfirmed"),
            E("retracted",10,"2027-01-02T01:00:00Z",stage:"retracted"),
            E("unverified",11,"2027-01-02T01:00:00Z",verify:"unverified"),
            E("wrong-role",12,"2027-01-02T01:00:00Z",role:"rollout")
        ];
        ResetNoticeFeed Feed(object[] rows)=>ResetNoticeFeed.Parse(JsonSerializer.SerializeToUtf8Bytes(new {
            schemaVersion="1.0",dataAsOf="2027-01-02T03:00:00Z",events=rows}),now)!;
        var feed=Feed(entries);
        var archive=ResetNoticeArchive.Capture(feed,now,new Dictionary<string,int>())!;
        var counts=archive.Summarize(now,zone);
        Check(counts.Year==new ResetNoticeCounts(2,1)&&counts.Last30==new ResetNoticeCounts(3,2),"local year and inclusive 30-day boundaries; duplicate, same-day distinct and both types");
        var west=TimeZoneInfo.CreateCustomTimeZone("West",TimeSpan.FromHours(-5),"West","West");
        Check(archive.Summarize(now,west).Year==new ResetNoticeCounts(0,0),"UTC conversion before local date");
        Check(archive.Records.Count==6&&archive.Records.All(r=>r.Stage=="confirmed"),"exclude unsupported, future, expiry and duplicates");
        var restored=JsonSerializer.Deserialize<ResetNoticeArchive>(JsonSerializer.Serialize(archive))!;
        Check(restored.Valid(now)&&restored.Summarize(now,zone)==counts,"cache round-trip");
        Check(ResetNoticeArchive.Capture(feed,now,new Dictionary<string,int>{{"reset-year",2}}) is null,"lower revision cannot replace statistics");
        var empty=ResetNoticeArchive.Capture(Feed([]),now,new Dictionary<string,int>())!;
        Check(empty.Valid(now)&&empty.Summarize(now,zone).Year.Total==0&&empty.Summarize(now,zone).Last30.Total==0,"successful empty snapshot is zero, no cache means unknown");
        var correction=ResetNoticeArchive.Capture(Feed([E("year",1,"2026-12-31T17:00:00Z",stage:"retracted",revision:2)]),now,new Dictionary<string,int>{{"reset-year",1}})!;
        Check(correction.Summarize(now,zone).Year.Total==0,"later valid correction removes historical count rather than accumulating revisions");
        Check(!((archive with {Records=[archive.Records[0] with {Post="https://evil.invalid"}]}).Valid(now)),"invalid cache rejected");
    }

}
