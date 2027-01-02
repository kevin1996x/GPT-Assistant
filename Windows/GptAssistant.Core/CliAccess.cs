namespace GptAssistant.Core;

public sealed record CodexPackage(string Name,string Family,string PublisherId,string FullName,string Path,
    bool Store,bool Healthy,bool X64)
{
    public const string FamilyName="OpenAI.Codex_2p2nqsd0c76g0";
    public bool Official => Name=="OpenAI.Codex" && Family==FamilyName && PublisherId=="2p2nqsd0c76g0"
        && Store && Healthy && X64;

    // Legacy settings have only a verified absolute path. Accept exactly the
    // default Store layout, including the canonical four unsigned MSIX fields.
    public static Version? VersionAt(string root,string path)
    {
        const string prefix=@"\OpenAI.Codex_";
        const string suffix=@"_x64__2p2nqsd0c76g0\app\resources\codex.exe";
        if(root.Length==0 || !path.StartsWith(root+prefix,StringComparison.OrdinalIgnoreCase) ||
            !path.EndsWith(suffix,StringComparison.OrdinalIgnoreCase))return null;
        int start=root.Length+prefix.Length, length=path.Length-start-suffix.Length;
        if(length is <7 or >23)return null;
        var text=path.Substring(start,length);
        return Version.TryParse(text,out var v) && v.Revision>=0 && v.Major is >0 and <=65535 &&
            v.Minor<=65535 && v.Build<=65535 && v.Revision<=65535 && v.ToString()==text ? v:null;
    }
}

public sealed record CliQuotaResult(QuotaLimits? Limits=null,string? Replacement=null,bool Reselect=false)
{
    public CliQuotaResult? Commit(bool online,string original,string? current,CancellationToken token,
        DateTimeOffset now,Func<string,bool> save)
    {
        if(!online||original!=current||token.IsCancellationRequested)return null;
        if(Replacement!=null && (Limits==null || Limits.NeedsUpdate(now) || !save(Replacement)))
            return new(Reselect:true);
        return this;
    }
}

public sealed class CliAccess : IDisposable
{
    private readonly CancellationTokenSource source=new();
    private readonly object gate=new();
    public CancellationToken Token {get;}
    public CliAccess()=>Token=source.Token;

    // Serialize only the final process creation with revocation, never signature checks or RPC.
    public T? Start<T>(CancellationToken timeout,Func<T?> launch) where T:class
    {
        lock(gate)return Token.IsCancellationRequested||timeout.IsCancellationRequested?null:launch();
    }

    public void Revoke()
    {
        lock(gate)source.Cancel();
    }

    public void Dispose(){Revoke();source.Dispose();}

    public async Task<CliQuotaResult> ReadAsync<T>(bool online,string path,string root,Func<string,bool> missing,
        Func<CodexPackage[]> installed,Func<string,bool,T?> verify,Func<T,CancellationToken,Task<QuotaLimits?>> read)
        where T:class,IDisposable
    {
        if(!online||Token.IsCancellationRequested)return new();
        bool migrate=false;
        try
        {
            string selected=path;
            if(CodexPackage.VersionAt(root,path) is Version old && missing(path))
            {
                migrate=true;
                if(Token.IsCancellationRequested)return new();
                var candidates=installed().Where(p=>p.Official &&
                    CodexPackage.VersionAt(root,p.Path) is Version version && version>old &&
                    p.FullName==$"OpenAI.Codex_{version}_x64__2p2nqsd0c76g0").ToArray();
                if(candidates.Length!=1)return new(Reselect:true);
                selected=candidates[0].Path;
            }
            if(Token.IsCancellationRequested)return new();
            using var file=verify(selected,migrate);
            if(Token.IsCancellationRequested)return new();
            if(file==null)return new(Reselect:true);
            var limits=await read(file,Token);
            if(Token.IsCancellationRequested)return new();
            if(!migrate)return new(limits);
            return limits!=null&&!limits.NeedsUpdate(DateTimeOffset.Now)
                ? new(limits,selected) : new(Reselect:true);
        }
        catch(Exception) {return new(Reselect:!Token.IsCancellationRequested);}
    }
}
