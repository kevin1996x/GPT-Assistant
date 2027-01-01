namespace GptAssistant.Core;

/// <summary>Persist only explicit consent; no permission is inferred from OS access.</summary>
public sealed record PrivacyOptions(bool Sessions=false, bool Online=false, bool Mouse=false, bool Screen=false);
public enum PrivacyFeature { Sessions, Online, Mouse, Screen }

/// <summary>Thread-safe opt-in leases. Revocation cancels the previously issued tokens.</summary>
public sealed class PrivacyGate : IDisposable
{
    private readonly object sync = new();
    private readonly Dictionary<PrivacyFeature, CancellationTokenSource> grants = new();
    private bool disposed;
    public bool IsAllowed(PrivacyFeature feature) { lock(sync) return !disposed && grants.ContainsKey(feature); }
    public CancellationToken Token(PrivacyFeature feature)
    {
        lock(sync) return !disposed && grants.TryGetValue(feature,out var source) ? source.Token : new CancellationToken(true);
    }
    public void Set(PrivacyFeature feature,bool allowed)
    {
        CancellationTokenSource? revoked=null;
        lock(sync)
        {
            ObjectDisposedException.ThrowIf(disposed,this);
            if(allowed) { if(!grants.ContainsKey(feature)) grants.Add(feature,new()); }
            else if(grants.Remove(feature,out var source)) revoked=source;
        }
        if(revoked is not null) { try {revoked.Cancel();} finally {revoked.Dispose();} }
    }
    public void Dispose()
    {
        CancellationTokenSource[] removed;
        lock(sync) { if(disposed) return; disposed=true;removed=grants.Values.ToArray();grants.Clear(); }
        foreach(var source in removed) {try {source.Cancel();} finally {source.Dispose();}}
    }
}
