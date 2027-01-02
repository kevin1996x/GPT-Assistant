namespace GptAssistant.Core;

public sealed record TokenTaskOption(Guid Id,DateTimeOffset Start,DateTimeOffset? End);
public sealed record TokenSessionOption(Guid Id,string? Title,DateTimeOffset Latest,IReadOnlyList<TokenTaskOption> Tasks);

// Stable in-memory selector identities; do not silently move a user's
// selection when a bounded refresh no longer sees it.
public sealed class TokenDetailSelection
{
    public Guid? Session{get;private set;}
    public Guid? Turn{get;private set;}
    public void Reconcile(IReadOnlyList<TokenSessionOption> options)
    {
        if(Session.HasValue||options.Count==0)return;
        var recent=options.OrderByDescending(o=>o.Latest).ThenBy(o=>o.Id).First();
        SelectSession(recent.Id,options);
    }
    public bool SelectSession(Guid id,IReadOnlyList<TokenSessionOption> options)
    {
        var choice=options.FirstOrDefault(x=>x.Id==id);
        if(choice is null)return false;
        if(Session==id)return true;
        Session=id;Turn=choice.Tasks.OrderByDescending(t=>t.Start).ThenBy(t=>t.Id).FirstOrDefault()?.Id;
        return true;
    }
    public bool SelectTask(Guid? id,IReadOnlyList<TokenSessionOption> options)
    {
        var choice=options.FirstOrDefault(x=>x.Id==Session);
        if(choice is null||id.HasValue&&!choice.Tasks.Any(t=>t.Id==id.Value))return false;
        Turn=id;return true;
    }
    public void Clear(){Session=null;Turn=null;}
}

/// <summary>Window-local, bounded pixel widths. Narrow viewports scroll inside
/// the table; explicit drag widths survive model refresh and window resizing.</summary>
public sealed class TokenColumnSizing
{
    public static IReadOnlyList<double> Minima {get;}=Array.AsReadOnly(new[]{110d,72d,82d,108d,82d,86d});
    public static IReadOnlyList<double> Maxima {get;}=Array.AsReadOnly(new[]{760d,350d,250d,270d,320d,220d});
    private static readonly double[] weights=[1.65,1,.85,1.08,.9,.9];
    private double[]? manual;
    public double[] Widths(double available)
    {
        if(manual!=null)return (double[])manual.Clone();
        if(!double.IsFinite(available)||available<=0)available=320;
        var extra=Math.Max(0,available-Minima.Sum());
        return Minima.Select((n,i)=>Math.Min(Maxima[i],n+extra*weights[i]/weights.Sum())).ToArray();
    }
    public void Resize(int index,double change,double available)
    {
        if(index<0||index>=Minima.Count||!double.IsFinite(change))return;
        manual??=Widths(available);
        manual[index]=Math.Clamp(manual[index]+change,Minima[index],Maxima[index]);
    }
    public void Clear()=>manual=null;
}

/// <summary>Presentation of per-turn measured values; unknown is never zero.</summary>
public static class TokenDetailColumns
{
    public static IReadOnlyList<string> Headers {get;}=Array.AsReadOnly(new[]{"会话标题","Token 用量","缓存命中率","输出速度 (tok/s)","运行时间","工具调用次数"});
    public static string CacheRate(decimal? rate)=>rate is >=0 and <=100
        ?rate.Value.ToString("0.#",System.Globalization.CultureInfo.InvariantCulture)+"%":"—";
    public static string Speed(double? rate,bool partial)
    {
        if(rate is not double d||!double.IsFinite(d)||d<=0||d>10000)return "—";
        string label=d<.1?"<0.1":"≈"+Math.Round(d,1,MidpointRounding.AwayFromZero).ToString("0.#",System.Globalization.CultureInfo.InvariantCulture);
        return label+(partial?"*":"");
    }
}
