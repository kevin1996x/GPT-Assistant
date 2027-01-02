using System.Globalization;
using System.Text.Json;

namespace GptAssistant.Core;

public sealed record QuotaWindow(double UsedPercent,int WindowMinutes,DateTimeOffset? ResetsAt)
{
    public bool WindowDurationVerified { get; init; }
    public bool IsValid(DateTimeOffset now) => double.IsFinite(UsedPercent) && UsedPercent>=0 && UsedPercent<=100 && WindowMinutes>0 && (ResetsAt is null || ResetsAt>now);
    public bool IsEstimated(DateTimeOffset now) => double.IsFinite(UsedPercent) && UsedPercent>=0 && UsedPercent<=100 && ResetsAt is not null && ResetsAt<=now;
    public int? Remaining(DateTimeOffset now) => IsEstimated(now) ? 100 : IsValid(now) ? 100-(int)Math.Round(UsedPercent,MidpointRounding.AwayFromZero) : null;
    public string Label => WindowMinutes switch {300=>"5 小时",10080=>"7 天",>0 when WindowMinutes%60==0=>$"{WindowMinutes/60} 小时",>0=>$"{WindowMinutes} 分钟",_=>"额度"};
    public string BalanceLabel(DateTimeOffset now,bool delayed=false)
    {
        if(IsEstimated(now)) return delayed || now-ResetsAt!.Value>TimeSpan.FromMinutes(2) ? "余量待确认":"预计剩余 100%（待确认）";
        return Remaining(now) is int value ? $"剩余 {value}%":"本次未返回用量";
    }
    public string Countdown(DateTimeOffset now)
    {
        if(ResetsAt is not DateTimeOffset deadline) return "下次重置时间待定";
        double seconds=(deadline-now).TotalSeconds;
        if(seconds<=0)return "已重置";
        if(seconds<60)return $"{Math.Ceiling(seconds):0}秒后重置";
        long minutes=(long)Math.Round(seconds/60,MidpointRounding.AwayFromZero);
        long days=minutes/1440,hours=minutes/60%24,remainder=minutes%60;
        string text=(days>0?$"{days}天":"")+(hours>0?$"{hours}小时":"")+(remainder>0?$"{remainder}"+(days==0&&hours==0?"分钟":"分"):"");
        return text+"后重置";
    }
    public string ResetTime(DateTimeOffset now)
    {
        if(ResetsAt is not DateTimeOffset stamp) return "";
        var local=stamp.ToLocalTime();
        return local.Date==now.ToLocalTime().Date ? local.ToString("'今天' HH:mm",CultureInfo.InvariantCulture):local.ToString("M月d日 HH:mm",CultureInfo.InvariantCulture);
    }
}
public sealed record QuotaLimits(string? PlanType,QuotaWindow? Primary,QuotaWindow? Secondary)
{
    public int? ResetCredits {get;init;}
    [System.Text.Json.Serialization.JsonIgnore]
    public string? AccountFingerprint {get;init;}
    public string PlanLabel => string.IsNullOrWhiteSpace(PlanType)||string.Equals(PlanType,"unknown",StringComparison.OrdinalIgnoreCase) ? "套餐未知" : string.Equals(PlanType,"plus",StringComparison.OrdinalIgnoreCase) ? "Plus套餐":PlanType;
    public bool NeedsUpdate(DateTimeOffset now) => Primary?.IsValid(now)!=true || Secondary?.IsValid(now)!=true;
    public DateTimeOffset? NextBoundary(DateTimeOffset now) => new[]{Primary?.ResetsAt,Secondary?.ResetsAt}.Where(d=>d>now).Min();
}
public sealed record QuotaSnapshot(DateTimeOffset Timestamp,QuotaLimits Limits,bool Live=false)
{
    public string SourceLabel => Live ? "最近联网查询":"本地记录 · 账户未确认";
    /// <summary>Never merge partial windows across unverified account identities.</summary>
    public bool MayReplace(QuotaSnapshot? previous) => previous is null || (Live&&!previous.Live) || (Timestamp>=previous.Timestamp && (Live || !previous.Live));
}

internal static class QuotaJson
{
    internal static JsonElement Get(JsonElement obj,string key) => obj.ValueKind==JsonValueKind.Object && obj.TryGetProperty(key,out var value) ? value:default;
    internal static string? Text(JsonElement obj,string key,int max=128)
    {
        var value=Get(obj,key);
        if(value.ValueKind!=JsonValueKind.String)return null;
        var text=value.GetString();
        return text is not null && text.Length<=max && !text.Any(char.IsControl) ? text:null;
    }
    internal static bool MatchOptional(JsonElement obj,string key,string expected)
    {
        var value=Get(obj,key);
        return value.ValueKind is JsonValueKind.Undefined or JsonValueKind.Null || (value.ValueKind==JsonValueKind.String && value.GetString()==expected);
    }
    internal static QuotaWindow? Window(JsonElement obj,int minutes,DateTimeOffset now,bool live)
    {
        if(obj.ValueKind!=JsonValueKind.Object)return null;
        var used=Get(obj,live?"usedPercent":"used_percent");
        if(used.ValueKind!=JsonValueKind.Number || !used.TryGetDouble(out var value) || !double.IsFinite(value) || value<0 || value>100)return null;
        var duration=Get(obj,live?"windowDurationMins":"window_minutes");
        if(duration.ValueKind is not (JsonValueKind.Null or JsonValueKind.Undefined) && (duration.ValueKind!=JsonValueKind.Number || !duration.TryGetInt32(out var window) || window!=minutes))return null;
        var reset=Get(obj,live?"resetsAt":"resets_at");
        DateTimeOffset? deadline=null;
        if(reset.ValueKind is not (JsonValueKind.Null or JsonValueKind.Undefined))
        {
            if(reset.ValueKind!=JsonValueKind.Number||!reset.TryGetDouble(out var unix)||!double.IsFinite(unix)||unix<0||unix>253402300799)return null;
            try {deadline=DateTimeOffset.FromUnixTimeMilliseconds((long)(unix*1000));} catch(ArgumentOutOfRangeException){return null;}
            if(live&&value==0&&deadline<=now)deadline=null;
        }
        return new(value,minutes,deadline){WindowDurationVerified=duration.ValueKind==JsonValueKind.Number};
    }
    internal static QuotaLimits? Bucket(JsonElement bucket,DateTimeOffset now,bool live)
    {
        if(bucket.ValueKind!=JsonValueKind.Object || !MatchOptional(bucket,live?"limitId":"limit_id","codex"))return null;
        var primary=Window(Get(bucket,"primary"),300,now,live);
        var secondary=Window(Get(bucket,"secondary"),10080,now,live);
        if(primary is null&&secondary is null)return null;
        if(live && primary?.IsValid(now)!=true && secondary?.IsValid(now)!=true)return null;
        return new(Text(bucket,live?"planType":"plan_type",64),primary,secondary);
    }
}

public static class QuotaRpc
{
    public const int MaxReplyBytes=1024*1024;
    public static QuotaLimits? Parse(string json,DateTimeOffset now,bool includeAccountFingerprint=false)
    {
        if(json.Length>MaxReplyBytes || System.Text.Encoding.UTF8.GetByteCount(json)>MaxReplyBytes)return null;
        try
        {
            using var doc=JsonDocument.Parse(json,new JsonDocumentOptions{MaxDepth=32});
            var root=doc.RootElement;
            var id=QuotaJson.Get(root,"id");
            if(id.ValueKind!=JsonValueKind.Number || !id.TryGetInt32(out int number)||number!=2 || QuotaJson.Get(root,"error").ValueKind!=JsonValueKind.Undefined || QuotaJson.Get(root,"method").ValueKind!=JsonValueKind.Undefined)return null;
            var result=QuotaJson.Get(root,"result");
            var byId=QuotaJson.Get(result,"rateLimitsByLimitId");
            var bucket=QuotaJson.Get(byId,"codex");
            if(bucket.ValueKind==JsonValueKind.Undefined)bucket=QuotaJson.Get(result,"rateLimits");
            var limits=QuotaJson.Bucket(bucket,now,true);
            if(limits is null)return null;
            var credits=QuotaJson.Get(QuotaJson.Get(result,"rateLimitResetCredits"),"availableCount");
            var account=QuotaJson.Text(result,"accountId",256);
            // The service total is authoritative; details can be null/capped.
            // Require current account identity, never retain the identifier.
            return limits with {AccountFingerprint=includeAccountFingerprint?PlusObservationAccess.Fingerprint(account):null,ResetCredits=!string.IsNullOrWhiteSpace(account)&&
                !string.IsNullOrWhiteSpace(limits.PlanType)&&!string.Equals(limits.PlanType,"unknown",StringComparison.OrdinalIgnoreCase)&&
                credits.ValueKind==JsonValueKind.Number&&credits.TryGetInt32(out int count)&&count>=0&&count<=1_000_000?count:null};
        }
        catch(JsonException){return null;}
    }
}

public enum QuotaAction { Idle, Query, Wake }
public sealed record QuotaDecision(QuotaAction Action,DateTimeOffset? WakeAt=null);
public sealed class QuotaScheduler
{
    private static readonly int[] Backoff=[3,15,60,300,900];
    private readonly object sync=new();
    private DateTimeOffset retryAt=DateTimeOffset.MinValue,started=DateTimeOffset.MinValue;
    private bool busy, pendingRefresh, requestedRefresh;
    private int failures;
    public bool Busy {get{lock(sync)return busy;}}
    public int Failures {get{lock(sync)return failures;}}
    public QuotaDecision Decide(QuotaSnapshot? snapshot,DateTimeOffset now,bool manual=false,bool automatic=false)
    {
        lock(sync)
        {
            if(automatic)pendingRefresh=true;
            if(busy)return new(QuotaAction.Idle);
            // Cached local history is not an authenticated response.
            if(snapshot?.Live!=true)snapshot=null;
            var limits=snapshot?.Limits;
            var wake=limits?.NextBoundary(now);
            bool missing=limits?.NeedsUpdate(now)??true;
            bool aged=manual&&(snapshot is null||now-snapshot.Timestamp>=TimeSpan.FromSeconds(60));
            bool newBoundary=new[]{limits?.Primary?.ResetsAt,limits?.Secondary?.ResetsAt}.Any(t=>t>started&&t<=now);
            // Requests received while a query is in flight become ONE pending
            // refresh, since the query may have sampled before task completion.
            // Wait for both the minimum interval and failure backoff. A valid
            // cached response must not silently discard a failed event refresh.
            var refreshAt=started+TimeSpan.FromSeconds(60);
            if(retryAt>refreshAt)refreshAt=retryAt;
            bool refreshDue=pendingRefresh && now>=refreshAt;
            if(missing||aged||pendingRefresh)
            {
                if(newBoundary || (missing && now>=retryAt) ||
                   (aged && now>=retryAt) || refreshDue)
                {
                    started=now;busy=true;
                    requestedRefresh=pendingRefresh;pendingRefresh=false;
                    return new(QuotaAction.Query);
                }
                if((missing||aged)&&(wake is null||retryAt<wake))wake=retryAt;
                if(pendingRefresh&&(wake is null||refreshAt<wake))wake=refreshAt;
            }
            return wake is DateTimeOffset when ? new(QuotaAction.Wake,when):new(QuotaAction.Idle);
        }
    }
    public void Finish(bool success,DateTimeOffset now)
    {
        lock(sync)
        {
            if(!busy)return;
            busy=false;
            if(success){failures=0;retryAt=DateTimeOffset.MinValue;requestedRefresh=false;return;}
            pendingRefresh|=requestedRefresh;requestedRefresh=false;
            retryAt=now+TimeSpan.FromSeconds(Backoff[Math.Min(failures,Backoff.Length-1)]);
            failures=Math.Min(failures+1,Backoff.Length);
        }
    }
    public void Reset(){lock(sync){busy=pendingRefresh=requestedRefresh=false;failures=0;retryAt=started=DateTimeOffset.MinValue;}}
}
