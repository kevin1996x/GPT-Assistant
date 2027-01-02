using System;
using System.IO;
using System.Linq;
using System.Text;
using GptAssistant.Core;

internal static class TokenHistoryFixtures
{
    private static MemoryStream Log(params string[] rows)=>new(Encoding.UTF8.GetBytes(string.Join("\n",rows)+"\n"));
    private static string Meta(string id,string source="\"cli\"")=>$$$$$"""{"type":"session_meta","payload":{"id":"{{{{{id}}}}}","source":{{{{{source}}}}}}}""";
    private static string Start(string time)=>$$$$$"""{"timestamp":"{{{{{time}}}}}","type":"event_msg","payload":{"type":"task_started","turn_id":"root","root_turn_id":"root"}}""";
    private static string Count(string time,long total,long last)=>$$$$$"""{"timestamp":"{{{{{time}}}}}","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":{{{{{total}}}}},"output_tokens":0,"total_tokens":{{{{{total}}}}}},"last_token_usage":{"input_tokens":{{{{{last}}}}},"output_tokens":0,"total_tokens":{{{{{last}}}}}}}}}""";
    public static void Run(Action<bool,string> check)
    {
        var zone=TimeZoneInfo.CreateCustomTimeZone("fixture-UTC+2",TimeSpan.FromHours(2),"fixture","fixture");
        var now=DateTimeOffset.Parse("2026-12-31T23:00:00Z"); // Jan 1 locally
        using var zero=Log(Meta("zero"),Start("2026-12-31T22:01:00Z"),Count("2026-12-31T22:02:00Z",0,0));
        var exact=TokenHistory.ReadStreams(new[]{zero},now,default,zone);
        check(exact.Days[^1].Tokens==0&&exact.Days[^2].Tokens is null,"explicit zero versus no observation");
        using var root=Log(Meta("root"),Start("2026-12-31T21:40:00Z"),
            Count("2026-12-31T21:50:00Z",100,100),Count("2026-12-31T21:51:00Z",100,100),
            Count("2026-12-31T22:10:00Z",140,40),
            Count("2026-12-31T22:11:00Z",20,20),Count("2026-12-31T22:12:00Z",30,10),
            Count("2027-01-02T22:12:00Z",2000,1970),Count("2026-12-31T22:13:00Z",40,10));
        using var sub=Log(Meta("sub","{\"subagent\":{}}"),Start("2026-12-31T22:01:00Z"),Count("2026-12-31T22:02:00Z",900,900));
        using var dup=Log(Meta("root"),Start("2026-12-31T21:40:00Z"),Count("2026-12-31T21:50:00Z",100,100));
        using var unknown=Log(Meta("partial"),Count("2026-12-31T22:02:00Z",1000,50),Count("2026-12-31T22:03:00Z",1020,20));
        using var inconsistent=Log(Meta("bad"),Start("2026-12-31T21:40:00Z"),Count("2026-12-31T21:41:00Z",10,10),Count("2026-12-31T22:10:00Z",40,10));
        var history=TokenHistory.ReadStreams(new[]{root,sub,dup,unknown,inconsistent},now,default,zone);
        check(history.Days.Count==90&&history.Days.Last().Day==new DateOnly(2027,1,1),"history 90 local days");
        check(history.Days[^2].Tokens==110,"fresh validated baseline; unchanged repeat and duplicated session omitted");
        check(history.Days[^1].Tokens==70,"cross-day delta; reset, future and inconsistent snapshots excluded; unknown initial baseline");
        check(history.Days[^3].Tokens is null,"absent history is unknown not zero");
        check(history.Days.Take(88).All(day=>day.Tokens is null),"unknown days remain null");
        var weekly=TokenChartModel.Buckets(history.Days,7,true);
        check(weekly.Count==2&&weekly[0].Start==new DateOnly(2026,12,26)&&weekly[0].End==new DateOnly(2026,12,27)&&weekly[0].Total is null,
            "partial first week and unknown total");
        check(weekly[1].Start==new DateOnly(2026,12,28)&&weekly[1].End==new DateOnly(2027,1,1)&&weekly[1].KnownDays==2&&weekly[1].Total==180,
            "Monday weekly bucket跨年 and known-only total");
        check(TokenChartModel.Buckets(history.Days,90,false).Count==90&&TokenChartModel.Buckets(history.Days,30,false).Count==30,
            "90 and 30 day ranges");
        var zeroBuckets=TokenChartModel.Buckets(exact.Days,7,true);
        check(zeroBuckets.Last().Total==0&&zeroBuckets.Last().KnownDays==1,"observed zero week");
        var points=TokenChartModel.Buckets(new[]{new TokenHistoryDay(new DateOnly(2027,1,1),3),new TokenHistoryDay(new DateOnly(2027,1,2),null),
            new TokenHistoryDay(new DateOnly(2027,1,3),0),new TokenHistoryDay(new DateOnly(2027,1,4),2)},7,false);
        check(TokenChartModel.Segments(points).SequenceEqual(new[]{(2,3)}),"unknown breaks line, known zero remains a point");
        var options=new TokenChartOptions(90,true,"combined");
        check(options.Normalize()==options&&new TokenChartOptions(8,true,"invalid").Normalize()==new TokenChartOptions(7,true,"bar"),"display preferences validation");
        var rule=TimeZoneInfo.AdjustmentRule.CreateAdjustmentRule(new DateTime(2026,1,1),new DateTime(2026,12,31),
            TimeSpan.FromHours(1),TimeZoneInfo.TransitionTime.CreateFloatingDateRule(new DateTime(1,1,1,2,0,0),3,2,DayOfWeek.Sunday),
            TimeZoneInfo.TransitionTime.CreateFloatingDateRule(new DateTime(1,1,1,2,0,0),11,1,DayOfWeek.Sunday));
        var dst=TimeZoneInfo.CreateCustomTimeZone("fixture-DST",TimeSpan.FromHours(-5),"fixture","standard","daylight",new[]{rule});
        using var spring=Log(Meta("spring"),Start("2026-03-09T03:15:00Z"),
            Count("2026-03-09T03:30:00Z",30,30),Count("2026-03-09T04:05:00Z",55,25));
        var springHistory=TokenHistory.ReadStreams(new[]{spring},DateTimeOffset.Parse("2026-03-09T05:00:00Z"),default,dst);
        check(springHistory.Days[^2].Day==new DateOnly(2026,3,8)&&springHistory.Days[^2].Tokens==30&&springHistory.Days[^1].Tokens==25,
            "local calendar day respects daylight offset");

        // A huge non-usage record is not retained or decoded. The following last
        // counters can still prove the exact cumulative increase.
        string huge="{\"type\":\"response_item\",\"payload\":\""+new string('x',70000)+"\"}";
        using var gap=Log(Meta("gap"),Start("2026-12-31T21:40:00Z"),Count("2026-12-31T21:41:00Z",20,20),
            huge,Count("2026-12-31T22:15:00Z",50,30));
        var gapHistory=TokenHistory.ReadStreams(new[]{gap},now,default,zone);
        check(gapHistory.Days[^2].Tokens==20&&gapHistory.Days[^1].Tokens==30,"oversized unrelated line skipped; matching last proves post-gap delta");
        using var tail=Log(Meta("tail"),Start("2026-12-31T21:40:00Z"),new string('x',1100000),
            Count("2026-12-31T22:20:00Z",9000,50),Count("2026-12-31T22:21:00Z",9030,30));
        var tailHistory=TokenHistory.ReadStreams(new[]{tail},now,default,zone);
        check(tailHistory.Days[^1].Tokens==30,"truncated tail ignores unknown prior total");

        using var cancelled=Log(Meta("cancel"),Start("2026-12-31T22:01:00Z"),Count("2026-12-31T22:02:00Z",500,500));
        using var cancellation=new CancellationTokenSource();cancellation.Cancel();
        bool threw=false;try{_=TokenHistory.ReadStreams(new[]{cancelled},now,cancellation.Token,zone);}
        catch(OperationCanceledException){threw=true;}
        check(threw,"history cancellation stops scanning");
    }
}
