using System.Globalization;
using System.Text;
using System.Text.Json;

namespace GptAssistant.Core;

public sealed record SessionUpdate(IReadOnlyList<MotionSignal> Signals,QuotaSnapshot? Quota,bool Completed,IReadOnlyList<TokenTask>? TokenReports=null,TokenBatch? TokenBatch=null)
{
    public static SessionUpdate Empty {get;}=new(Array.Empty<MotionSignal>(),null,false);
}

/// <summary>Parse bounded, complete JSONL records. Only lifecycle ids and quota metadata are retained.</summary>
public sealed class SessionParser
{
    public const int MaxLineBytes=64*1024;
    public const int MaxReadBytes=1024*1024;
    private string? turn;
    private readonly HashSet<string> pending=new(StringComparer.Ordinal);
    private bool pendingOverflow;
    private const string ReplyMarker="<send_user_message_question_reply>";
    private TokenMeter meter;
    private readonly TokenDisplayOptions? tokenDisplay;
    private readonly bool measureTokens;
    public SessionParser(bool measureTokens=true,TokenDisplayOptions? tokenDisplay=null){this.measureTokens=measureTokens;this.tokenDisplay=tokenDisplay;meter=new(tokenDisplay);}
    internal bool HasActiveTokens=>measureTokens&&meter.Active;
    public IReadOnlyList<TokenTask> RetireTokens(DateTimeOffset now)=>meter.Retire(now);
    public void ClassifySource(JsonElement source)=>meter.ClassifySource(source,false);
    public void ClassifyMetadata(JsonElement payload)=>meter.ClassifyMetadata(payload,false);
    private void ResetMotion(){turn=null;pending.Clear();pendingOverflow=false;}
    public void Reset(){ResetMotion();meter=new(tokenDisplay);}

    private MotionSignal? Ask(string id,string key)
    {
        bool first=pending.Count==0&&!pendingOverflow;
        if(pending.Count>=128&&!pending.Contains(key)){pendingOverflow=true;return null;}
        pending.Add(key);
        return first?new(MotionSignalKind.Wait,id):null;
    }
    private MotionSignal? Resolve(string id,string key)
    {
        return pending.Remove(key)&&pending.Count==0&&!pendingOverflow?new(MotionSignalKind.Resume,id):null;
    }
    private static string? Id(JsonElement obj,string name)=>QuotaJson.Text(obj,name,256);
    private static bool TopLevelTurn(JsonElement p,string id)
    {
        var v=QuotaJson.Get(p,"root_turn_id");
        return v.ValueKind is JsonValueKind.Undefined or JsonValueKind.Null || (v.ValueKind==JsonValueKind.String&&v.GetString()==id);
    }
    private static DateTimeOffset? Stamp(JsonElement root)
    {
        var text=QuotaJson.Text(root,"timestamp",64);
        if(text is null||!DateTimeOffset.TryParse(text,CultureInfo.InvariantCulture,DateTimeStyles.AssumeUniversal,out var timestamp))return null;
        return timestamp;
    }
    private static bool IsActualError(JsonElement p)=>QuotaJson.Get(p,"error").ValueKind is not (JsonValueKind.Undefined or JsonValueKind.Null);

    public SessionUpdate ParseLine(ReadOnlyMemory<byte> line,DateTimeOffset since,DateTimeOffset now)
    {
        if(line.Length==0||line.Length>=MaxLineBytes)return SessionUpdate.Empty with {TokenReports=measureTokens?meter.Invalidate(now):null};
        try
        {
            using var doc=JsonDocument.Parse(line,new JsonDocumentOptions{MaxDepth=48});
            var root=doc.RootElement;
            var timestamp=Stamp(root);
            if(timestamp is null||timestamp>now+TimeSpan.FromSeconds(5))return SessionUpdate.Empty with {TokenReports=measureTokens?meter.Invalidate(now):null};
            var type=QuotaJson.Text(root,"type");
            var p=QuotaJson.Get(root,"payload");
            if(p.ValueKind!=JsonValueKind.Object)return SessionUpdate.Empty;
            var reports=measureTokens?meter.Process(type,p,timestamp.Value,since):null;
            if(timestamp<since)return SessionUpdate.Empty with {TokenReports=reports};
            var kind=QuotaJson.Text(p,"type");
            MotionSignal? signal=null;
            QuotaSnapshot? quota=null;
            bool completed=false;
            if(type=="event_msg")
            {
                var id=Id(p,"turn_id");
                if(id is not null&&!TopLevelTurn(p,id))return SessionUpdate.Empty with {TokenReports=reports};
                if(!string.IsNullOrEmpty(id))
                {
                    switch(kind)
                    {
                        case "task_started":turn=id;pending.Clear();pendingOverflow=false;signal=new(MotionSignalKind.Start,id);break;
                        case "task_complete":
                        case "turn_aborted":
                            if(turn==id)ResetMotion();
                            completed=kind=="task_complete";
                            signal=new(completed?(IsActualError(p)?MotionSignalKind.Fail:MotionSignalKind.Complete):MotionSignalKind.Cancel,id);break;
                    }
                }
                if(kind=="token_count")
                {
                    var limits=QuotaJson.Bucket(QuotaJson.Get(p,"rate_limits"),now,false);
                    if(limits is not null)quota=new(timestamp.Value,limits);
                }
                if(signal is null&&turn is string current&&(id is null||id==current))
                {
                    string key="sync:"+(Id(p,"call_id")??"event");
                    if(kind is "exec_approval_request" or "apply_patch_approval_request" or "request_user_input" or "request_permissions")signal=Ask(current,key);
                    else if(kind is "approval_response" or "request_resolved")signal=Resolve(current,key);
                }
            }
            else if(type=="response_item"&&turn is string current)
            {
                var call=Id(p,"call_id")??"event";
                var name=QuotaJson.Text(p,"name");
                if(kind=="function_call"&&name is "request_user_input_async" or "request_user_input" or "request_permissions")
                    signal=Ask(current,(name.EndsWith("_async",StringComparison.Ordinal)?"async:":"sync:")+call);
                else if(kind=="function_call_output"&&Id(p,"call_id") is string completedCall)
                    signal=Resolve(current,"sync:"+completedCall);
                // Async acknowledgement is not a reply. Never keep message contents.
                else if(kind=="message"&&QuotaJson.Text(p,"role")=="user"&&line.Span.IndexOf(Encoding.UTF8.GetBytes(ReplyMarker))>=0)
                {
                    var questions=pending.Where(x=>x.StartsWith("async:",StringComparison.Ordinal)).ToArray();
                    string? match=questions.Length==1?questions[0]:null;
                    if(match is null&&questions.Length>1)
                    {
                        // Decode no message body; check call ID marker only within this bounded record.
                        foreach(var q in questions)
                            if(line.Span.IndexOf(Encoding.UTF8.GetBytes(q[6..]))>=0) {if(match is not null){match=null;break;}match=q;}
                    }
                    if(match is not null)signal=Resolve(current,match);
                }
            }
            return new(signal is null?Array.Empty<MotionSignal>():new[]{signal},quota,completed,reports);
        }
        catch(JsonException){return SessionUpdate.Empty with {TokenReports=measureTokens?meter.Invalidate(now):null};}
    }

    /// <summary>Only records terminated by a newline are processed; caller handles partial prefix/suffix.</summary>
    public SessionUpdate ParseCompleteLines(ReadOnlyMemory<byte> batch,DateTimeOffset since,DateTimeOffset now)
    {
        if(batch.Length>MaxReadBytes)return SessionUpdate.Empty;
        var signals=new List<MotionSignal>();
        var tokenReports=new List<TokenTask>();
        QuotaSnapshot? newest=null;
        bool completed=false;
        int pos=0;
        while(pos<batch.Length)
        {
            int offset=batch.Span[pos..].IndexOf((byte)10);
            if(offset<0)break;
            var update=ParseLine(batch.Slice(pos,offset),since,now);
            if(update.Signals.Count>0&&signals.Count<4096)signals.AddRange(update.Signals);
            if(update.Quota is {} quota && (newest is null||quota.Timestamp>newest.Timestamp))newest=quota;
            completed|=update.Completed;
            if(update.TokenReports is {} reports)tokenReports.AddRange(reports);
            pos+=offset+1;
        }
        if(measureTokens)tokenReports.AddRange(meter.RecoverActive(now));
        return new(signals,newest,completed,tokenReports);
    }
}
