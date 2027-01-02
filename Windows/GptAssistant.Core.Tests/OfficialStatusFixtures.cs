using System.Text.Json;
using GptAssistant.Core;

internal static class OfficialStatusFixtures
{
    public static void Run(Action<bool,string> check)
    {
        var now=DateTimeOffset.Parse("2027-01-02T06:00:00Z");
        byte[] Summary(string apiLogin="operational",string chatLogin="operational",string desktop="operational",bool omitDesktop=false,string indicator="none",bool omitComponents=false)
        {
            var components=OfficialStatusCatalog.Components.Where(c=>!omitDesktop||c.Id!=OfficialStatusCatalog.DesktopId).Reverse()
                .Select(c=>new {id=c.Id,name=c.Name,status=c.Id==OfficialStatusCatalog.ApiLoginId?apiLogin:c.Id==OfficialStatusCatalog.ChatLoginId?chatLogin:c.Id==OfficialStatusCatalog.DesktopId?desktop:"operational"}).ToArray();
            return JsonSerializer.SerializeToUtf8Bytes(new {page=new {id=OfficialStatusCatalog.PageId,name="OpenAI",url="https://status.openai.com/",updated_at="2026-12-10T17:49:04Z"},
                status=new {indicator,description="Synthetic"},components=omitComponents?null:components});
        }
        var normal=OfficialStatusParser.Summary(Summary(),now)!;
        check(normal.Overall==OfficialStatusLevel.Operational&&normal.Api.Level==OfficialStatusLevel.Operational&&normal.ChatGPT.Level==OfficialStatusLevel.Operational&&normal.Codex.Level==OfficialStatusLevel.Operational&&normal.Desktop==OfficialStatusLevel.Operational,"official operational groups");
        var degraded=OfficialStatusParser.Summary(Summary(apiLogin:"degraded_performance"),now)!;
        check(degraded.Api.Level==OfficialStatusLevel.Degraded&&degraded.ChatGPT.Level==OfficialStatusLevel.Operational,"stable Login IDs not name/position");
        var desktop=OfficialStatusParser.Summary(Summary(desktop:"major_outage",indicator:"critical"),now)!;
        check(desktop.Codex.Level==OfficialStatusLevel.MajorOutage&&desktop.Desktop==OfficialStatusLevel.MajorOutage&&desktop.ChatGPT.Level==OfficialStatusLevel.Operational,"desktop distinct and Codex group degraded");
        var missing=OfficialStatusParser.Summary(Summary(omitDesktop:true),now)!;
        check(missing.Desktop==OfficialStatusLevel.Unknown&&missing.Codex.Level==OfficialStatusLevel.Unknown,"missing desktop never guessed normal");
        var malformed=OfficialStatusParser.Summary(Summary(omitComponents:true),now);
        check(malformed is null||malformed.Overall==OfficialStatusLevel.Unknown,"missing component array never claims normal");
        var unknown=OfficialStatusParser.Summary(Summary(chatLogin:"future_unknown"),now)!;
        check(unknown.ChatGPT.Level==OfficialStatusLevel.Unknown&&unknown.Api.Level==OfficialStatusLevel.Operational,"unknown component isn't operational");
        check(OfficialStatusParser.Summary("{}",now) is null,"invalid official data rejected");
        var incidents=OfficialStatusParser.Incidents(JsonSerializer.SerializeToUtf8Bytes(new {page=new {id=OfficialStatusCatalog.PageId,url="https://status.openai.com/"},incidents=new[]{
            new {id="incident-1",name="Resolved example",status="resolved",created_at="2027-01-01T01:00:00Z",updated_at="2027-01-02T05:00:00Z",resolved_at=(string?)"2027-01-02T05:00:00Z"},
            new {id="incident-2",name="Investigating example",status="investigating",created_at="2027-01-01T00:00:00Z",updated_at="2027-01-01T01:00:00Z",resolved_at=(string?)null}
        }}),now)!;
        check(incidents.Count==2&&incidents[0].Id=="incident-2"&&incidents[0].Active,"active incident first, original timing retained");
        check(OfficialStatusParser.Incidents("""{"page":{"id":"01JMDK9XYNY6RXSED6SDWW50WY","url":"https://status.openai.com/"}}"""u8.ToArray(),now) is null,"missing incidents unknown not empty");
        var empty=OfficialStatusParser.Incidents("""{"page":{"id":"01JMDK9XYNY6RXSED6SDWW50WY","url":"https://status.openai.com/"},"incidents":[]}"""u8.ToArray(),now);
        check(empty?.Count==0,"explicit valid empty incidents");
        var monitor=new OfficialStatusMonitor();
        check(monitor.Begin(false,now) is null,"default reminder off zero automatic requests");
        var first=monitor.Begin(true,now)!.Value;
        check(monitor.Begin(true,now)==null&&monitor.Complete(first,new(normal,incidents),now).Count==0,"manual always available; no overlapping requests or notifications while disabled");
        check(monitor.Begin(true,now.AddMinutes(4))==null,"manual throttle at least five minutes");
        monitor.SetEnabled(true);
        check(monitor.Begin(false,now.AddSeconds(899))==null,"no automatic request before 15 minutes");
        var retry=new OfficialStatusMonitor();retry.SetEnabled(true);
        var attempt=now;
        foreach(var minutes in new[]{15,20,40,40})
        {
            var ticket=retry.Begin(false,attempt)!.Value;
            retry.Complete(ticket,new(null,null),attempt);
            attempt=attempt.AddMinutes(minutes);
            check(retry.Begin(false,attempt.AddSeconds(-1))==null,"automatic failure backoff");
        }
        check(retry.Begin(false,attempt)!=null,"capped automatic retry due");
        var manual=new OfficialStatusMonitor();
        manual.Complete(manual.Begin(true,now)!.Value,new(normal,incidents),now);
        manual.Complete(manual.Begin(true,now.AddMinutes(5))!.Value,new(null,null),now.AddMinutes(5));
        check(manual.Begin(true,now.AddSeconds(899))==null&&manual.Begin(true,now.AddMinutes(15))!=null,"manual five-minute interval and ten-minute first retry");
        var baseline=monitor.Begin(false,now.AddMinutes(15))!.Value;
        check(monitor.Complete(baseline,new(normal,incidents),now.AddMinutes(15)).Count==0,"first enabled check baseline, no alert");
        var failed=monitor.Begin(false,now.AddMinutes(30))!.Value;
        check(monitor.Complete(failed,new(null,null),now.AddMinutes(30)).Count==0&&!monitor.SummaryFresh(now.AddMinutes(30)),"failure never normal or recovery");
        var fault=monitor.Begin(false,now.AddMinutes(45))!.Value;
        check(monitor.Complete(fault,new(desktop,incidents),now.AddMinutes(45)).Count>0,"real change alerts once");
        var duplicate=monitor.Begin(false,now.AddMinutes(60))!.Value;
        check(monitor.Complete(duplicate,new(desktop,incidents),now.AddMinutes(60)).Count==0,"unchanged fault dedup");
        var recover=monitor.Begin(false,now.AddMinutes(75))!.Value;
        check(monitor.Complete(recover,new(normal,incidents),now.AddMinutes(75)).Any(s=>s.Contains("恢复")),"real recovery announced");
        check(!monitor.SummaryFresh(now.AddMinutes(91)),"expired freshness is unknown");
        var cancel=monitor.Begin(true,now.AddMinutes(85))!.Value;monitor.SetEnabled(false);
        check(monitor.Complete(cancel,new(desktop,incidents),now.AddMinutes(85)).Count==0&&monitor.Summary?.Overall==OfficialStatusLevel.Operational&&monitor.Begin(false,now.AddMinutes(110))==null,"disable cancels stale result, no background requests");
        var incidentWatcher=new OfficialStatusMonitor();incidentWatcher.SetEnabled(true);
        var initial=incidentWatcher.Begin(false,now)!.Value;
        check(incidentWatcher.Complete(initial,new(normal,Array.Empty<OfficialStatusIncident>()),now).Count==0,"incident baseline silent");
        var issue=incidents.Single(i=>i.Active);
        var next=incidentWatcher.Begin(false,now.AddMinutes(15))!.Value;
        check(incidentWatcher.Complete(next,new(normal,new[]{issue}),now.AddMinutes(15)).Count==1,"confirmed new incident alert");
        next=incidentWatcher.Begin(false,now.AddMinutes(30))!.Value;
        check(incidentWatcher.Complete(next,new(normal,new[]{issue}),now.AddMinutes(30)).Count==0,"same incident deduplicated");
        next=incidentWatcher.Begin(false,now.AddMinutes(45))!.Value;
        check(incidentWatcher.Complete(next,new(normal,null),now.AddMinutes(45)).Count==0&&!incidentWatcher.IncidentsFresh(now.AddMinutes(45)),"incidents error not recovery");
        next=incidentWatcher.Begin(false,now.AddMinutes(60))!.Value;
        check(incidentWatcher.Complete(next,new(normal,Array.Empty<OfficialStatusIncident>()),now.AddMinutes(60)).Count==0,"incident disappearance not recovery");
        next=incidentWatcher.Begin(false,now.AddMinutes(75))!.Value;
        check(incidentWatcher.Complete(next,new(normal,new[]{issue with {Status="resolved",Resolved=now.AddMinutes(75)}}),now.AddMinutes(75)).Any(x=>x.Contains("已恢复")),"explicit resolved incident");
        next=incidentWatcher.Begin(false,now.AddMinutes(90))!.Value;
        incidentWatcher.Cancel();
        check(incidentWatcher.Complete(next,new(desktop,incidents),now.AddMinutes(90)).Count==0,"closed-window stale request ignored");
        Console.WriteLine("PASS official status summary, incidents, stable component IDs, manual authorization, notification transitions, freshness and cancellation");
    }
}
