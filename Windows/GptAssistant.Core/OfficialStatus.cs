using System.Net;
using System.Text.Json;

namespace GptAssistant.Core;

public enum OfficialStatusLevel { Unknown, Operational, Maintenance, Degraded, PartialOutage, MajorOutage }
public sealed record OfficialComponent(string Id,string Name,string Group);
public static class OfficialStatusCatalog
{
    public const string PageId="01JMDK9XYNY6RXSED6SDWW50WY",DesktopId="01KMKFAMWKQ81YWSE1Z18R6VHR",
        ApiLoginId="01JSM5RTJWHRWDTS6Q604VEW3B",ChatLoginId="01JMXBNJXG1S2D9V65P1ZZTD94";
    public static IReadOnlyList<OfficialComponent> Components {get;}=Array.AsReadOnly(new[]{
        new OfficialComponent(DesktopId,"Codex Desktop","Codex"),
        new("01JVCV8YSWZFRSM1G5CVP253SK","Codex Web","Codex"),new("01KMP3KP5MGE23B80K1EK4S8PV","Codex API","Codex"),
        new("01KMKFAMWKNQ84Z1766MV08ZDE","Codex CLI","Codex"),new("01KMP3KP5M8X0EBTVW6KN327EE","Codex VSCode","Codex"),
        new(ChatLoginId,"Login","ChatGPT"),new("01JMXBNJXGV1T5GT2M9XA83XNG","Conversations","ChatGPT"),
        new("01KX45G1SH21AX5DT93D4HMF0P","Work","ChatGPT"),new("01JNKS9D9S72PMP1938PVFFQN4","Compliance API","ChatGPT"),
        new("01JMXBNJXGKKP51D4DEJ2HZJ8Q","Search","ChatGPT"),new("01JMXBNJXG1YMQPPCPCQX3MPA2","File uploads","ChatGPT"),
        new("01JMXBNJXGGT5SR5DB9J7GYY48","Voice mode","ChatGPT"),new("01JQ7EKW990MSPSWVXC7VPV2ZJ","Image Generation","ChatGPT"),
        new("01JSYVYQSWMJ9QG35XHP08BHA7","Deep Research","ChatGPT"),new("01JSG1XMJ9RVJJQ0E85NVSJ2AZ","Agent","ChatGPT"),
        new("01M3Q6NERHVE2WPPAQRHBAC6XB","Dots","ChatGPT"),new("01M3Q6NERHS4BG0HQ85VAR1SRH","Space","ChatGPT"),
        new("01KX45G1SHQQ9DTAX9S4W7FV8G","Sites","ChatGPT"),new("01K6TVGGGDCP0PPGCHXAG3AQX8","Plugins","ChatGPT"),
        new(ApiLoginId,"Login","API"),new("01JMXBRMFE6N2NNT7DG6XZQ6PW","Chat Completions","API"),
        new("01JP8CD9JR3HR6Y7G4Q75N4DVW","Responses","API"),new("01M3Q6W0264T1RJS1YEM47CAQJ","Agents","API"),
        new("01M3Q6W0262E8VW5DE1MJMMN0T","Decisions","API"),new("01JMXBRMFEMZK0HPK19RYET250","Fine-tuning","API"),
        new("01JMXBRMFEV0AJ0VVS68N9CD6R","Embeddings","API"),new("01JMXBRMFE4MAP2BHSJNZ787WX","Images","API"),
        new("01JMXBRMFE5ESNNV8JDHVCGSRD","Batch","API"),new("01JMXBRMFEKVBWKK82B44QFMCE","Audio","API"),
        new("01JMXBRMFEVZ7E0X9GD9FWR9WX","Moderations","API"),new("01JMXBRMFEQW613TFE89F45035","Realtime","API"),
        new("01JMXBRMFESJCBGJR10PDD3WCQ","Files","API"),new("01M534EG9N1SYV22NNJPRGYESP","Live","API")});
}
public sealed record OfficialStatusGroup(OfficialStatusLevel Level,int Known,int Expected);
public sealed record OfficialStatusSummary(OfficialStatusLevel Overall,OfficialStatusGroup ChatGPT,OfficialStatusGroup Codex,
    OfficialStatusGroup Api,OfficialStatusLevel Desktop,DateTimeOffset CheckedAt,DateTimeOffset? SourceUpdatedAt);
public sealed record OfficialStatusIncident(string Id,string Name,string Status,DateTimeOffset Created,DateTimeOffset Updated,DateTimeOffset? Resolved)
{ public bool Active=>Status is "investigating" or "identified" or "monitoring" or "scheduled" or "in_progress" or "verifying"; }
public sealed record OfficialStatusResult(OfficialStatusSummary? Summary,IReadOnlyList<OfficialStatusIncident>? Incidents);
public static class OfficialStatusParser
{
    internal const int MaxBytes=4*1024*1024;
    private static string? Text(JsonElement e,string key)=>e.ValueKind==JsonValueKind.Object&&e.TryGetProperty(key,out var v)&&v.ValueKind==JsonValueKind.String?v.GetString():null;
    private static DateTimeOffset? Date(JsonElement e,string key)=>DateTimeOffset.TryParse(Text(e,key),System.Globalization.CultureInfo.InvariantCulture,System.Globalization.DateTimeStyles.RoundtripKind,out var v)?v:null;
    private static bool Page(JsonElement root)=>root.ValueKind==JsonValueKind.Object&&root.TryGetProperty("page",out var page)&&
        Text(page,"id")==OfficialStatusCatalog.PageId&&Text(page,"url")?.TrimEnd('/')=="https://status.openai.com";
    private static OfficialStatusLevel Level(string? value)=>value switch{
        "operational" or "none"=>OfficialStatusLevel.Operational,"under_maintenance" or "maintenance"=>OfficialStatusLevel.Maintenance,
        "degraded_performance" or "minor"=>OfficialStatusLevel.Degraded,"partial_outage" or "major"=>OfficialStatusLevel.PartialOutage,
        "major_outage" or "critical"=>OfficialStatusLevel.MajorOutage,_=>OfficialStatusLevel.Unknown};
    public static OfficialStatusSummary? Summary(string text,DateTimeOffset now)=>Summary(System.Text.Encoding.UTF8.GetBytes(text),now);
    public static OfficialStatusSummary? Summary(byte[] bytes,DateTimeOffset now)
    {
        if(bytes.Length>MaxBytes)return null;
        try
        {
            using var doc=JsonDocument.Parse(bytes,new JsonDocumentOptions{MaxDepth=32});
            var root=doc.RootElement;
            if(!Page(root)||!root.TryGetProperty("status",out var status)||!root.TryGetProperty("components",out var components)||components.ValueKind!=JsonValueKind.Array||components.GetArrayLength()>512)return null;
            var values=new Dictionary<string,OfficialStatusLevel>();
            foreach(var c in components.EnumerateArray())
            {
                string? id=Text(c,"id");if(id is null||!OfficialStatusCatalog.Components.Any(x=>x.Id==id))continue;
                if(!values.TryAdd(id,Level(Text(c,"status"))))return null;
            }
            OfficialStatusLevel Get(string id)=>values.GetValueOrDefault(id);
            OfficialStatusGroup Group(string group)
            {
                var levels=OfficialStatusCatalog.Components.Where(c=>c.Group==group).Select(c=>Get(c.Id)).ToArray();
                int known=levels.Count(x=>x!=OfficialStatusLevel.Unknown);
                var worst=levels.Max();
                return new(worst>OfficialStatusLevel.Operational?worst:known<levels.Length?OfficialStatusLevel.Unknown:OfficialStatusLevel.Operational,known,levels.Length);
            }
            var overall=Level(Text(status,"indicator"));
            var chat=Group("ChatGPT");var codex=Group("Codex");var api=Group("API");
            if(overall==OfficialStatusLevel.Operational&&new[]{chat,codex,api}.Any(g=>g.Level!=OfficialStatusLevel.Operational))
                overall=new[]{chat.Level,codex.Level,api.Level}.Max()>OfficialStatusLevel.Operational?new[]{chat.Level,codex.Level,api.Level}.Max():OfficialStatusLevel.Unknown;
            return new(overall,chat,codex,api,Get(OfficialStatusCatalog.DesktopId),now,Date(root.GetProperty("page"),"updated_at"));
        }
        catch(JsonException){return null;}
    }
    public static IReadOnlyList<OfficialStatusIncident>? Incidents(byte[] bytes,DateTimeOffset now)
    {
        if(bytes.Length>MaxBytes)return null;
        try
        {
            using var doc=JsonDocument.Parse(bytes,new JsonDocumentOptions{MaxDepth=32});
            var root=doc.RootElement;
            if(!Page(root)||!root.TryGetProperty("incidents",out var incidents)||incidents.ValueKind!=JsonValueKind.Array||incidents.GetArrayLength()>500)return null;
            var result=new List<OfficialStatusIncident>();var ids=new HashSet<string>();
            foreach(var e in incidents.EnumerateArray())
            {
                var id=Text(e,"id");var name=Text(e,"name");var status=Text(e,"status");
                var created=Date(e,"created_at");var updated=Date(e,"updated_at");
                if(id is null||id.Length>100||!ids.Add(id)||!id.All(c=>char.IsAsciiLetterOrDigit(c)||c=='-')||name is null||name.Length is 0 or >500||name.Any(char.IsControl)||
                    status is null||status.Length>50||created is null||updated is null||created>updated||updated>now.AddMinutes(5))return null;
                result.Add(new(id,name,status,created.Value,updated.Value,Date(e,"resolved_at")));
            }
            return result.OrderByDescending(x=>x.Active).ThenByDescending(x=>x.Updated).Take(10).ToArray();
        }
        catch(JsonException){return null;}
    }
}
public static class OfficialStatusPresentation
{
    public static string Label(OfficialStatusLevel level)=>level switch
    {OfficialStatusLevel.Operational=>"正常",OfficialStatusLevel.Maintenance=>"维护",OfficialStatusLevel.Degraded=>"性能下降",
     OfficialStatusLevel.PartialOutage=>"部分故障",OfficialStatusLevel.MajorOutage=>"重大故障",_=>"未知"};
    public static string IncidentLabel(string state)=>state switch
    {"investigating"=>"调查中","identified"=>"已定位","monitoring"=>"监控中","resolved"=>"已恢复","postmortem"=>"复盘",
     "scheduled"=>"计划维护","in_progress"=>"维护中","verifying"=>"验证中","completed"=>"已完成",_=>"状态未知"};
}
public sealed class OfficialStatusMonitor
{
    private bool enabled,summaryFailed,incidentsFailed;
    private int failures;private Guid? pending;private DateTimeOffset? lastAttempt,incidentCheckedAt;
    private Dictionary<string,OfficialStatusLevel>? baseline;
    private Dictionary<string,string>? incidentBaseline;
    public OfficialStatusSummary? Summary{get;private set;}
    public IReadOnlyList<OfficialStatusIncident>? Incidents{get;private set;}
    public DateTimeOffset? LastAttempt=>lastAttempt;
    public bool Pending=>pending.HasValue;
    public bool Enabled=>enabled;
    public bool SummaryFresh(DateTimeOffset now)=>!summaryFailed&&Summary is {} s&&now>=s.CheckedAt&&now-s.CheckedAt<=TimeSpan.FromMinutes(15);
    public bool IncidentsFresh(DateTimeOffset now)=>!incidentsFailed&&incidentCheckedAt is {} t&&now>=t&&now-t<=TimeSpan.FromMinutes(15);
    public void SetEnabled(bool value){if(enabled==value)return;enabled=value;baseline=null;incidentBaseline=null;Cancel();}
    public void Cancel()=>pending=null;
    public Guid? Begin(bool manual,DateTimeOffset now)
    {
        if((!manual&&!enabled)||pending.HasValue)return null;
        var backoff=5*(1<<Math.Min(failures,3));
        var minutes=manual?backoff:Math.Max(15,backoff);
        if(lastAttempt is {} last&&now-last<TimeSpan.FromMinutes(minutes))return null;
        lastAttempt=now;pending=Guid.NewGuid();return pending;
    }
    public IReadOnlyList<string> Complete(Guid ticket,OfficialStatusResult result,DateTimeOffset now)
    {
        if(pending!=ticket)return [];
        pending=null;summaryFailed=result.Summary is null;incidentsFailed=result.Incidents is null;
        failures=summaryFailed||incidentsFailed?Math.Min(3,failures+1):0;
        if(result.Summary is {} summary)Summary=summary with {CheckedAt=now};
        if(result.Incidents is {} incidents){Incidents=incidents;incidentCheckedAt=now;}
        if(!enabled)return [];
        var messages=new List<string>();
        if(!summaryFailed&&Summary is {} s)
        {
            var states=new Dictionary<string,OfficialStatusLevel>{{"OpenAI",s.Overall},{"ChatGPT",s.ChatGPT.Level},{"Codex",s.Codex.Level},{"Codex Desktop",s.Desktop},{"API",s.Api.Level}};
            bool first=baseline==null;baseline??=new();
            foreach(var (name,level) in states)
            {
                if(level==OfficialStatusLevel.Unknown)continue;
                if(!first&&baseline.TryGetValue(name,out var before)&&before!=level)
                    messages.Add(name+" "+(level==OfficialStatusLevel.Operational?"恢复正常":OfficialStatusPresentation.Label(level)));
                baseline[name]=level;
            }
        }
        if(!incidentsFailed&&Incidents is {} current)
        {
            bool first=incidentBaseline==null;incidentBaseline??=new();
            foreach(var item in current)
            {
                var state=item.Status;
                if(OfficialStatusPresentation.IncidentLabel(state)=="状态未知")continue;
                bool seen=incidentBaseline.TryGetValue(item.Id,out var before);
                if(!first&&messages.Count==0)
                {
                    if(item.Active&&(!seen||before!=state))
                        messages.Add(OfficialStatusPresentation.IncidentLabel(state)+" · "+item.Name);
                    else if(seen&&before is "investigating" or "identified" or "monitoring" or "in_progress" or "verifying"&&state is "resolved" or "completed")
                        messages.Add("已恢复 · "+item.Name);
                }
                incidentBaseline[item.Id]=state;
            }
            // Bound in-memory dedup without inferring recovery from disappeared records.
            if(incidentBaseline.Count>1000)
                incidentBaseline=incidentBaseline.Where(kv=>current.Any(i=>i.Id==kv.Key)).ToDictionary();
        }
        return messages;
    }
}
public static class OfficialStatusClient
{
    public static readonly Uri Website=new("https://status.openai.com/");
    private static readonly Uri SummaryUri=new(Website,"api/v2/summary.json"),IncidentsUri=new(Website,"api/v2/incidents.json");
    public static async Task<OfficialStatusResult> FetchAsync(CancellationToken cancellation)
    {
        using var handler=new HttpClientHandler{UseCookies=false,UseDefaultCredentials=false,Credentials=null,DefaultProxyCredentials=null,AllowAutoRedirect=false,
            AutomaticDecompression=DecompressionMethods.GZip|DecompressionMethods.Deflate};
        using var client=new HttpClient(handler){Timeout=TimeSpan.FromSeconds(20)};
        client.DefaultRequestHeaders.UserAgent.ParseAdd("RemiMate/1.5.0");
        using var timeout=CancellationTokenSource.CreateLinkedTokenSource(cancellation);timeout.CancelAfter(TimeSpan.FromSeconds(25));
        async Task<byte[]?> Read(Uri uri)
        {
            try
            {
                using var response=await client.GetAsync(uri,HttpCompletionOption.ResponseHeadersRead,timeout.Token);
                if(response.StatusCode!=HttpStatusCode.OK||response.RequestMessage?.RequestUri!=uri||response.Content.Headers.ContentLength>OfficialStatusParser.MaxBytes)return null;
                using var stream=await response.Content.ReadAsStreamAsync(timeout.Token);
                using var buffer=new MemoryStream();var chunk=new byte[8192];
                int n;while((n=await stream.ReadAsync(chunk,timeout.Token))>0)
                {if(buffer.Length+n>OfficialStatusParser.MaxBytes)return null;buffer.Write(chunk,0,n);}
                return buffer.ToArray();
            }
            catch(HttpRequestException){return null;}
            catch(OperationCanceledException) when(!cancellation.IsCancellationRequested){return null;}
            catch(IOException){return null;}
        }
        var a=Read(SummaryUri);var b=Read(IncidentsUri);await Task.WhenAll(a,b);
        cancellation.ThrowIfCancellationRequested();var now=DateTimeOffset.Now;
        return new(a.Result is {} sb?OfficialStatusParser.Summary(sb,now):null,b.Result is {} ib?OfficialStatusParser.Incidents(ib,now):null);
    }
}
