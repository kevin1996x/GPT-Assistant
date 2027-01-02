using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using GptAssistant.Core;

namespace GptAssistant.Windows;

/// Tracks verified desktop process lifetime by process handle and signed
/// executable identity, independent of window visibility or native calibration.
internal sealed class CodexDesktopTracker : IDisposable
{
    private sealed record Tracked(Process Process,DateTime Started,FileStream Executable);
    private readonly object _gate=new();
    private readonly Dictionary<int,Tracked> _tracked=new();
    private bool _disposed;
    public DesktopObservation Observe()
    {
        lock(_gate)
        {
            if(_disposed)return DesktopObservation.Unknown;
            bool unknown=false;
            foreach(var pair in _tracked.ToArray())
            {
                try {if(!pair.Value.Process.HasExited && pair.Value.Process.StartTime==pair.Value.Started)continue;}
                catch {unknown=true;continue;}
                pair.Value.Executable.Dispose();pair.Value.Process.Dispose();_tracked.Remove(pair.Key);
            }
            int session;
            try {using var self=Process.GetCurrentProcess();session=self.SessionId;}
            catch {return DesktopObservation.Unknown;}
            foreach(string name in new[]{"Codex","ChatGPT"})
            {
                Process[] candidates;
                try{candidates=Process.GetProcessesByName(name);}catch{unknown=true;continue;}
                foreach(var process in candidates)
                {
                    FileStream? verified=null;bool keep=false;
                    try
                    {
                        if(process.SessionId!=session||_tracked.ContainsKey(process.Id)||process.HasExited)continue;
                        var started=process.StartTime;_=process.SafeHandle;
                        string? path=process.MainModule?.FileName;
                        verified=PublisherTrust.OpenVerifiedCodexDesktop(path,out bool candidate);
                        if(verified is null){unknown|=candidate;continue;}
                        // Retain a handle to the actual running process; PID reuse
                        // cannot be mistaken for continued life of this instance.
                        _=process.SafeHandle;
                        if(process.HasExited||process.StartTime!=started||!string.Equals(process.MainModule?.FileName,verified.Name,StringComparison.OrdinalIgnoreCase))continue;
                        _tracked.Add(process.Id,new Tracked(process,started,verified));keep=true;verified=null;
                    }
                    catch{unknown=true;}
                    finally{verified?.Dispose();if(!keep)process.Dispose();}
                }
            }
            // A handle that cannot be verified live is not an absence proof.
            bool alive=false;
            foreach(var entry in _tracked.Values)
            {
                try{alive|=!entry.Process.HasExited&&entry.Process.StartTime==entry.Started;}catch{unknown=true;}
            }
            return alive?DesktopObservation.Verified:unknown?DesktopObservation.Unknown:DesktopObservation.Absent;
        }
    }
    public void Dispose()
    {
        lock(_gate)
        {
            if(_disposed)return;_disposed=true;
            foreach(var value in _tracked.Values){value.Executable.Dispose();value.Process.Dispose();}
            _tracked.Clear();
        }
    }
}
