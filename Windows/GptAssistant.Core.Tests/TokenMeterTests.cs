using System.Text.Json;
using GptAssistant.Core;
internal static class TokenMeterTests
{
    public static void Run(Action<bool,string> check)
    {
        var now=DateTimeOffset.FromUnixTimeSeconds(2_000_000_000);
        var since=now.AddSeconds(-30);
        byte[] Desktop(string source="vscode",string session="s",string outer="outer",string local="local",string? parent=null)
        {
            var lines=new List<string>();
            void Row(string type,object payload,int secs)=>lines.Add(JsonSerializer.Serialize(new{type,timestamp=now.AddSeconds(secs),payload}));
            Row("session_meta",new{source,id="s",session_id=session,originator="Codex Desktop",thread_source="agent_created_thread",parent_thread_id=parent},-6);
            Row("event_msg",new{type="task_started",turn_id="local",root_turn_id="outer"},-5);
            Row("turn_context",new{turn_id=local,root_turn_id=outer,model="m"},-4);
            Row("response_item",new{type="message",role="assistant"},-2);
            var counters=new{input_tokens=80,output_tokens=20,total_tokens=100};
            Row("event_msg",new{type="token_count",info=new{total_token_usage=counters,last_token_usage=counters}},-1);
            Row("event_msg",new{type="task_complete",turn_id="local",root_turn_id="outer"},0);
            return System.Text.Encoding.UTF8.GetBytes(string.Join("\n",lines)+"\n");
        }
        var desktopBook=new TokenBatchBook();
        foreach(var source in new[]{"vscode","root"})
        {
            var update=new SessionParser().ParseCompleteLines(Desktop(source),since,now);
            check(update.Completed&&update.Signals.Count==2&&update.TokenReports!.Any(r=>r.Rate?.TokensPerSecond==10),"Desktop start, rate and completion");
            desktopBook.Apply(update.TokenReports!);
        }
        check(desktopBook.View(now).Total==100,"Desktop mirror counted once");
        check(new SessionParser(false).ParseCompleteLines(Desktop(),since,now).Completed,"Desktop completion without metering");
        foreach(var bytes in new[]{Desktop("unknown"),Desktop(session:"other"),Desktop(parent:"parent"),Desktop("guardian_review"),Desktop(outer:"local"),Desktop(local:"other")})
        {
            var update=new SessionParser().ParseCompleteLines(bytes,since,now);
            check(!update.Completed&&update.TokenReports!.All(r=>r.Tokens==null&&r.Rate==null),"unverified or conflicting Desktop pair");
        }
        using var desktopLog=new MemoryStream(Desktop());
        using var mirrorLog=new MemoryStream(Desktop());
        check(TokenHistory.ReadStreams([desktopLog,mirrorLog],now,default,TimeZoneInfo.Utc).Days[^1].Tokens==100,"Desktop history and mirror");
        var meter=new TokenMeter();
        IReadOnlyList<TokenTask> Feed(string type,string json,int secs)
        {using var doc=JsonDocument.Parse(json);return meter.Process(type,doc.RootElement,now.AddSeconds(secs),since);}
        Feed("session_meta","""{"source":"cli","id":"session-one"}""",-10);
        Feed("event_msg","""{"type":"task_started","turn_id":"1","root_turn_id":"1"}""",-10);
        Feed("turn_context","""{"turn_id":"1","model":"model"}""",-9);
        foreach(var (value,label) in new (long,string)[]{(0,"0"),
            (9999,"9,999"),
            (20000000,"20,000,000（约2千万）"),
            (22584724,"22,584,724（约2.3千万）"),
            (22500000,"22,500,000（约2.3千万）"),
            (22499999,"22,499,999（约2.2千万）"),
            (1790500,"1,790,500（约179.1万）"),
            (9999499,"9,999,499（约999.9万）"),
            (9999500,"9,999,500（约1千万）"),
            (9223372036854775807,"9,223,372,036,854,775,807（约92233720368.5亿）"),
            (10000,"10,000（约1万）"),
            (9999999,"9,999,999（约1千万）"),
            (12229897,"12,229,897（约1.2千万）"),
            (60000000,"60,000,000（约6千万）"),
            (99499999,"99,499,999（约9.9千万）"),
            (99500000,"99,500,000（约1亿）"),
            (99950000,"99,950,000（约1亿）"),
            (120000000,"120,000,000（约1.2亿）"),
            (4540000000,"4,540,000,000（约45.4亿）")})
        {
            check(TokenBatch.Amount(value,false)==label&&TokenBatch.FormatTotal((decimal)value)==label,"exact total and chart rounding");
            if(value>=10000)
                check(new TokenBatch([new TokenTask(Guid.NewGuid(),now,null,now,value,false,null,TokenPhase.Generating)],value,false,null,false).Label.StartsWith(label[(label.IndexOf('约')+1)..^1]+" tok"),"compact and exact agree");
        }
        check(new TokenBatch([new TokenTask(Guid.NewGuid(),now,null,now,4540000000,false,null,TokenPhase.Generating)],4540000000,false,null,false).Label.Contains("45.4亿"),"compact card uses Chinese magnitude");
        var zero=Feed("event_msg","""{"type":"token_count","info":{"total_token_usage":{"input_tokens":0,"output_tokens":0,"total_tokens":0},"last_token_usage":{"input_tokens":0,"output_tokens":0,"total_tokens":0}}}""",-8);
        check(zero.Last().Tokens==0,"task explicit zero");
        Feed("response_item","""{"type":"function_call","name":"shell","call_id":"call"}""",-5);
        Feed("response_item","""{"type":"function_call_output","call_id":"call"}""",-2);
        var events=Feed("event_msg","""{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120,"cached_input_tokens":90,"reasoning_output_tokens":10},"last_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120}}}""",-1);
        check(events.Last().Tokens==120&&!events.Last().Partial,"fresh cumulative token total");
        check(events.Last().Rate?.TokensPerSecond==5,"model interval ends before tool runtime");
        var book=new TokenBatchBook();book.Apply(events);
        var stale=book.View(now).At(now.AddSeconds(30));
        check(stale.Rate is null&&stale.Tasks.All(t=>t.Rate is null)&&stale.Total==120,"independent idle has no stale task speed");
        book.Apply(Feed("event_msg","""{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120},"last_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120}}}""",0));
        check(book.View(now).Total==120,"duplicate cumulative ignored");
        book.Apply(Feed("response_item","""{"type":"function_call","name":"shell","call_id":"a"}""",1));
        check(book.View(now.AddSeconds(1)).Rate is null,"tool stage pauses rate");
        book.Apply(Feed("response_item","""{"type":"function_call","name":"shell","call_id":"b"}""",2));
        book.Apply(Feed("response_item","""{"type":"function_call_output","call_id":"a"}""",3));
        book.Apply(Feed("response_item","""{"type":"function_call_output","call_id":"b"}""",4));
        book.Apply(Feed("event_msg","""{"type":"token_count","info":{"total_token_usage":{"input_tokens":200,"output_tokens":40,"total_tokens":240},"last_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120}}}""",5));
        check(book.View(now.AddSeconds(5)).Total==240&&book.View(now.AddSeconds(5)).Rate is null,"parallel calls count tokens but suppress rate");
        book.Apply(Feed("event_msg","""{"type":"task_complete","turn_id":"1","root_turn_id":"1"}""",6));
        var completed=book.View(now.AddSeconds(6));
        check(completed.CardSpeedLabel=="均* ≈5 tok/s"&&completed.DisplayDetail(new(Speed:true),now).Contains("部分平均：只有有效生成区间"),"card partial coverage");
        check(completed.Total==240&&completed.SpeedLabel=="部分平均 ≈5 tok/s"&&completed.Tasks.Single().Rate is null,"only verified pre-tool output counts once");
        check(completed.At(now.AddSeconds(606)).Rate==5&&completed.At(now.AddSeconds(607)).Tasks.Count==0&&book.View(now.AddSeconds(607)).Rate is null,"600s inclusive retention");
        check(!completed.DisplayDetail(new(Current:true),now).Contains("tok/s")&&completed.DisplayDetail(new(Speed:true),now).Contains("有效生成秒数"),"speed visibility and weighting note");
        Feed("event_msg","""{"type":"task_started","turn_id":"2","root_turn_id":"2"}""",7);
        Feed("turn_context","""{"turn_id":"2","model":"model"}""",7);
        Feed("response_item","""{"type":"message","role":"assistant"}""",9);
        book.Apply(Feed("event_msg","""{"type":"token_count","info":{"total_token_usage":{"input_tokens":250,"output_tokens":50,"total_tokens":300},"last_token_usage":{"input_tokens":50,"output_tokens":10,"total_tokens":60}}}""",10));
        check(book.View(now.AddSeconds(10)).Total==60,"nonoverlap resets batch");
        var resumed=book.View(now.AddSeconds(10));
        check(resumed.ConversationTotal==300&&resumed.Tasks.Single().ConversationTotal==300,"session cumulative distinct from current turn");
        check(resumed.Elapsed(now.AddSeconds(10))==TimeSpan.FromSeconds(3),"duration includes whole observed root turn");
        check(TokenBatch.DurationLabel(TimeSpan.FromSeconds(65))=="1 分 5 秒"&&TokenBatch.DurationLabel(TimeSpan.Zero)=="0 秒"&&TokenBatch.DurationLabel(null)=="未知","duration seconds minutes unknown");
        var sameSession=resumed.Tasks.Single();
        check(resumed.SpeedLabel=="≈5 tok/s","new task has live speed only");
        Feed("response_item","""{"type":"message","role":"assistant"}""",14);
        var nextUsage="""{"type":"token_count","info":{"total_token_usage":{"input_tokens":300,"output_tokens":130},"last_token_usage":{"input_tokens":50,"output_tokens":80,"reasoning_output_tokens":35}}}""";
        book.Apply(Feed("event_msg",nextUsage,15));book.Apply(Feed("event_msg",nextUsage,16));
        check(book.View(now.AddSeconds(16)).SpeedLabel=="≈20 tok/s","last segment while running");
        book.Apply(Feed("event_msg","""{"type":"task_complete","turn_id":"2"}""",17));
        var weighted=book.View(now.AddSeconds(17));
        check(weighted.CardSpeedLabel=="均 ≈15 tok/s"&&weighted.SpeedLabel=="平均 ≈15 tok/s"&&weighted.Label.EndsWith("均 ≈15 /s")&&weighted.Tasks.Single().AverageLabel==weighted.SpeedLabel,"90 output over 6s excludes input and duplicate snapshots");
        var mirror=weighted.Tasks.Single() with {Stamp=now.AddSeconds(18),Generation=default,Partial=true};
        book.Apply([mirror,mirror,sameSession]);
        check(book.View(now.AddSeconds(18)).SpeedLabel=="部分平均 ≈15 tok/s","lifecycle mirror and late live report");
        var other=mirror with {Key=Guid.NewGuid(),Start=now.AddSeconds(8),End=null,Phase=TokenPhase.Paused,Partial=false,Generation=new(90,3)};
        book.Apply([other]);
        var paused=book.View(now.AddSeconds(18));
        check(paused.Rate is null&&!paused.DisplayDetail(new(Speed:true),now).Contains("平均"),"paused member prevents average");
        book.Apply([other with {End=now.AddSeconds(19),Stamp=now.AddSeconds(19),Phase=TokenPhase.Ended}]);
        check(book.View(now.AddSeconds(19)).Rate==20,"parallel weighted 180/9");
        book.Clear();check(book.View(now.AddSeconds(20)).Rate is null,"revoke clears average");
        Feed("event_msg","""{"type":"task_started","turn_id":"3"}""",20);
        Feed("turn_context","""{"turn_id":"3","model":"model"}""",21);
        book.Apply(Feed("event_msg","""{"type":"turn_aborted","turn_id":"3"}""",22));
        check(book.View(now.AddSeconds(22)).SpeedLabel=="— tok/s","cancel without timed output");
        var merged=new TokenBatchBook();merged.Apply([sameSession with {Key=Guid.NewGuid(),ConversationTotal=240,Stamp=now.AddSeconds(9),Start=now.AddSeconds(5),End=now.AddSeconds(8)},sameSession]);
        check(merged.View(now.AddSeconds(10)).ConversationTotal==300,"overlapping session snapshots counted once");
        merged.Apply([sameSession with {Key=Guid.NewGuid(),SessionKey=Guid.NewGuid(),ConversationTotal=50,Start=now.AddSeconds(8)}]);
        var together=merged.View(now.AddSeconds(10));
        check(together.ConversationTotal==350&&together.Elapsed(now.AddSeconds(10))==TimeSpan.FromSeconds(5),"parallel session totals dedup and wall time union");
        check((together with {Tasks=[sameSession with {ReliableEnd=false,End=now.AddSeconds(9)}]}).Elapsed(now.AddSeconds(10)) is null,"inferred end duration unknown");
        var unknown=new TokenMeter();using var start=JsonDocument.Parse("""{"type":"task_started","turn_id":"unknown","root_turn_id":"unknown"}""");
        var unseen=unknown.Process("event_msg",start.RootElement,now,since);
        using var count=JsonDocument.Parse("""{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"output_tokens":100,"total_tokens":1100}}}""");
        check(unseen.Last().Tokens is null && unknown.Process("event_msg",count.RootElement,now.AddSeconds(1),since).All(x=>x.Tokens is null),"unknown initial baseline/source not whole session");
        check(unseen.Last().ConversationTotal is null&&unseen.Last().Elapsed(now) is null,"unclassified session cumulative/duration unknown");
        var truncated=new TokenMeter();using var header=JsonDocument.Parse("""{"source":"cli","id":"mid"}""");
        truncated.ClassifyMetadata(header.RootElement,false);
        truncated.Process("event_msg",start.RootElement,now,since);
        var middle=truncated.Process("event_msg",count.RootElement,now.AddSeconds(1),since).Last();
        check(middle.ConversationTotal==1100&&middle.Tokens is null,"mid-session authoritative cumulative without inventing current turn baseline");
        using var resetCounter=JsonDocument.Parse("""{"type":"token_count","info":{"total_token_usage":{"input_tokens":1,"output_tokens":0,"total_tokens":1}}}""");
        check(truncated.Process("event_msg",resetCounter.RootElement,now.AddSeconds(2),since).Last().ConversationTotal is null,"counter decrease cannot be full conversation");
        check(new TokenDisplayOptions(Duration:true).Collection().Counters==false&&new TokenDisplayOptions(Current:true).Collection()==new TokenDisplayOptions(Speed:true).Collection(),"collection only when needed; amount/speed shared");
        var durationOnly=new TokenMeter(new TokenDisplayOptions(Duration:true));
        durationOnly.ClassifyMetadata(header.RootElement,true);
        durationOnly.Process("event_msg",start.RootElement,now,since);
        check(durationOnly.Process("event_msg",count.RootElement,now.AddSeconds(1),since).Count==0,"duration-only does not collect token counters");
        var ongoing=new TokenMeter();ongoing.ClassifyMetadata(header.RootElement,true);
        check(ongoing.Process("event_msg",start.RootElement,now.AddSeconds(-60),now).Count==0,"old start never published");
        var running=ongoing.Process("event_msg",count.RootElement,now.AddSeconds(1),now).Last();
        check(running.Elapsed(now.AddSeconds(5))==TimeSpan.FromSeconds(65),"safe bounded start reconstruction when joining running task");
        var concurrent=new TokenBatchBook();
        concurrent.Apply(new[]{new TokenTask(Guid.NewGuid(),now,null,now.AddSeconds(4),10,false,new TokenRate(10,now,now.AddSeconds(3)),TokenPhase.Generating),new TokenTask(Guid.NewGuid(),now.AddSeconds(1),null,now.AddSeconds(4),20,false,new TokenRate(20,now.AddSeconds(1),now.AddSeconds(4)),TokenPhase.Generating)});
        check(concurrent.View(now.AddSeconds(4)).Total==30&&concurrent.View(now.AddSeconds(4)).Rate==30,"overlap sums common rate intervals");
        var speedView=concurrent.View(now.AddSeconds(4));
        check(speedView.CardSpeedLabel==speedView.SpeedLabel&&speedView.SpeedLabel=="≈30 tok/s"&&speedView.Label.EndsWith("· ≈30 /s"),"speed unit spacing");
        check(new TokenBatchBook().View(now).SpeedLabel=="— tok/s","unknown speed units");
        check(concurrent.View(now.AddSeconds(60)).Rate is null,"stale aggregate rate expires");
        var delayed=new TokenBatchBook();
        var first=new TokenTask(Guid.NewGuid(),now,null,now.AddSeconds(4),10,false,new TokenRate(10,now,now.AddSeconds(2)),TokenPhase.Generating);
        var second=new TokenTask(Guid.NewGuid(),now.AddSeconds(3),null,now.AddSeconds(4),20,false,new TokenRate(20,now.AddSeconds(3),now.AddSeconds(4)),TokenPhase.Generating);
        delayed.Apply(new[]{first,second});
        check(delayed.View(now.AddSeconds(4)).Rate is null,"non-synchronous rates never summed");
        delayed.Apply(new[]{first with {End=now.AddSeconds(2),Stamp=now.AddSeconds(5),Phase=TokenPhase.Ended}});
        check(delayed.View(now.AddSeconds(6)).Total==20,"late completion splits previously merged batches");
        var overlap=new TokenBatchBook();overlap.Apply(new[]{first,second});
        overlap.Apply(new[]{first with {End=now.AddSeconds(5),Stamp=now.AddSeconds(5),Phase=TokenPhase.Ended}});
        check(overlap.View(now.AddSeconds(6)).Total==30,"overlapping completed task remains in active batch");
        overlap.Clear();check(overlap.View(now).Total is null,"revocation clears batch");
        var child=new TokenMeter();using var meta=JsonDocument.Parse("""{"source":{"subagent":"worker"}}""");
        child.Process("session_meta",meta.RootElement,now,since);
        check(child.Process("event_msg",start.RootElement,now,since).Count==0,"subagent ignored");
        using var invalid=JsonDocument.Parse("""{"input_tokens":10,"output_tokens":5,"total_tokens":100,"cached_input_tokens":11}""");
        check(!TokenUsage.TryRead(invalid.RootElement,out _),"invalid subset/total rejected");
        // Opening the card while a task is already running, without any subsequent
        // filesystem event, must recover its recent root state without replaying actions.
        byte[] ExistingRoot(DateTimeOffset completionCutoff,bool finished=false,string source="cli")
        {
            string Line(string type,string payload,int sec)=>JsonSerializer.Serialize(new {
                timestamp=completionCutoff.AddSeconds(sec).ToString("O"),type,payload=JsonDocument.Parse(payload).RootElement})+"\n";
            string data=Line("session_meta",JsonSerializer.Serialize(new{source,id="existing-session"}),-10)
                +Line("event_msg","""{"type":"task_started","turn_id":"existing","root_turn_id":"existing"}""",-9)
                +Line("turn_context","""{"turn_id":"existing","model":"fixture-model"}""",-8)
                +Line("response_item","""{"type":"message","role":"assistant"}""",-5)
                +Line("event_msg","""{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120},"last_token_usage":{"input_tokens":100,"output_tokens":20,"total_tokens":120}}}""",-4);
            if(finished)data+=Line("event_msg","""{"type":"task_complete","turn_id":"existing"}""",-2);
            return System.Text.Encoding.UTF8.GetBytes(data);
        }
        var existing=new SessionParser(tokenDisplay:TokenDisplayOptions.All);
        var opened=existing.ParseCompleteLines(ExistingRoot(now),now,now);
        var reopenedBook=new TokenBatchBook();reopenedBook.Apply(opened.TokenReports??Array.Empty<TokenTask>());
        var recovered=reopenedBook.View(now).At(now);
        check(opened.Signals.Count==0&&!opened.Completed&&recovered.Total==120&&recovered.ConversationTotal==120&&recovered.Rate is >0&&recovered.Elapsed(now)==TimeSpan.FromSeconds(9),"initial midtask read recovers tokens/rate/elapsed without replaying old actions");
        check(recovered.Tasks.Single().Generation.Incomplete,"mid-turn recovery marks generation coverage");
        check(new SessionParser().ParseCompleteLines(ExistingRoot(now,true),now,now).TokenReports!.Count==0,"completed history not recovered");
        check(new SessionParser().ParseCompleteLines(ExistingRoot(now.AddMinutes(-5)),now,now).TokenReports!.Count==0,"stale unfinished history not recovered");
        check(new SessionParser().ParseCompleteLines(ExistingRoot(now,source:"subagent"),now,now).TokenReports!.Count==0,"subagent recovery rejected");
        check(new SessionParser(measureTokens:false).ParseCompleteLines(ExistingRoot(now),now,now).TokenReports!.Count==0,"disabled metric recovery");
        var durationRecovered=new SessionParser(tokenDisplay:new TokenDisplayOptions(Duration:true)).ParseCompleteLines(ExistingRoot(now),now,now).TokenReports!.Single();
        check(durationRecovered.Tokens is null&&durationRecovered.ConversationTotal is null&&durationRecovered.Rate is null&&durationRecovered.Elapsed(now)==TimeSpan.FromSeconds(9),"duration-only recovery doesn't collect counters");
        // Exercise actual Windows verified handles when run on the native
        // target. On other OSes the reader intentionally fails closed.
        string fixtureRoot=Path.Combine(Path.GetTempPath(),"RemiMate-reconcile-"+Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(fixtureRoot);
        try
        {
            var actualNow=DateTimeOffset.UtcNow;
            var path=Path.Combine(fixtureRoot,"rollout-reconcile.jsonl");
            File.WriteAllBytes(path,ExistingRoot(actualNow));
            using var recentReader=new SessionReader(fixtureRoot,true,true,TokenDisplayOptions.All);
            if(OperatingSystem.IsWindows())
            {
                var restored=recentReader.ReconcileRecent(actualNow,actualNow).Last();
                check(restored.TokenBatch?.Total==120&&restored.Signals.Count==0&&recentReader.HasActiveTokens,"native startup discovery recovers active turn");
                check(recentReader.ReconcileActive(actualNow).Count==0,"native unchanged active stat does not parse");
                string Finish=JsonSerializer.Serialize(new{timestamp=actualNow.AddMilliseconds(5).ToString("O"),type="event_msg",payload=new{type="task_complete",turn_id="existing"}});
                File.AppendAllText(path,Finish);
                check(recentReader.ReconcileActive(actualNow).Count==0,"native split line not consumed");
                check(recentReader.ReconcileActive(actualNow).Count==0,"native unchanged split suffix skipped");
                File.AppendAllText(path,"\n");
                var ended=recentReader.ReconcileActive(actualNow).Last();
                check(ended.Completed&&ended.TokenBatch?.Total==120&&!recentReader.HasActiveTokens,"native missed watcher completion recovered, no duplicate tokens");
                check(recentReader.ReconcileActive(actualNow).Count==0,"native finished turn polling stops");
                recentReader.Revoke();
                check(!recentReader.HasActiveTokens&&recentReader.ReconcileRecent(actualNow,actualNow).Count==0&&recentReader.ReconcileActive(actualNow).Count==0,"native revoke stops fallback reads");
            }
            else check(recentReader.ReconcileRecent(actualNow,actualNow).Count==0&&!recentReader.HasActiveTokens,"non-Windows fallback does not bypass verified handles");
        }
        finally{Directory.Delete(fixtureRoot,true);}
        Console.WriteLine("PASS token current totals, generation interval, duplicate, parallel tools, batch and stale/unknown cases");
    }
}
