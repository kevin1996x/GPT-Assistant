using System;
using System.Diagnostics;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;
using GptAssistant.Core;

namespace GptAssistant.Windows;

// Deliberately separate release/lifecycle functionality from quota/session data.
// This 1.4 release checks stable releases and stages authenticated downloads
// for user-controlled installation; no unsigned executable is launched.
internal sealed partial class AppController
{
    private readonly DispatcherTimer _updateTimer=new(DispatcherPriority.Background){Interval=TimeSpan.FromMinutes(30)};
    private readonly DispatcherTimer _desktopTimer=new(DispatcherPriority.Background){Interval=TimeSpan.FromSeconds(3)};
    private readonly HostLifecycle _hostLifecycle=new();
    private CodexDesktopTracker? _desktopTracker;
    private DesktopObservation? _lastHostObservation;
    private int _desktopGeneration;
    private bool _desktopPolling,_releaseMenuDirty;
    private CancellationTokenSource? _updateRequest,_downloadRequest;
    private ReleaseVersion? _availableUpdate,_notifiedUpdate;
    private bool _manualUpdatePending,_updateFailed;
    private bool Following=>_settings.RuntimeMode==RunMode.FollowCodex;
    private static ReleaseVersion CurrentVersion
    {
        get
        {
            var v=typeof(Program).Assembly.GetName().Version??new Version(1,5,0);
            return new(v.Major,v.Minor,Math.Max(0,v.Build));
        }
    }
    private static bool CanVerifyDownload=>UpdateManifest.PinnedKey.Length==65&&UpdateManifest.PinnedKey[0]==4;

    private void ConfigureReleaseFeatures()
    {
        _updateTimer.Tick+=(_,_)=>CheckUpdate(false);
        _desktopTimer.Tick+=(_,_)=>PollDesktop();
        if(_settings.AutoCheckUpdates)
        {
            _updateTimer.Start();
            _app.Dispatcher.BeginInvoke(new Action(()=>CheckUpdate(false)));
        }
        ConfigureRunMode();
    }
    private void StopReleaseFeatures()
    {
        _updateTimer.Stop();_desktopTimer.Stop();
        _desktopGeneration++;
        var tracker=_desktopTracker;_desktopTracker=null;
        if(tracker is not null)_=Task.Run(tracker.Dispose);
        var update=_updateRequest;_updateRequest=null;update?.Cancel();
        var download=_downloadRequest;_downloadRequest=null;download?.Cancel();
    }
    private void ConfigureRunMode()
    {
        _desktopTimer.Stop();
        int generation=++_desktopGeneration;
        var previous=_desktopTracker;_desktopTracker=null;_desktopPolling=false;_lastHostObservation=null;_hostLifecycle.Reset();
        if(previous is not null)_=Task.Run(previous.Dispose);
        if(!Following&&!TaskStatistics)return; // no tracking without explicit mode or stats
        _desktopTracker=new CodexDesktopTracker();
        _desktopTimer.Start();
        _app.Dispatcher.BeginInvoke(new Action(()=>{if(generation==_desktopGeneration)PollDesktop();}));
    }
    private void SelectRunMode(string mode)
    {
        if(mode==_settings.RuntimeMode)return;
        var candidate=_settings with {RuntimeMode=RunMode.Normalize(mode)};
        if(!candidate.Save()){Notify("无法保存运行方式，保留原设置");return;}
        _settings=candidate;ConfigureRunMode();BuildMenus();
        if(!Following)Notify("独立运行：Codex 退出后保留桌宠和托盘。");
    }
    private async void PollDesktop()
    {
        if(_disposed||(!Following&&!TaskStatistics)||_desktopPolling||_desktopTracker is not CodexDesktopTracker tracker)return;
        int generation=_desktopGeneration;_desktopPolling=true;
        DesktopObservation state;
        try{state=await Task.Run(tracker.Observe);}
        catch{state=DesktopObservation.Unknown;}
        if(_disposed||generation!=_desktopGeneration)return;
        _desktopPolling=false;
        if(_lastHostObservation!=state)
        {
            if(Following&&state==DesktopObservation.Unknown)Notify("无法核验 Codex 桌面进程，RemiMate 保留运行。");
            else if(Following&&state==DesktopObservation.Absent&&_lastHostObservation is null)Notify("未检测到官方 Codex 桌面进程，等待其启动。");
            if(TaskStatistics&&state==DesktopObservation.Absent&&_lastHostObservation!=null)
            {ConfigureSessions(resetHistory:false);_releaseMenuDirty=true;RefreshCard();}
            _lastHostObservation=state;
        }
        if(_hostLifecycle.ShouldExit(_settings.RuntimeMode,state,MonotonicNow))_app.Shutdown();
    }

    private string UpdateMenuLabel()=>_downloadRequest is not null?"正在验签下载…":_updateRequest is not null?"正在检查更新…":
        _availableUpdate is ReleaseVersion v&&!_updateFailed?$"检查更新（v{v} 可用）":"检查更新";
    private void ToggleAutomaticUpdates()
    {
        bool enable=!_settings.AutoCheckUpdates;
        if(enable&&!Confirm("启用后每日最多一次访问 GitHub 官方项目检查稳定版。不发送会话、额度或账号数据，不自动执行安装包。可随时关闭。"))return;
        var candidate=_settings with {AutoCheckUpdates=enable};
        bool saved=candidate.Save();
        if(!PrivacyPreferenceWrite.Apply(saved,enable)){Notify("无法保存更新设置，未开启自动检查");return;}
        _settings=candidate;
        if(!saved)Notify("自动检查更新已在本次关闭，但未能保存；重启后请检查设置");
        if(enable){_updateTimer.Start();CheckUpdate(false);}
        else
        {
            _updateTimer.Stop();
            if(!_manualUpdatePending)
            {
                var pending=_updateRequest;_updateRequest=null;pending?.Cancel();
            }
        }
        _releaseMenuDirty=true;
    }
    private async void CheckUpdate(bool manual)
    {
        if(_disposed||_downloadRequest is not null)return;
        long now=DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        if(!manual&&!UpdateCheckPolicy.ShouldCheck(_settings.AutoCheckUpdates,_settings.LastUpdateCheckUnix,now))return;
        if(_updateRequest is not null){if(manual)_manualUpdatePending=true;return;}
        // Avoid repeated public requests from repeated manual clicks. A recent
        // successful result can be displayed again without networking.
        if(manual&&_settings.LastUpdateCheckUnix>0&&now>=_settings.LastUpdateCheckUnix&&now-_settings.LastUpdateCheckUnix<60)
        {
            if(_availableUpdate is not null&&!_updateFailed)PresentUpdateResult();
            else Notify("刚刚已尝试检查更新，请稍后再试。");
            return;
        }
        var candidate=_settings with {LastUpdateCheckUnix=now};
        if(!candidate.Save()){Notify("无法保存检查时间，此次未联网");return;}
        _settings=candidate;
        var cancellation=new CancellationTokenSource();
        _updateRequest=cancellation;_manualUpdatePending=manual;_releaseMenuDirty=true;
        ReleaseVersion? found=null;bool failed=false;
        try{found=await UpdateRelease.CheckAsync(cancellation.Token);}
        catch(Exception){failed=true;}
        if(_disposed||!ReferenceEquals(_updateRequest,cancellation)){cancellation.Dispose();return;}
        bool show=_manualUpdatePending;_manualUpdatePending=false;_updateRequest=null;cancellation.Dispose();
        _updateFailed=failed;
        if(!failed)_availableUpdate=found is ReleaseVersion version&&version.CompareTo(CurrentVersion)>0?version:null;
        _releaseMenuDirty=true;
        if(show)PresentUpdateResult();
        else if(!failed&&_availableUpdate is ReleaseVersion target&&target!=_notifiedUpdate)
        {
            _notifiedUpdate=target;
            Notify($"发现稳定版 v{target}，右键「软件更新」查看。");
        }
    }
    private MessageBoxResult ShowUpdateDialog(string message,string title,MessageBoxButton buttons,
        MessageBoxImage image,MessageBoxResult defaultResult=MessageBoxResult.None)
        =>_modal.Run(()=>MessageBox.Show(message,title,buttons,image,defaultResult),ExtendVisibleCard);

    private void PresentUpdateResult()
    {
        if(!_updateFailed&&_availableUpdate is null)
        {
            ShowUpdateDialog("未发现更高稳定版，当前 v"+CurrentVersion+"。","RemiMate · 软件更新",MessageBoxButton.OK,MessageBoxImage.Information);
            return;
        }
        if(!_updateFailed&&_availableUpdate is ReleaseVersion target&&CanVerifyDownload)
        {
            var selected=ShowUpdateDialog("发现 v"+target+"。当前为"+AppEdition.Label+"。是否验证发布签名并下载同版本类型到本机更新目录？完成后由你手动安装，不自动运行文件。",
                "RemiMate · 软件更新",MessageBoxButton.YesNo,MessageBoxImage.Information,MessageBoxResult.No);
            if(selected==MessageBoxResult.Yes){DownloadVerified(target);return;}
            return;
        }
        string message=_updateFailed?"暂时无法检查更新，可稍后重试。":
            "发现新版本 v"+_availableUpdate+"；当前 v"+CurrentVersion+"。尚未配置可信发布验签公钥，安全下载不可用。";
        if(ShowUpdateDialog(message+"\n是否打开 GitHub 官方发布页？","RemiMate · 软件更新",MessageBoxButton.YesNo,MessageBoxImage.Information,MessageBoxResult.No)==MessageBoxResult.Yes)
        {
            try{Process.Start(new ProcessStartInfo(UpdateRelease.Web.AbsoluteUri){UseShellExecute=true});}
            catch{Notify("无法打开官方发布页，请稍后重试。");}
        }
    }
    private async void DownloadVerified(ReleaseVersion target)
    {
        if(_disposed||_downloadRequest is not null||!CanVerifyDownload)return;
        var cancellation=new CancellationTokenSource();_downloadRequest=cancellation;_releaseMenuDirty=true;
        string? stage=null,verifiedArchive=null;bool verified=false,safetyPending=false;
        try
        {
            string id=WindowsUpdateTrust.CreateStage();stage=WindowsUpdateTrust.Stage(id);
            string archive=await UpdatePreparation.PrepareOfficialAsync(target,CurrentVersion,0,AppEdition.Platform,stage,cancellation.Token);
            cancellation.Token.ThrowIfCancellationRequested();
            if(_disposed||!ReferenceEquals(_downloadRequest,cancellation))return;
            safetyPending=true;
            await Task.Run(()=>{
                PortableUpdate.ValidateManualArchive(archive,target,AppEdition.Platform,cancellation.Token);
                cancellation.Token.ThrowIfCancellationRequested();
                if(!WindowsUpdateTrust.TryMarkInternetZone(archive))throw new InvalidDataException("Windows internet zone marker unavailable");
            },cancellation.Token);
            cancellation.Token.ThrowIfCancellationRequested();
            if(_disposed||!ReferenceEquals(_downloadRequest,cancellation))return;
            safetyPending=false;verified=true;verifiedArchive=archive;
            ShowUpdateDialog("发布签名、文件 SHA-256、ZIP结构和Windows互联网安全标记已验证。确定后打开已验证 ZIP。退出旧版 → 全部解压到新目录 → 启动新版。旧目录及外置设置保留；若曾开启登录启动，请在新版右键重新启用并确认替换旧路径。请遵循 Windows 安全提示。",
                "RemiMate · 软件更新",MessageBoxButton.OK,MessageBoxImage.Information);
            // Open only the verified ZIP in the Windows shell; never launch
            // anything from the archive, an installer, or an unsigned worker.
            cancellation.Token.ThrowIfCancellationRequested();
            if(_disposed||!ReferenceEquals(_downloadRequest,cancellation))return;
            verified=false;safetyPending=true;
            await Task.Run(()=>{
                UpdatePreparation.RecheckOfficial(archive,target,CurrentVersion,AppEdition.Platform,cancellation.Token);
                if(!WindowsUpdateTrust.HasInternetZone(archive))throw new InvalidDataException("Internet zone disappeared before opening");
            },cancellation.Token);
            cancellation.Token.ThrowIfCancellationRequested();
            if(_disposed||!ReferenceEquals(_downloadRequest,cancellation))return;
            safetyPending=false;verified=true;
            var explorer=new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),"explorer.exe")){UseShellExecute=false};
            explorer.ArgumentList.Add(archive);Process.Start(explorer)?.Dispose();
        }
        catch
        {
            if(!_disposed)
            {
                if(verified&&verifiedArchive is not null)
                    ShowUpdateDialog("验签下载完成，但未能打开 ZIP。可在资源管理器手动打开：\n"+verifiedArchive,"RemiMate · 软件更新",MessageBoxButton.OK,MessageBoxImage.Information);
                else if(safetyPending)
                {
                    var choice=ShowUpdateDialog("已拒绝打开软件包：未通过安全ZIP结构、主程序版本/架构或Windows互联网安全标记检查。未安装任何文件。是否改用GitHub官方发布页，由浏览器下载？",
                        "RemiMate · 软件更新",MessageBoxButton.YesNo,MessageBoxImage.Warning,MessageBoxResult.No);
                    if(choice==MessageBoxResult.Yes)
                        try{Process.Start(new ProcessStartInfo(UpdateRelease.Web.AbsoluteUri){UseShellExecute=true});}catch{Notify("无法打开官方发布页，请稍后重试。");}
                }
                else if(AppEdition.Lite)
                    ShowUpdateDialog("未找到可验证的轻量版更新，或签名 / 下载检查失败。不会自动下载完整版或安装运行时。请稍后重试，或在 GitHub 官方发布页自行选择软件包。","RemiMate · 软件更新",MessageBoxButton.OK,MessageBoxImage.Warning);
                else Notify("未完成签名验证或下载，未执行任何安装包。");
            }
        }
        finally
        {
            if(!verified&&stage is not null)try{PortableUpdate.RequireDirectory(stage);Directory.Delete(stage,true);}catch{}
            if(ReferenceEquals(_downloadRequest,cancellation))_downloadRequest=null;
            cancellation.Dispose();_releaseMenuDirty=true;
        }
    }
}
