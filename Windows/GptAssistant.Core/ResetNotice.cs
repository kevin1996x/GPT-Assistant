using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace GptAssistant.Core;

public sealed record ResetNotice(string Id, int Revision, string Kind, string Stage, string Post,
    DateTimeOffset Published, DateTimeOffset? Expected, string[] Plans, bool? UnrestrictedGlobal=null, bool? ScopeComplete=null, string? SourceGroupId=null)
{
    public string StageGroup => Stage is "announced" or "scheduled" ? "announcement" : Stage is "rollout" or "rolling_out" ? "rollout" : Stage;
    public long TimingKey => StageGroup=="announcement" ? (Expected?.ToUnixTimeSeconds() ?? 0)/60 : 0;
    public string Key => $"{Kind}|{StageGroup}|{Post}|{TimingKey}";
    public string EventKey => $"{Kind}|{StageGroup}|{Id}|{TimingKey}";
}

public sealed record ResetNoticeFeed(DateTimeOffset AsOf, List<ResetNotice> Records, Dictionary<string,int> Revisions)
{
    public static readonly Uri Endpoint = new("https://nextreset.org/api/v1/events.json");
    public const string Attribution = "NextReset (independent public tracker)";
    public const int MaxBytes = 2 * 1024 * 1024;
    static string? Str(JsonElement e, string key) => e.TryGetProperty(key,out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() : null;
    static DateTimeOffset? Date(string? s) => s is { Length: <= 32 } && s.EndsWith("Z", StringComparison.Ordinal)
        && DateTimeOffset.TryParseExact(s, new[]{"yyyy-MM-dd'T'HH:mm:ss'Z'","yyyy-MM-dd'T'HH:mm:ss.FFFFFFF'Z'"}, CultureInfo.InvariantCulture,
            DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal,out var d) ? d : null;
    public static bool TrustedPost(string s) => Regex.IsMatch(s, @"\Ahttps://x\.com/thsottiaux/status/[0-9]{1,20}\z");
    public static ResetNoticeFeed? Parse(byte[] data, DateTimeOffset now)
    {
        if (data.Length > MaxBytes) return null;
        try
        {
            using var doc = JsonDocument.Parse(data, new JsonDocumentOptions{MaxDepth=32});
            var root=doc.RootElement;
            if (Str(root,"schemaVersion")!="1.0" || Date(Str(root,"dataAsOf")) is not {} asOf ||
                now-asOf>TimeSpan.FromHours(2) || asOf-now>TimeSpan.FromMinutes(5) ||
                !root.TryGetProperty("events",out var events) || events.ValueKind != JsonValueKind.Array || events.GetArrayLength()>2000) return null;
            var revisions = new Dictionary<string,int>(StringComparer.Ordinal);
            var rows = new List<ResetNotice>();
            foreach(var e in events.EnumerateArray())
            {
                var id=Str(e,"eventId");
                if(id is null || !Regex.IsMatch(id,@"\Areset-[A-Za-z0-9-]{1,100}\z") ||
                    !e.TryGetProperty("revision",out var rv) || rv.ValueKind!=JsonValueKind.Number || !rv.TryGetInt32(out int rev) ||
                    rev<1 || rev>1000000 || !revisions.TryAdd(id,rev)) return null;
                var kind=Str(e,"resetType"); var stage=Str(e,"lifecycle"); var post=Str(e,"sourceUrl");
                if(Str(e,"verificationStatus")!="primary_verified" || kind is not ("automatic_global" or "banked") ||
                    post is null || !TrustedPost(post) || !e.TryGetProperty("evidence",out var evidence) ||
                    evidence.ValueKind!=JsonValueKind.Array || evidence.GetArrayLength()>100) continue;
                string[] roles = stage switch { "announced" or "scheduled" => ["announcement","timing_update"],
                    "rollout" or "rolling_out" => ["rollout"], "confirmed" => ["confirmation"], _=>[] };
                if(roles.Length==0 || stage is null) continue;
                DateTimeOffset? published=null;
                foreach(var p in evidence.EnumerateArray())
                {
                    if(Str(p,"tier")!="primary" || Str(p,"verificationStatus")!="primary_verified" ||
                        Str(p,"sourceUrl")!=post || !roles.Contains(Str(p,"role")) || Date(Str(p,"publishedAt")) is not {} at ||
                        at>now || at>asOf.AddMinutes(5)) continue;
                    if(published is null || at<published) published=at;
                }
                if(published is null) continue;
                if(stage=="confirmed" && (Date(Str(e,"confirmedAt")) is not {} confirmed ||
                    Math.Abs((confirmed-published.Value).TotalSeconds)>300)) continue;
                var expected=Date(Str(e,"expectedAt"));
                if(roles.Contains("announcement") && expected<now) continue;
                bool validScope=e.TryGetProperty("affectedPlans",out var ap)&&ap.ValueKind==JsonValueKind.Array&&ap.GetArrayLength()<=64;
                var raw=validScope?ap.EnumerateArray().ToArray():[];
                string[] plans=raw.Where(p=>p.ValueKind==JsonValueKind.String).Select(p=>p.GetString()!.ToLowerInvariant())
                    .Where(ResetNoticePresentation.IsKnownPlan).Distinct().ToArray();
                bool complete=validScope&&raw.All(p=>p.ValueKind==JsonValueKind.String&&ResetNoticePresentation.IsKnownPlan(p.GetString()!.ToLowerInvariant()));
                bool unrestricted=complete&&raw.Length==0&&kind=="automatic_global";
                string? group=Str(e,"sourceGroupId");
                if(group is null||!Regex.IsMatch(group,@"\A[A-Za-z0-9:_-]{1,160}\z"))group=null;
                rows.Add(new(id,rev,kind,stage,post,published.Value,expected,plans,unrestricted,complete,group));
            }
            return new(asOf,rows.OrderBy(r=>r.Published).ToList(),revisions);
        }
        catch(JsonException){return null;} catch(InvalidOperationException){return null;}
    }
}

// These are observed, verified public events; never account credit balances
// or quota exhaustions. Preserve source/revision metadata for cache provenance.
public sealed record ResetNoticeCounts(int Global,int Banked)
{
    public int Total=>Global+Banked;
}
public sealed record ResetNoticePeriods(ResetNoticeCounts Year,ResetNoticeCounts Last30);
public sealed record ResetNoticeArchive(DateTimeOffset CheckedAt,DateTimeOffset DataAsOf,List<ResetNotice> Records)
{
    private static bool IsCompletion(ResetNotice r,DateTimeOffset checkedAt) =>
        r.Stage=="confirmed"&&r.Kind is ("automatic_global" or "banked")&&r.Published<=checkedAt&&
        r.Revision is >=1 and <=1000000&&r.Id is not null&&Regex.IsMatch(r.Id,@"\Areset-[A-Za-z0-9-]{1,100}\z")&&
        r.Post is not null&&ResetNoticeFeed.TrustedPost(r.Post)&&r.Plans is {Length:<=64};

    public bool Valid(DateTimeOffset now) =>
        CheckedAt<=now.AddMinutes(5)&&DataAsOf<=CheckedAt.AddMinutes(5)&&CheckedAt-DataAsOf<=TimeSpan.FromHours(2)+TimeSpan.FromMinutes(1)&&
        Records is {Count:<=2000}&&Records.All(r=>r is not null&&IsCompletion(r,CheckedAt)&&r.Published<=DataAsOf.AddMinutes(5));

    public static ResetNoticeArchive? Capture(ResetNoticeFeed feed,DateTimeOffset checkedAt,IReadOnlyDictionary<string,int> revisions)
    {
        // The public API has one current revision per event. If a fresh-looking
        // snapshot downgrades an already observed ID, retain previous statistics.
        if(feed.Revisions.Any(p=>p.Value<revisions.GetValueOrDefault(p.Key)))return null;
        var newest=feed.Records.GroupBy(r=>r.Id,StringComparer.Ordinal)
            .Select(group=>group.OrderByDescending(r=>r.Revision).First())
            .Where(r=>IsCompletion(r,checkedAt)&&r.Published<=feed.AsOf.AddMinutes(5))
            .OrderBy(r=>r.Published).ThenByDescending(r=>r.Revision);
        var posts=new HashSet<(string Kind,string Post)>();
        var groups=new HashSet<(string Kind,string Group,DateTimeOffset Published)>();
        var rows=new List<ResetNotice>();
        foreach(var r in newest)
        {
            // An alias with an identical original post is not a new event.
            // A source group can originate in a shared announcement; do not
            // collapse distinct completion posts/times into one event.
            var post=(r.Kind,r.Post);
            var group=(r.Kind,r.SourceGroupId??"",r.Published);
            bool duplicatePost=posts.Contains(post);
            bool duplicateGroup=r.SourceGroupId is not null&&groups.Contains(group);
            posts.Add(post);if(r.SourceGroupId is not null)groups.Add(group);
            if(!duplicatePost&&!duplicateGroup)rows.Add(r);
        }
        var archive=new ResetNoticeArchive(checkedAt,feed.AsOf,rows);
        return archive.Valid(checkedAt)?archive:null;
    }

    public ResetNoticePeriods Summarize(DateTimeOffset now,TimeZoneInfo? zone=null)
    {
        zone??=TimeZoneInfo.Local;
        var today=DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(now,zone).DateTime);
        var yearStart=new DateOnly(today.Year,1,1);
        var recentStart=today.AddDays(-29);
        int yearGlobal=0,yearBanked=0,recentGlobal=0,recentBanked=0;
        foreach(var r in Records)
        {
            if(r.Published>now)continue;
            var day=DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(r.Published,zone).DateTime);
            if(day>=yearStart&&day<=today)
            {if(r.Kind=="automatic_global")yearGlobal++;else yearBanked++;}
            if(day>=recentStart&&day<=today)
            {if(r.Kind=="automatic_global")recentGlobal++;else recentBanked++;}
        }
        return new(new(yearGlobal,yearBanked),new(recentGlobal,recentBanked));
    }
}

public sealed class ResetNoticeState
{
    public DateTimeOffset? Baseline {get;set;}
    public DateTimeOffset? LastSuccessfulCheck {get;set;}
    public DateTimeOffset? NewestSnapshot {get;set;}
    public Dictionary<string,int> Revisions {get;set;} = new(StringComparer.Ordinal);
    public Dictionary<string,DateTimeOffset> Delivered {get;set;} = new(StringComparer.Ordinal);
    public List<ResetNotice> Evaluate(ResetNoticeFeed feed, DateTimeOffset now, bool mayNotify)
    {
        if(NewestSnapshot is {} newest && feed.AsOf<newest) return [];
        NewestSnapshot=feed.AsOf;
        bool first=Baseline is null; Baseline ??= now;
        foreach(var k in Delivered.Where(p=>now-p.Value>=TimeSpan.FromDays(7)).Select(p=>p.Key).ToList()) Delivered.Remove(k);
        var result=new List<ResetNotice>();
        foreach(var r in feed.Records)
        {
            if(r.Revision<Revisions.GetValueOrDefault(r.Id)) continue;
            LastSuccessfulCheck=now;
            if(first || r.Published<=Baseline){Delivered[r.Key]=r.Published;Delivered[r.EventKey]=r.Published;continue;}
            if(now-r.Published>TimeSpan.FromHours(48) || Delivered.ContainsKey(r.Key) || Delivered.ContainsKey(r.EventKey) || !mayNotify) continue;
            Delivered[r.Key]=r.Published; Delivered[r.EventKey]=r.Published; result.Add(r);
        }
        foreach(var (id,rev) in feed.Revisions) Revisions[id]=Math.Max(Revisions.GetValueOrDefault(id),rev);
        return result;
    }
}

/// Manual refresh may use the source's 5-minute cache interval; failed
/// requests honor the same conservative backoff for manual and automatic polls.
public static class ResetNoticePollPolicy
{
    public static int IntervalMinutes(int failures,bool manual) =>
        failures>0 ? new[]{20,40,60,120}[Math.Clamp(failures,1,4)-1] : manual ? 5 : 20;
    public static bool CanStart(DateTimeOffset? lastAttempt,int failures,DateTimeOffset now,bool manual) =>
        !lastAttempt.HasValue || now-lastAttempt.Value>=TimeSpan.FromMinutes(IntervalMinutes(failures,manual));
}


// Source post publication and expected times share a clearly labeled civil timezone.
// Do not infer treaty/account coverage from absent, invalid or banked plan fields.
public static class ResetNoticePresentation
{
    private static readonly Dictionary<string,string> KnownPlans=new(StringComparer.Ordinal)
    {
        ["free"]="Free",["go"]="Go",["plus"]="Plus",["pro"]="Pro",["team"]="Team",
        ["business"]="Business",["enterprise"]="Enterprise",["edu"]="Edu"
    };
    public static bool IsKnownPlan(string plan)=>KnownPlans.ContainsKey(plan);
    public static string Scope(ResetNotice notice)
    {
        string[] plans=(notice.Plans??[]).Where(p=>p is not null).Select(p=>p.ToLowerInvariant())
            .Where(IsKnownPlan).Distinct().Select(p=>KnownPlans[p]).ToArray();
        if(plans.Length>0)return string.Join("、",plans)+(notice.ScopeComplete==false?"（其他范围未说明）":"");
        if(notice.Kind=="automatic_global"&&notice.UnrestrictedGlobal==true&&notice.ScopeComplete==true)
            return "全员重置（原帖未限定）";
        return "范围未说明";
    }
    public static string LocalTime(DateTimeOffset value,TimeZoneInfo? timezone=null)
    {
        var zone=timezone??TimeZoneInfo.Local;
        var local=TimeZoneInfo.ConvertTime(value,zone);
        bool china=(zone.Id is "China Standard Time" or "Asia/Shanghai" or "Asia/Chongqing" or "Asia/Harbin" or "PRC") &&
            local.Offset==TimeSpan.FromHours(8);
        return local.ToString("yyyy-MM-dd HH:mm",CultureInfo.InvariantCulture)+" ("+
            (china?"北京时间 ":"")+"UTC"+local.ToString("zzz",CultureInfo.InvariantCulture)+")";
    }
}
