using System.Diagnostics;
using GptAssistant.Core;

if(!OperatingSystem.IsWindows()||UpdateManifest.PinnedKey.Length!=65)return 2;
if(args.Length!=5||!int.TryParse(args[1],out int pid)||!long.TryParse(args[2],out long ticks)||
   ReleaseVersion.Parse(args[3]) is not ReleaseVersion current||ReleaseVersion.Parse(args[4]) is not ReleaseVersion target||
   target.CompareTo(current)<=0)return 2;
string stage;
try{stage=WindowsUpdateTrust.Stage(args[0]);PortableUpdate.RequireDirectory(stage);}catch{return 2;}
if(Environment.ProcessPath is not string exe||!PortableUpdate.SamePath(exe,Path.Combine(stage,WindowsUpdateTrust.WorkerName)))return 2;
string managed=PortableUpdate.ManagedDirectory(WindowsUpdateTrust.LocalData),original=PortableUpdate.Executable(managed);
string lockPath=Path.Combine(PortableUpdate.UpdatesDirectory(WindowsUpdateTrust.LocalData),"transaction.lock");
FileStream? transactionLock=null;
bool oldExited=false,committed=false,success=false;
try
{
    transactionLock=new FileStream(lockPath,FileMode.OpenOrCreate,FileAccess.ReadWrite,FileShare.None);
    PortableUpdate.RequireDirectory(managed);
    using var old=Process.GetProcessById(pid);
    string? path=old.MainModule?.FileName;
    if(path is null||!PortableUpdate.SamePath(path,original)||old.StartTime.ToUniversalTime().Ticks!=ticks||
       !WindowsUpdateTrust.Identity(original,current,WindowsUpdateTrust.Platform)||!WindowsUpdateTrust.Authenticode(original)||
       !WindowsUpdateTrust.Authenticode(exe))throw new InvalidDataException("Installed process identity mismatch");
    string candidate=PortableUpdate.Prepare(stage,current,target,UpdateManifest.PinnedKey.ToArray(),WindowsUpdateTrust.Platform);
    string newExe=PortableUpdate.Executable(candidate),newWorker=WindowsUpdateTrust.Worker(candidate);
    if(!WindowsUpdateTrust.Identity(newExe,target,WindowsUpdateTrust.Platform)||!WindowsUpdateTrust.Authenticode(newExe)||
       !WindowsUpdateTrust.Identity(newWorker,target,WindowsUpdateTrust.Platform)||!WindowsUpdateTrust.Authenticode(newWorker))
        throw new InvalidDataException("Candidate publisher/version/architecture not trusted by Windows");
    File.WriteAllText(Path.Combine(stage,"worker-ready"),"ready");
    if(!old.WaitForExit(60000))throw new IOException("Old process did not exit; original preserved");
    oldExited=true;
    if(!File.Exists(Path.Combine(stage,"commit-update"))||File.Exists(Path.Combine(stage,"cancel")))throw new OperationCanceledException("Update not committed or cancelled");
    committed=true;
    if(!WindowsUpdateTrust.Identity(original,current,WindowsUpdateTrust.Platform))throw new InvalidDataException("Installation changed while waiting");
    string backup=Path.Combine(stage,"backup"),failed=Path.Combine(stage,"failed");
    File.WriteAllText(Path.Combine(stage,"transaction-state"),"swap");
    PortableUpdate.Swap(managed,candidate,backup,failed,StartAndConfirm,()=>{});
    success=true;
    File.WriteAllText(Path.Combine(stage,"activity-result"),"success");
    return 0;
}
catch(Exception error)
{
    try{File.WriteAllText(Path.Combine(stage,"activity-result"),"failure: "+error.Message);}catch{}
    // If the old process exited and replacement never commenced, restore its
    // normal run without starting a candidate or a different executable.
    if(oldExited&&committed&&!success&&WindowsUpdateTrust.Identity(original,current,WindowsUpdateTrust.Platform))RestartOriginal();
    return 1;
}
finally
{
    if(transactionLock is not null)
    foreach(string name in new[]{"verified","validated"})
    {
        try{string dir=Path.Combine(stage,name);if(Directory.Exists(dir))Directory.Delete(dir,true);}catch{}
    }
    transactionLock?.Dispose();
}
bool StartAndConfirm(string executable)
{
    if(File.Exists(Path.Combine(stage,"application-ready")))throw new InvalidDataException("Stale startup marker");
    var start=new ProcessStartInfo(executable){UseShellExecute=false,WorkingDirectory=managed};
    start.ArgumentList.Add("--update-ready");start.ArgumentList.Add(args[0]);
    using var process=Process.Start(start);
    if(process is null)return false;
    try
    {
        for(int i=0;i<80;i++)
        {
            if(process.HasExited)return false;
            if(File.Exists(Path.Combine(stage,"application-ready")))return true;
            Thread.Sleep(250);
        }
        return false;
    }
    finally
    {
        if(!File.Exists(Path.Combine(stage,"application-ready"))&&!process.HasExited)
        {
            process.Kill();process.WaitForExit(10000);
        }
    }
}
void RestartOriginal()
{
    try
    {
        if(WindowsUpdateTrust.Identity(original,current,WindowsUpdateTrust.Platform))
            Process.Start(new ProcessStartInfo(original){UseShellExecute=false,WorkingDirectory=managed})?.Dispose();
    }
    catch{}
}
