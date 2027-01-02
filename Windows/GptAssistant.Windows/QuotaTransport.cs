using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using GptAssistant.Core;

namespace GptAssistant.Windows;

internal static class QuotaTransport
{
    private const int Limit = 1024 * 1024;

    // One documented read-only JSON-RPC request, no shell and no PATH lookup.
    // Only the signed executable selected by the user may be launched.
    public static Task<CliQuotaResult> ReadAsync(CliAccess access, bool online, string path, bool includeAccountFingerprint)
    {
        string folder = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        return access.ReadAsync<FileStream>(online, path, folder.Length == 0 ? "" : Path.Combine(folder, "WindowsApps"),
            PublisherTrust.Missing, PublisherTrust.CurrentUserPackages, PublisherTrust.OpenQuotaCli,
            (file, token) => ReadVerifiedAsync(access, file, token, includeAccountFingerprint));
    }

    private static async Task<QuotaLimits?> ReadVerifiedAsync(CliAccess access, FileStream trust,
        CancellationToken revoked, bool includeAccountFingerprint)
    {
        using var timer = CancellationTokenSource.CreateLinkedTokenSource(revoked);
        timer.CancelAfter(TimeSpan.FromSeconds(8));
        var ct = timer.Token;
        Process? process = null;
        try
        {
            ct.ThrowIfCancellationRequested();
            var info = new ProcessStartInfo(trust.Name)
            {
                WorkingDirectory = Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                UseShellExecute = false, CreateNoWindow = true,
                RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true
            };
            info.ArgumentList.Add("app-server"); info.ArgumentList.Add("--listen"); info.ArgumentList.Add("stdio://");
            // A narrow operating-system environment prevents inherited provider
            // tokens, custom base URLs, plugin paths or CODEX_HOME overrides.
            // The official CLI owns its normal local signed-in account session.
            info.Environment.Clear();
            var windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            info.Environment["SystemRoot"] = windows;
            info.Environment["windir"] = windows;
            info.Environment["PATH"] = Path.Combine(windows, "System32") + ";" + windows;
            info.Environment["USERPROFILE"] = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            info.Environment["LOCALAPPDATA"] = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            info.Environment["APPDATA"] = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            info.Environment["TEMP"] = info.Environment["TMP"] = Path.GetTempPath();
            ct.ThrowIfCancellationRequested();
            process = access.Start(ct, () => Process.Start(info));
            if (process is null) return null;
            var running = process;
            using var cancel = ct.Register(() => Kill(running));
            // Drain stderr without retaining any contents. Never log RPC output.
            _ = Task.Run(async () =>
            {
                try
                {
                    byte[] discard = new byte[4096];
                    int total = 0, count;
                    while ((count = await running.StandardError.BaseStream.ReadAsync(discard.AsMemory(), ct)) > 0)
                    { total += count; if (total > Limit) { Kill(running); break; } }
                }
                catch { }
            });
            async Task Send(string json)
            {
                var bytes = Encoding.UTF8.GetBytes(json + "\n");
                await running.StandardInput.BaseStream.WriteAsync(bytes.AsMemory(), ct);
                await running.StandardInput.BaseStream.FlushAsync(ct);
            }
            await Send("{\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"gpt_assistant\",\"title\":\"GPT Assistant\",\"version\":\"1.1.0\"}}}");
            var buffer = new byte[4096];
            using var line = new MemoryStream();
            int readTotal = 0;
            bool initialized = false;
            while (readTotal < Limit)
            {
                int count = await running.StandardOutput.BaseStream.ReadAsync(buffer.AsMemory(0, Math.Min(buffer.Length, Limit - readTotal)), ct);
                if (count == 0) break;
                readTotal += count;
                for (int i = 0; i < count; i++)
                {
                    if (buffer[i] != 10) { line.WriteByte(buffer[i]); continue; }
                    string text = Encoding.UTF8.GetString(line.ToArray()); line.SetLength(0);
                    try
                    {
                        using var document = JsonDocument.Parse(text);
                        var obj = document.RootElement;
                        if (obj.ValueKind != JsonValueKind.Object || obj.TryGetProperty("method", out _) ||
                            !obj.TryGetProperty("id", out var val) || !val.TryGetInt32(out int id)) continue;
                        if (obj.TryGetProperty("error", out _) && id is 1 or 2) return null;
                        if (id == 1 && !initialized && obj.TryGetProperty("result", out _))
                        {
                            initialized = true;
                            await Send("{\"method\":\"initialized\"}");
                            await Send("{\"id\":2,\"method\":\"account/rateLimits/read\",\"params\":{}}");
                        }
                        else if (id == 2 && initialized) return QuotaRpc.Parse(text, DateTimeOffset.Now,includeAccountFingerprint);
                    }
                    catch (JsonException) { }
                }
            }
        }
        catch { }
        finally
        {
            if (process is not null)
            {
                try { process.StandardInput.Close(); } catch { }
                Kill(process);
                process.Dispose();
            }
        }
        return null;
    }

    private static void Kill(Process process)
    {
        try { if (!process.HasExited) process.Kill(entireProcessTree: true); } catch { }
    }
}

internal sealed class SessionPump : IDisposable
{
    private readonly CancellationTokenSource _stop = new();
    private readonly SessionReader _reader;
    private readonly bool _measureTokens;
    private readonly ConcurrentDictionary<string, byte> _pending = new(StringComparer.OrdinalIgnoreCase);
    private readonly SemaphoreSlim _ready = new(0);
    private readonly FileSystemWatcher _watcher;
    private readonly DateTimeOffset _enabledAt = DateTimeOffset.Now;
    private readonly Action<QuotaSnapshot?, SessionUpdate?> _result;
    private readonly Task _worker;
    private int _stopped, _refreshRequested;
    private long _lastRefresh = -60000;

    public SessionPump(string root, Action<QuotaSnapshot?, SessionUpdate?> result, bool measureTokens,TokenDisplayOptions? tokenDisplay=null)
    {
        _result = result;
        _measureTokens=measureTokens;
        _reader = new SessionReader(root, enabled: true, measureTokens: measureTokens, tokenDisplay:tokenDisplay);
        _watcher = new FileSystemWatcher(root, "rollout-*.jsonl") { IncludeSubdirectories = true,
            NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.Size };
        _watcher.Changed += (_, e) => Enqueue(e.FullPath);
        _watcher.Created += (_, e) => Enqueue(e.FullPath);
        _watcher.Renamed += (_, e) => { Enqueue(e.OldFullPath); Enqueue(e.FullPath); };
        _watcher.Deleted += (_, e) => Enqueue(e.FullPath);
        _watcher.EnableRaisingEvents = true;
        _worker = Task.Run(WorkAsync);
    }

    private void Enqueue(string path)
    {
        if (_stop.IsCancellationRequested || _pending.Count >= 512) return;
        if (_pending.TryAdd(path, 0)) { try { _ready.Release(); } catch (ObjectDisposedException) { } }
    }

    public void RequestRefresh()
    {
        if(Volatile.Read(ref _stopped)!=0 || Environment.TickCount64-Interlocked.Read(ref _lastRefresh)<60000) return;
        if(Interlocked.Exchange(ref _refreshRequested,1)==0)
            try { _ready.Release(); } catch(ObjectDisposedException) { }
    }

    private void RefreshHistory(CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        Interlocked.Exchange(ref _lastRefresh,Environment.TickCount64);
        var recent=_reader.RecentQuota(DateTimeOffset.Now);
        if(!ct.IsCancellationRequested)_result(recent,null);
    }

    private void ReconcileLiveTokens(CancellationToken ct,bool discover)
    {
        ct.ThrowIfCancellationRequested();
        foreach(var result in discover?_reader.ReconcileRecent(_enabledAt,DateTimeOffset.Now):_reader.ReconcileActive(_enabledAt))
        {
            ct.ThrowIfCancellationRequested();
            _result(result.Quota,result);
        }
    }

    private async Task WorkAsync()
    {
        var ct = _stop.Token;
        try
        {
            ct.ThrowIfCancellationRequested();
            RefreshHistory(ct);
            long lastReconcile=Environment.TickCount64,lastActiveCheck=lastReconcile;
            if(_measureTokens)ReconcileLiveTokens(ct,discover:true);
            while (true)
            {
                if(_measureTokens)
                {
                    long tick=Environment.TickCount64;
                    long waitForDiscovery=15000-(tick-lastReconcile);
                    long waitForActive=_reader.HasActiveTokens?2000-(tick-lastActiveCheck):15000;
                    int wait=(int)Math.Clamp(Math.Min(waitForDiscovery,waitForActive),0,15000);
                    await _ready.WaitAsync(wait,ct);
                }
                else await _ready.WaitAsync(ct);
                if(Interlocked.Exchange(ref _refreshRequested,0)!=0 &&
                    Environment.TickCount64-Interlocked.Read(ref _lastRefresh)>=60000) RefreshHistory(ct);
                foreach (var p in _pending.Keys)
                {
                    ct.ThrowIfCancellationRequested();
                    if (!_pending.TryRemove(p, out _)) continue;
                    var result = _reader.ReadChanged(p, _enabledAt);
                    if (!ct.IsCancellationRequested) _result(result.Quota, result);
                }
                if(_measureTokens&&Environment.TickCount64-lastReconcile>=15000)
                {
                    lastReconcile=Environment.TickCount64;
                    ReconcileLiveTokens(ct,discover:true);
                    lastActiveCheck=Environment.TickCount64;
                }
                else if(_measureTokens&&_reader.HasActiveTokens&&Environment.TickCount64-lastActiveCheck>=2000)
                {
                    lastActiveCheck=Environment.TickCount64;
                    ReconcileLiveTokens(ct,discover:false);
                }
            }
        }
        catch (Exception) { }
        finally { _reader.Dispose(); }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _stopped, 1) != 0) return;
        _watcher.EnableRaisingEvents = false;
        _watcher.Dispose();
        _stop.Cancel();
        _reader.Revoke();
        _pending.Clear();
        _ = _worker.ContinueWith(_ => { _ready.Dispose(); _stop.Dispose(); }, TaskScheduler.Default);
    }
}
