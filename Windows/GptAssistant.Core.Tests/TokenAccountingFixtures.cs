using System.Text;
using GptAssistant.Core;
internal static class TokenAccountingFixtures
{
    private static MemoryStream Log(params string[] lines)=>new(Encoding.UTF8.GetBytes(string.Join("\n",lines)+"\n"));
    private static string Meta(string id,string source="\"cli\"")=>$$$$$"""{"type":"session_meta","payload":{"id":"{{{{{id}}}}}","source":{{{{{source}}}}}}}""";
    private static string Start(string stamp,string turn="t")=>$$$$$"""{"timestamp":"{{{{{stamp}}}}}","type":"event_msg","payload":{"type":"task_started","turn_id":"{{{{{turn}}}}}","root_turn_id":"{{{{{turn}}}}}"}}""";
    private static string Count(string stamp,long input,long output,long cached,long reasoning,long di,long dout,long dc,long dr)=>$$$$$"""{"timestamp":"{{{{{stamp}}}}}","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":{{{{{input}}}}},"output_tokens":{{{{{output}}}}},"cached_input_tokens":{{{{{cached}}}}},"reasoning_output_tokens":{{{{{reasoning}}}}}},"last_token_usage":{"input_tokens":{{{{{di}}}}},"output_tokens":{{{{{dout}}}}},"cached_input_tokens":{{{{{dc}}}}},"reasoning_output_tokens":{{{{{dr}}}}}}}}}""";
    public static void Run(Action<bool,string> check)
    {
        var now=DateTimeOffset.Parse("2027-01-01T01:00:00Z");
        using var root=Log(Meta("a"),Start("2026-12-31T23:50:00Z"),Count("2026-12-31T23:51:00Z",100,20,40,5,100,20,40,5),Count("2027-01-01T00:01:00Z",150,30,60,7,50,10,20,2));
        using var duplicate=Log(Meta("a"),Start("2026-12-31T23:50:00Z"),Count("2026-12-31T23:51:00Z",100,20,40,5,100,20,40,5),Count("2027-01-01T00:01:00Z",150,30,60,7,50,10,20,2));
        using var other=Log(Meta("b"),Start("2027-01-01T00:00:00Z"),Count("2027-01-01T00:02:00Z",20,0,0,0,20,0,0,0));
        using var child=Log(Meta("c","{\"subagent\":{}}"),Start("2027-01-01T00:00:00Z"),Count("2027-01-01T00:02:00Z",9000,0,0,0,9000,0,0,0));
        var account=TokenAccounting.ReadStreams(new[]{root,duplicate,other,child},now,default);
        var day=account.ForRange(DateTimeOffset.Parse("2027-01-01T00:00:00Z"),now);
        check(day.Total==80&&day.Input==70&&day.Output==10&&day.CachedInput==20&&day.ReasoningOutput==2&&day.UncachedInput==50,"accounting canonical deduplicated day components and subset");
        check(account.ForRange(now.AddMinutes(-1),now).Total is null,"no observed record is not zero");
        check(account.ForRange(now.AddDays(-2),now).Total==200,"date boundary and mirrored cumulative identity");
        using var zero=Log(Meta("z"),Start("2027-01-01T00:00:00Z"),Count("2027-01-01T00:00:01Z",0,0,0,0,0,0,0,0));
        var z=TokenAccounting.ReadStreams(new[]{zero},now,default).ForRange(now.AddHours(-1),now);
        check(z.Total==0&&z.CacheRate is null,"observed zero and zero denominator");
        // A real desktop agent-created root can bind a different local turn ID
        // than the outer dispatch. Child scopes or mirrors with conflicting
        // identity must not contaminate the new detail accounting.
        string desktop=Meta("desktop").Replace("\"source\":\"cli\"","\"source\":\"vscode\",\"thread_source\":\"agent_created_thread\",\"originator\":\"Codex Desktop\",\"session_id\":\"desktop\"");
        string deskStart=Start("2027-01-01T00:00:00Z").Replace("\"root_turn_id\":\"t\"","\"root_turn_id\":\"outer\"");
        using var desk=Log(desktop,deskStart,Count("2027-01-01T00:00:01Z",40,10,20,5,40,10,20,5));
        var verified=TokenAccounting.ReadStreams(new[]{desk},now,default);
        check(verified.ForRange(now.AddHours(-1),now).Total==50,"verified desktop local/outer pair");
        using var gap=Log(Meta("gap"),Start("2027-01-01T00:00:00Z"),Count("2027-01-01T00:01:00Z",10,0,0,0,10,0,0,0),
            Count("2027-01-01T00:02:00Z",50,0,0,0,5,0,0,0),Count("2027-01-01T00:03:00Z",55,0,0,0,5,0,0,0));
        var recovered=TokenAccounting.ReadStreams(new[]{gap},now,default).ForRange(now.AddHours(-1),now);
        check(recovered.Total==15&&recovered.Partial,"last mismatch skipped and later exact delta recovered");
        using var uncertain=Log(Meta("uncertain"),Start("2027-01-01T00:00:00Z"),Count("2027-01-01T00:01:00Z",10,5,3,2,10,5,3,2).Replace(",\"cached_input_tokens\":3",""));
        var unknown=TokenAccounting.ReadStreams(new[]{uncertain},now,default).ForRange(now.AddHours(-1),now);
        check(unknown.Total==15&&unknown.CachedInput is null&&unknown.CacheRate is null&&unknown.UncachedInput is null,"missing cached subset is unknown");
        check(account.Details(TokenDetailRange.Today,now,TimeZoneInfo.Utc).Usage.Total==80&&account.Details(TokenDetailRange.Today,now,TimeZoneInfo.Utc).Turns.Count==2,"today selection and two concurrent root turns");
        check(account.Details(TokenDetailRange.Today,DateTimeOffset.Parse("2027-01-01T00:03:00Z"),TimeZoneInfo.Utc).Wall==TimeSpan.FromMinutes(3),"parallel wall duration interval union");
        check(TokenAccounting.LocalRange(now,7,TimeZoneInfo.Utc)==DateTimeOffset.Parse("2026-12-26T00:00:00Z"),"rolling local calendar cross-year includes today");
        using var truncated=Log(Meta("truncated"),Start("2027-01-01T00:00:00Z"),new string('x',1100000),Count("2027-01-01T00:03:00Z",1000,0,0,0,5,0,0,0));
        check(TokenAccounting.ReadStreams(new[]{truncated},now,default).ForRange(now.AddHours(-1),now).Total is null,"truncated log cannot invent root binding");
        // Anonymized numeric-only reference totals from the user's desktop
        // record, expressed as 29 synthetic consistent cumulative snapshots.
        string meta=desktop.Replace("desktop","anon");
        var lines=new List<string>{meta,deskStart};
        long pi=0,po=0,pc=0,pr=0;
        for(int index=1;index<=29;index++)
        {
            long i=1390310L*index/29,o=12960L*index/29,c=1334416L*index/29,r=511L*index/29;
            lines.Add(Count(now.AddMinutes(-30+index).ToString("O"),i,o,c,r,i-pi,o-po,c-pc,r-pr));pi=i;po=o;pc=c;pr=r;
        }
        using var anon=Log(lines.ToArray());using var mirror=Log(lines.ToArray());
        var realNumbers=TokenAccounting.ReadStreams(new[]{anon,mirror},now,default).ForRange(now.AddHours(-1),now);
        check(realNumbers.Total==1403270&&realNumbers.Input==1390310&&realNumbers.Output==12960&&realNumbers.CachedInput==1334416&&realNumbers.ReasoningOutput==511&&realNumbers.UncachedInput==55894,"29 numeric-only reference fixture preserves usage and no mirror doubling");
        check(realNumbers.CacheRate is decimal ratio&&ratio>95&&ratio<97,"cache hit rate is cached input / total input");
        check(account.Details(TokenDetailRange.CurrentTask,now.AddHours(3)).Turns.Count==0,
            "current task must not claim a stale incomplete turn is still running");
        using var complete=Log(Meta("done"),Start("2027-01-01T00:00:00Z"),Count("2027-01-01T00:02:00Z",10,0,0,0,10,0,0,0),
            """{"timestamp":"2027-01-01T00:03:00Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t","root_turn_id":"t"}}""");
        var knownZeroTools=TokenAccounting.ReadStreams(new[]{complete},now,default).Details(TokenDetailRange.Today,now);
        check(knownZeroTools.Tools==0&&knownZeroTools.ToolTime==TimeSpan.Zero,"verified completed task with zero tools has true zero duration");

        const string context="""{"timestamp":"2027-01-01T00:00:01Z","type":"turn_context","payload":{"turn_id":"t","model":"fixture-model"}}""";
        const string assistant="""{"timestamp":"2027-01-01T00:00:03Z","type":"response_item","payload":{"type":"message","role":"assistant"}}""";
        const string completed="""{"timestamp":"2027-01-01T00:01:00Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t","root_turn_id":"t"}}""";
        using var measured=Log(Meta("rate"),Start("2027-01-01T00:00:00Z"),context,assistant,
            Count("2027-01-01T00:00:04Z",100,65,25,0,100,65,25,0),completed);
        using var noTerminal=Log(Meta("partialrate"),Start("2027-01-01T00:00:00Z"),context,assistant,
            Count("2027-01-01T00:00:04Z",100,65,0,0,100,65,0,0),
            Count("2027-01-01T00:00:10Z",120,100,0,0,20,35,0,0),completed);
        var measuredBook=TokenAccounting.ReadStreams(new[]{measured,noTerminal},now,default).Details(TokenDetailRange.Today,now,TimeZoneInfo.Utc);
        var exact=measuredBook.Turns.Single(t=>t.Usage.Total==165);
        var partiallyMeasured=measuredBook.Turns.Single(t=>t.Usage.Total==220);
        check(exact.Rate==32.5&&!exact.RatePartial&&exact.Wall==TimeSpan.FromMinutes(1)&&TokenDetailColumns.Speed(exact.Rate,exact.RatePartial)=="≈32.5","per-turn weighted rate uses known model generation seconds, not total wall time");
        check(partiallyMeasured.Rate==32.5&&partiallyMeasured.RatePartial&&TokenDetailColumns.Speed(partiallyMeasured.Rate,partiallyMeasured.RatePartial)=="≈32.5*","unmeasured positive output marks partial generation rate without inflating speed");
        check(TokenDetailColumns.CacheRate(exact.Usage.CacheRate)=="25%"&&TokenDetailColumns.CacheRate(partiallyMeasured.Usage.CacheRate)=="0%","each turn cache rate and authentic zero");
        check(TokenDetailColumns.CacheRate(z.CacheRate)=="—"&&TokenDetailColumns.CacheRate(unknown.CacheRate)=="—","missing denominator or cache field unknown");
        check(TokenDetailColumns.Speed(null,false)=="—"&&TokenDetailColumns.Speed(double.NaN,false)=="—"&&TokenDetailColumns.Speed(.04,false)=="<0.1"&&TokenDetailColumns.Speed(12,false)=="≈12","speed formatting and unknown boundaries");




    }
}
