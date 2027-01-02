using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using GptAssistant.Core;
using Forms = System.Windows.Forms;

namespace GptAssistant.Windows;

internal sealed partial class AppController
{
    private Window? _ipWindow, _noticeWindow;
    private readonly IPCheckClient _ipClient = new();

    private static Window DetailWindow(AppSettings settings,string title, out StackPanel panel)
    {
        var window = new ToolPanelWindow { Title="RemiMate · "+title, Width=540, Height=426,
            MinWidth=415, MinHeight=290, WindowStartupLocation=WindowStartupLocation.CenterScreen };
        var colors=PanelColors.Apply(window,settings.Theme,settings.Profile);
        panel=new StackPanel { Margin=new Thickness(22,16,22,18) };
        panel.Children.Add(new TextBlock { Text=title, Foreground=colors.Accent, FontSize=19, FontWeight=FontWeights.SemiBold });
        window.Content=new ScrollViewer {Content=panel,VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
        return window;
    }

    private static TextBlock Paragraph(StackPanel panel,string text="")
    {
        var label=new TextBlock {Text=text,TextWrapping=TextWrapping.Wrap,FontSize=14,
            Margin=new Thickness(0,10,0,4),LineHeight=22};
        panel.Children.Add(label);
        return label;
    }

    private static Button AddButton(Panel panel,string text,RoutedEventHandler? handler=null)
    {
        var button=new Button {Content=text,Padding=new Thickness(12,5,12,5),
            Margin=new Thickness(0,8,8,0),HorizontalAlignment=HorizontalAlignment.Left};
        if (handler!=null) button.Click+=handler;
        panel.Children.Add(button);
        return button;
    }

    private void OpenIPCheck()
    {
        if (_disposed) return;
        if (_ipWindow is {} open) {RaiseExistingPanel(open);return;}
        _ipWindow=CreateIPPanel(_settings,new IPCheckPanelState(),()=>!_disposed,
            (window,message,title)=>_modal.Run(()=>MessageBox.Show(window,message,title,MessageBoxButton.YesNo,
                MessageBoxImage.Question,MessageBoxResult.No),ExtendVisibleCard)==MessageBoxResult.Yes,
            token=>_ipClient.CheckAsync(true,token),
            (window,value)=>{try {Clipboard.SetText(value);} catch { _modal.Run(()=>MessageBox.Show(window,"复制失败"),ExtendVisibleCard); }});
        _ipWindow.Closed+=(_,_)=>_ipWindow=null;
        _ipWindow.Show();
    }

    internal static Window CreateIPPanel(AppSettings settings,IPCheckPanelState state,Func<bool> enabled,
        Func<Window,string,string,bool> confirm,Func<CancellationToken,Task<IPCheckResult>> query,
        Action<Window,string> copyAddress)
    {
        var window=DetailWindow(settings,"检测出口 IP",out var panel);
        state.Open();
        const string consent="本次会向 IPQuery 发送一次 HTTPS 请求。服务端会看到请求的出口 IP，留存情况未知。不会上传账号或用量，也不保存查询历史。此结果不代表 Codex 的出口或账号风险。";
        Paragraph(panel,"不代表 Codex 实际出口；低风险不保证安全。");
        PanelInformation.Add(panel,"IPQuery 检测说明",consent+"\n风险值越高，第三方标记的风险越高；未匹配不等于不存在。ProdClub TRUST、机器人及滥用不是此数据源的指标，不能换算。",new PanelColors(QuotaCard.Dark(settings.Theme),settings.Profile=="remielle"));
        var address=Paragraph(panel,"尚未检测");
        var buttons=new WrapPanel();
        panel.Children.Add(buttons);
        var check=AddButton(buttons,"检测…");
        var reveal=AddButton(buttons,"显示");
        var copy=AddButton(buttons,"复制…",(_,_)=>{
            bool consented=enabled() && confirm(window,"复制完整 IP？系统剪贴板可能保留、同步或共享内容。","复制 IP");
            if (state.AddressForCopy(consented) is string value)
                copyAddress(window,value);
        });
        AddButton(buttons,"取消并清除",(_,_)=>window.Close());
        var details=Paragraph(panel);
        CancellationTokenSource? pending=null;
        check.Click+=Check;
        reveal.Click+=(_,_)=>{state.ToggleReveal();Render();};
        window.Closed+=(_,_)=>{
            state.Close();
            pending?.Cancel();
            address.Text=details.Text="";
        };
        Render();
        return window;

        void Render()
        {
            static string Flag(bool? value)=>IPCheckPresentation.Flag(value);
            check.IsEnabled=state.Phase!=IPPanelPhase.Checking;
            reveal.IsEnabled=copy.IsEnabled=state.Result!=null;
            reveal.Content=state.IsRevealed?"隐藏":"显示";
            details.Text="";
            if (state.Result is not {} r)
            {
                if (state.Phase==IPPanelPhase.Idle) address.Text="尚未检测";
                return;
            }
            address.Text=state.DisplayAddress;
            const string u="未知";
            details.Text=$"IPQuery（独立来源） · {r.CheckedAt.ToLocalTime():g} · {r.Family}\n"+
                $"估计地区  {r.Country??u} / {r.Region??u} / {r.City??u}\n"+
                $"ASN  {r.Asn?.ToString()??u}   运营商  {r.Isp??u}\n组织  {r.Organization??u}   网络类型  {IPCheckPresentation.Network(r.NetworkType)}\n"+
                $"VPN {Flag(r.Vpn)}   代理 {Flag(r.Proxy)}   Tor {Flag(r.Tor)}   移动 {Flag(r.Mobile)}   数据中心 {Flag(r.Datacenter)}\n"+
                $"IPQuery 风险指标  {IPCheckPresentation.Risk(r.RiskScore)}\nProdClub TRUST、机器人、滥用：未知";
        }

        async void Check(object sender,RoutedEventArgs args)
        {
            if (!enabled() || !state.IsOpen || state.Phase==IPPanelPhase.Checking) return;
            if (!confirm(window,consent,"确认本次检测"))
            { window.Close();return; }
            if (!enabled() || state.Begin(true) is not Guid ticket) return;
            using var request=pending=new CancellationTokenSource();
            address.Text="正在检测…";
            Render();
            try
            {
                var result=await query(request.Token);
                if (state.Complete(ticket,result)) Render();
            }
            catch (Exception e)
            {
                if (!state.Fail(ticket)) return;
                address.Text=e is IPCheckException { Failure: IPCheckFailure.Throttled }
                    ? "请求受限，请稍后手动重试" : "检测失败，结果未知";
                Render();
            }
            finally { pending=null; }
        }
    }

    private readonly DispatcherTimer _noticeTimer=new();
    private CancellationTokenSource? _noticeRequest;
    private ResetNoticeState _noticeState=new();
    private ResetNotice? _latest;
    private ResetNoticeArchive? _noticeArchive;
    private string _noticeStatus="尚未查询";
    private DateTimeOffset? _lastNoticeAttempt;
    private int _failures;
    private bool _noticesRunning,_noticeCacheLoaded,_noticeManualRequest;
    private static string NoticePath=>Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"GPT Assistant","notices.json");
    private sealed record NoticeCache(ResetNoticeState State,DateTimeOffset Next,int Failures,DateTimeOffset? LastAttempt=null,ResetNotice? Latest=null,ResetNoticeArchive? Archive=null);

    private void ToggleResetNotices()
    {
        bool enable=!_settings.Statistics.ResetNotices;
        if (enable && !Confirm("启用后，运行期间每隔至少 20 分钟访问 NextReset 独立公告源，对方会看到出口 IP。仅根据 Tibo 公开原帖发送系统通知，不上传账号或用量，不使用重置次数。22:00–09:00 静默。")) return;
        SetStatistics(_settings.Statistics with {ResetNotices=enable});
    }

    private bool ManualNoticeGranted=>_settings.EffectiveResetNoticeQuery;
    private bool NoticeAllowed(bool manual)=>ResetNoticeManualConsent.Allowed(manual,
        _settings.ResetNoticeQueryAuthorized,_settings.ResetNoticeQueryConsentVersion,
        _noticesRunning&&_settings.Statistics.ResetNotices,_noticeWindow!=null);
    private bool EnsureManualNoticeConsent()
    {
        return ResetNoticeManualConsent.Ensure(_settings.ResetNoticeQueryAuthorized,_settings.ResetNoticeQueryConsentVersion,
            ()=>Confirm("查看公开重置公告？本功能仅访问 NextReset 独立公开源，对方会看到出口 IP。不上传账号、聊天或用量，不使用重置次数。确认后后续手动查看和查询无需重复确认，可在「数据与隐私 → 重置公告查询授权」撤销；不会开启自动提醒。"),
            ()=>{
                var next=_settings with {ResetNoticeQueryAuthorized=true,ResetNoticeQueryConsentVersion=ResetNoticeManualConsent.Version};
                if(!next.Save()){Notify("未能保存查询授权，不访问公告源");return false;}
                _settings=next;BuildMenus();return true;
            });
    }
    private void ToggleManualNoticeConsent()
    {
        if(!ManualNoticeGranted){EnsureManualNoticeConsent();return;}
        // Stop access immediately even if disk is temporarily unwritable.
        var next=_settings with {ResetNoticeQueryAuthorized=false,ResetNoticeQueryConsentVersion=0};
        _settings=next;
        var saved=next.Save();
        if(_noticeManualRequest)CancelNoticeRequest();
        _noticeWindow?.Close();
        if(!_noticesRunning)ClearNoticeMemory();
        BuildMenus();
        if(!saved)Notify("手动公告授权已在本次运行关闭，但未能保存；重启后请检查授权");
    }
    private void CancelNoticeRequest()
    {
        var pending=_noticeRequest;_noticeRequest=null;_noticeManualRequest=false;pending?.Cancel();
    }
    private void ClearNoticeMemory()
    {
        _latest=null;_noticeArchive=null;_noticeStatus="尚未查询";_noticeState=new();
        // Keep non-sensitive request cooldown across close/revoke even if disk failed.
        _noticeCacheLoaded=false;
    }
    private void StopNotices()
    {
        _noticesRunning=false;_noticeTimer.Stop();_noticeTimer.Tick-=NoticeTick;
        CancelNoticeRequest();_noticeWindow?.Close();ClearNoticeMemory();
    }
    private void LoadNoticeCache()
    {
        if(_noticeCacheLoaded)return;
        _noticeCacheLoaded=true;
        try
        {
            if (BoundedLocalText.Read(NoticePath,4*1024*1024) is string cacheJson &&
                JsonSerializer.Deserialize<NoticeCache>(cacheJson) is
                    { State: { Delivered:not null, Revisions:not null } } cache)
            {
                _noticeState=cache.State;
                int storedFailures=Math.Clamp(cache.Failures,0,4);
                var storedAttempt=cache.LastAttempt ?? (cache.Next > DateTimeOffset.MinValue.AddHours(3)
                    ? cache.Next.AddMinutes(-ResetNoticePollPolicy.IntervalMinutes(storedFailures,false)) : null);
                (_lastNoticeAttempt,_failures)=ResetNoticeManualConsent.MergeCooldown(_lastNoticeAttempt,_failures,storedAttempt,storedFailures);
                _latest=cache.Latest is {} item && ResetNoticeFeed.TrustedPost(item.Post) ? item : null;
                _noticeArchive=cache.Archive is {} archive&&archive.Valid(DateTimeOffset.Now)?archive:null;
                if (_lastNoticeAttempt.HasValue)
                    _noticeStatus=_failures>0?(_latest is null&&_noticeArchive is null?"查询失败":"查询失败 · 显示缓存"):"来源覆盖范围未知";
            }
        }
        catch { _noticeState=new(); }
    }
    private void ConfigureResetNotices()
    {
        if(_disposed)return;
        if(!_settings.Statistics.ResetNotices)
        {
            if(_noticesRunning)
            {
                _noticesRunning=false;_noticeTimer.Stop();_noticeTimer.Tick-=NoticeTick;
                if(_noticeRequest!=null&&!_noticeManualRequest)CancelNoticeRequest();
                if(_noticeWindow==null)ClearNoticeMemory();
                _refreshNotice?.Invoke();
            }
            return;
        }
        if(_noticesRunning)return;
        _noticesRunning=true;LoadNoticeCache();
        _noticeTimer.Interval=TimeSpan.FromMinutes(1);
        _noticeTimer.Tick+=NoticeTick;_noticeTimer.Start();
        _app.Dispatcher.BeginInvoke(new Action(()=>PollNotice(false)));
    }

    private bool SaveNotices()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(NoticePath)!);
            var temp=NoticePath+"."+Guid.NewGuid().ToString("N")+".tmp";
            try
            {
                File.WriteAllText(temp,JsonSerializer.Serialize(new NoticeCache(_noticeState,_lastNoticeAttempt?.AddMinutes(ResetNoticePollPolicy.IntervalMinutes(_failures,false))??DateTimeOffset.MinValue,_failures,_lastNoticeAttempt,_latest,_noticeArchive)));
                File.Move(temp,NoticePath,true);
                return true;
            }
            finally {File.Delete(temp);}
        }
        catch {return false;}
    }

    private void NoticeTick(object? sender,EventArgs args)=>PollNotice(false);
    private async void PollNotice(bool manual)
    {
        if (_disposed || _noticeRequest!=null || !NoticeAllowed(manual)) return;
        var nowUtc=DateTimeOffset.UtcNow;
        if (!ResetNoticePollPolicy.CanStart(_lastNoticeAttempt,_failures,nowUtc,manual))
            return;
        using var request=_noticeRequest=new CancellationTokenSource();_noticeManualRequest=manual;
        _lastNoticeAttempt=nowUtc;
        _refreshNotice?.Invoke();
        SaveNotices();
        ResetNoticeFeed? feed=null;
        try { request.Token.ThrowIfCancellationRequested();if(!NoticeAllowed(manual))return;feed=await ResetNoticeClient.FetchAsync(request.Token); }
        catch (System.Net.Http.HttpRequestException e) when (e.StatusCode==System.Net.HttpStatusCode.TooManyRequests)
        {if (request==_noticeRequest) _failures=4;}
        catch { /* Offline, timeout and cancellation never imply a reset. */ }
        if (_disposed || request!=_noticeRequest || !NoticeAllowed(manual)) return;
        _noticeRequest=null;_noticeManualRequest=false;
        var now=DateTimeOffset.Now;
        if (feed==null || feed.AsOf<_noticeState.NewestSnapshot)
        {
            _failures=Math.Min(4,_failures+1);
            _noticeStatus="查询失败"+(_latest is null&&_noticeArchive is null?"":" · 显示缓存");
            SaveNotices();
        }
        else
        {
            _failures=0;
            // Preserve historical last verified event if a fresh feed contains
            // no eligible records; this is not evidence of no reset.
            var newest=feed.Records.LastOrDefault(r=>(!_noticeState.Revisions.TryGetValue(r.Id,out int previous)||r.Revision>=previous));
            if (newest is {} fresh && (_latest is null || fresh.Published>=_latest.Published)) _latest=fresh;
            var archive=ResetNoticeArchive.Capture(feed,now,_noticeState.Revisions);
            if(archive is not null)_noticeArchive=archive;
            _noticeStatus="来源覆盖范围未知"+
                (newest is null&&_latest is not null?" · 当前无新增，显示缓存":"")+
                (archive is null&&_noticeArchive is not null?" · 统计使用上次有效缓存":"");
            var alerts=_noticeState.Evaluate(feed,now,_noticesRunning&&_settings.Statistics.ResetNotices&&now.Hour is >=9 and <22);
            if (SaveNotices() && _noticesRunning&&_settings.Statistics.ResetNotices&&alerts.LastOrDefault() is {} item)
            {
                _tray.ShowBalloonTip(5000,"RemiMate · 特殊额度重置公告",
                    $"{Stage(item)} · {alerts.Count} 条更新，原帖见「特殊额度重置公告」。",Forms.ToolTipIcon.Info);
            }
        }
        _refreshNotice?.Invoke();
    }

    private static string Stage(ResetNotice item)=>item.StageGroup switch
    { "announcement"=>"预告","confirmed"=>"已确认",_=>"逐步开放中" };
    private static string QueryTimeLabel(DateTimeOffset? value)=>value is DateTimeOffset time?
        time.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss",System.Globalization.CultureInfo.InvariantCulture):"—";
    private Action? _refreshNotice;
    private void OpenResetNotice()
    {
        if (_disposed||!EnsureManualNoticeConsent()) return;
        if (_noticeWindow is {} existing) {RaiseExistingPanel(existing);return;}
        LoadNoticeCache();
        _noticeWindow=CreateNoticePanel(_settings,()=> (_noticeStatus,_latest),
            post=>{if(ManualNoticeGranted)Process.Start(new ProcessStartInfo(post){UseShellExecute=true});},out _refreshNotice,()=>PollNotice(true),()=>_noticeArchive,readQueryTime:()=>_noticeState.LastSuccessfulCheck,
            queryState:()=> (_noticeRequest!=null,_lastNoticeAttempt?.AddMinutes(ResetNoticePollPolicy.IntervalMinutes(_failures,true))));
        _noticeWindow.Closed+=(_,_)=>{_refreshNotice=null;_noticeWindow=null;if(_noticeManualRequest)CancelNoticeRequest();if(!_noticesRunning)ClearNoticeMemory();};
        _noticeWindow.Show();PollNotice(true);
    }

    internal static Window CreateNoticePanel(AppSettings settings,Func<(string Status,ResetNotice? Latest)> read,
        Action<string> openPost,out Action refresh,Action? manualRefresh=null,Func<ResetNoticeArchive?>? readArchive=null,Func<DateTimeOffset>? clock=null,Func<DateTimeOffset?>? readQueryTime=null,
        Func<(bool Busy,DateTimeOffset? Available)>? queryState=null)
    {
        var window=DetailWindow(settings,"特殊额度重置公告",out var panel);
        window.Height=535;
        Paragraph(panel,"来源 NextReset（独立追踪）· Tibo @thsottiaux\n不代表此账号已重置，不消耗重置次数。");
        var colors=new PanelColors(QuotaCard.Dark(settings.Theme),settings.Profile=="remielle");
        PanelInformation.Add(panel,"已确认公开重置次数","今年从 1 月 1 日起；近 30 天含今天，可跨年。仅核验确认、重复不计；适用范围看原帖，重置卡为公开发放而非个人余额。公开记录可能不全；— 未查，0 无匹配确认。",colors);
        var summary=new TextBox {IsReadOnly=true,IsReadOnlyCaretVisible=true,TextWrapping=TextWrapping.Wrap,
            FontSize=13,Margin=new Thickness(0,2,0,8),Padding=new Thickness(0),
            Background=System.Windows.Media.Brushes.Transparent,Foreground=window.Foreground,BorderThickness=new Thickness(0),
            HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,VerticalScrollBarVisibility=ScrollBarVisibility.Disabled};
        System.Windows.Automation.AutomationProperties.SetName(summary,"公开重置统计");
        panel.Children.Add(summary);
        var label=new TextBox {IsReadOnly=true,IsReadOnlyCaretVisible=true,TextWrapping=TextWrapping.Wrap,
            FontSize=14,Margin=new Thickness(0,10,0,4),Padding=new Thickness(0),
            Background=System.Windows.Media.Brushes.Transparent,Foreground=window.Foreground,BorderThickness=new Thickness(0),
            HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,VerticalScrollBarVisibility=ScrollBarVisibility.Disabled};
        System.Windows.Automation.AutomationProperties.SetName(label,"公告正文与时间");
        panel.Children.Add(label);
        TextBox SelectableField(string name)
        {
            var part=new TextBox {IsReadOnly=true,IsReadOnlyCaretVisible=true,TextWrapping=TextWrapping.Wrap,FontSize=14,
                Padding=new Thickness(0),Background=System.Windows.Media.Brushes.Transparent,Foreground=window.Foreground,
                BorderThickness=new Thickness(0),HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,
                VerticalScrollBarVisibility=ScrollBarVisibility.Disabled};
            System.Windows.Automation.AutomationProperties.SetName(part,name);return part;
        }
        var forecastRow=new WrapPanel {Margin=new Thickness(0,0,0,3)};
        var expectedText=SelectableField("预计重置时间");
        forecastRow.Children.Add(expectedText);
        var countdown=new TextBlock {FontSize=12,FontWeight=FontWeights.SemiBold,Margin=new Thickness(8,0,0,0),
            VerticalAlignment=VerticalAlignment.Center,Visibility=Visibility.Collapsed};
        System.Windows.Automation.AutomationProperties.SetName(countdown,"预计重置时间倒计时");
        forecastRow.Children.Add(countdown);panel.Children.Add(forecastRow);
        var scope=SelectableField("公告范围");scope.Foreground=colors.Muted;scope.FontWeight=FontWeights.SemiBold;
        scope.Margin=new Thickness(0,0,0,3);panel.Children.Add(scope);
        var postText=SelectableField("原帖地址");postText.Foreground=colors.Muted;postText.FontSize=12;panel.Children.Add(postText);
        var queryRow=new StackPanel {Orientation=Orientation.Horizontal};
        panel.Children.Add(queryRow);
        var queryButton=manualRefresh is null?null:AddButton(queryRow,"手动查询",(_,_)=>manualRefresh());
        if(queryButton!=null)ToolTipService.SetShowOnDisabled(queryButton,true);
        var queryTime=new TextBox {IsReadOnly=true,IsReadOnlyCaretVisible=true,TextWrapping=TextWrapping.NoWrap,
            FontSize=12,VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(4,8,0,0),Padding=new Thickness(0),
            Background=System.Windows.Media.Brushes.Transparent,Foreground=colors.Muted,BorderThickness=new Thickness(0),
            HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,VerticalScrollBarVisibility=ScrollBarVisibility.Disabled};
        System.Windows.Automation.AutomationProperties.SetName(queryTime,"本次查询时间");
        queryRow.Children.Add(queryTime);
        void linkUnavailable()=>window.Title="RemiMate · 特殊额度重置公告（无法打开原帖）";
        var link=AddButton(panel,"打开 X 原帖",(_,_)=>{
            if (read().Latest is {} item && ResetNoticeFeed.TrustedPost(item.Post))
                try {openPost(item.Post);}
                catch { linkUnavailable(); }
        });
        var timer=new DispatcherTimer(DispatcherPriority.Background,window.Dispatcher){Interval=TimeSpan.FromSeconds(1)};
        bool closed=false,sleeping=false,powerSubscribed=false;
        static string Remaining(TimeSpan remaining)
        {
            long seconds=Math.Max(1,(long)Math.Ceiling(remaining.TotalSeconds));
            if(seconds>=86400)return $"{seconds/86400} 天 {seconds/3600%24} 小时 {seconds/60%60} 分";
            if(seconds>=3600)return $"{seconds/3600} 小时 {seconds/60%60} 分";
            if(seconds>=60)return $"{seconds/60} 分 {seconds%60} 秒";
            return $"{seconds} 秒";
        }
        void Timing()
        {
            if(closed)return;
            var latest=read().Latest;var now=clock?.Invoke()??DateTimeOffset.Now;
            var palette=PanelColors.Current(window)??colors;
            bool pending=latest?.StageGroup is "announcement" or "rollout";
            var expected=latest?.Expected;
            bool future=pending&&expected is DateTimeOffset timestamp&&timestamp>now;
            bool waiting=pending&&expected.HasValue&&!future;
            forecastRow.Visibility=latest is null?Visibility.Collapsed:Visibility.Visible;
            string value=latest is null?"":"预计重置时间 "+(expected is DateTimeOffset time?ResetNoticePresentation.LocalTime(time):"未说明");
            if(expectedText.Text!=value)expectedText.Text=value;
            // Range and expected time are a single visual state; when a
            // deadline elapses, both update on the same local timing tick.
            expectedText.Foreground=scope.Foreground=future?palette.Green:palette.Muted;
            expectedText.FontWeight=future?FontWeights.SemiBold:FontWeights.Normal;
            string remaining=future?"倒计时 "+Remaining(expected!.Value-now):waiting?"等待确认":"";
            if(countdown.Text!=remaining)countdown.Text=remaining;
            countdown.Foreground=future?palette.Green:palette.Yellow;
            countdown.Visibility=remaining.Length>0?Visibility.Visible:Visibility.Collapsed;
            // Do not poll sources or rebuild body while counting down. On a
            // delayed tick/resume, recalculate against the wall clock.
            if(future&&window.IsVisible&&!sleeping){if(!timer.IsEnabled)timer.Start();}
            else timer.Stop();
        }
        timer.Tick+=(_,_)=>Timing();
        void Power(object? sender,Microsoft.Win32.PowerModeChangedEventArgs args)
        {
            window.Dispatcher.BeginInvoke(new Action(()=>{
                if(closed)return;
                if(args.Mode==Microsoft.Win32.PowerModes.Suspend){sleeping=true;timer.Stop();}
                else if(args.Mode==Microsoft.Win32.PowerModes.Resume){sleeping=false;Timing();}
            }));
        }
        window.IsVisibleChanged+=(_,_)=>{
            if(window.IsVisible)
            {
                if(!powerSubscribed)
                {
                    try{Microsoft.Win32.SystemEvents.PowerModeChanged+=Power;powerSubscribed=true;}
                    catch(InvalidOperationException){}
                }
                Timing();
            }
            else timer.Stop();
        };
        window.Closed+=(_,_)=>{
            closed=true;timer.Stop();
            if(powerSubscribed)Microsoft.Win32.SystemEvents.PowerModeChanged-=Power;
        };
        refresh=()=>{
            var (status,latest)=read();
            var now=clock?.Invoke()??DateTimeOffset.Now;
            var archive=readArchive?.Invoke();
            if(queryButton!=null && queryState!=null)
            {
                var (busy,available)=queryState();
                queryButton.IsEnabled=!busy;
                queryButton.ToolTip=busy?"正在查询…":available>now?"可查询时间："+QueryTimeLabel(available):null;
            }
            var checkedAt=readQueryTime?.Invoke();
            string queryLabel=QueryTimeLabel(checkedAt);
            if(queryTime.Text!=queryLabel)queryTime.Text=queryLabel;
            static string Row(string title,ResetNoticeCounts? counts)=>
                title+"：总 "+(counts?.Total.ToString()??"—")+" 次 · 全员重置 "+(counts?.Global.ToString()??"—")+" · 重置卡 "+(counts?.Banked.ToString()??"—");
            var periods=archive is not null&&archive.Valid(now)?archive.Summarize(now):null;
            string statistics=Row("今年累计",periods?.Year)+"\n"+Row("近 30 天",periods?.Last30)+
                (periods is null?"":"\n源更新时间："+ResetNoticePresentation.LocalTime(archive!.DataAsOf)+
                    (status.Contains("缓存",StringComparison.Ordinal)&&checkedAt>archive.CheckedAt?"\n缓存查询："+QueryTimeLabel(archive.CheckedAt):""));
            if(summary.Text!=statistics)summary.Text=statistics;
            link.IsEnabled=latest!=null && ResetNoticeFeed.TrustedPost(latest.Post);
            link.ToolTip=latest is {} source?$"NextReset：原始来源已核验 · 修订 {source.Revision}；不代表账号到账":"暂无可核验来源";
            string content=status+"\n";
            if (latest is {} r)
            {
                string kind=r.Kind=="banked"?"储存重置次数":"全局额度重置";
                content+=$"{Stage(r)} · {kind}\n"+
                    $"公告发布时间 {ResetNoticePresentation.LocalTime(r.Published)}";
                string range=$"范围：{ResetNoticePresentation.Scope(r)}";
                if(scope.Text!=range)scope.Text=range;
                if(postText.Text!=r.Post)postText.Text=r.Post;
                scope.Visibility=postText.Visibility=Visibility.Visible;
            }
            else
            {
                content+="暂无可核验记录";
                scope.Text=postText.Text="";
                scope.Visibility=postText.Visibility=Visibility.Collapsed;
            }
            Timing();
            // Avoid stealing the selection on a redundant refresh.
            if(label.Text!=content)label.Text=content;
        };
        refresh();
        return window;
    }
}
