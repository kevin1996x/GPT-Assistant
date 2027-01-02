using System;
using System.Diagnostics;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using GptAssistant.Core;

namespace GptAssistant.Windows;

internal sealed partial class AppController
{
    private readonly OfficialStatusMonitor _official=new();
    private readonly DispatcherTimer _officialTimer=new();
    private CancellationTokenSource? _officialRequest;
    private Window? _officialWindow;
    private Action? _refreshOfficial;
    private void ToggleOfficialStatus()
    {
        bool enabled=!_settings.OpenAIStatusReminders;
        if(enabled&&!Confirm("开启后，RemiMate 每 15 分钟自动查询一次 OpenAI 官方公开服务状态（对方会看到出口 IP），连续失败时会延长间隔。仅可靠状态变化时提醒。不读取账号或额度，初次查询不通知。是否启用？"))return;
        var next=_settings with {OpenAIStatusReminders=enabled};
        bool saved=next.Save();
        if(!PrivacyPreferenceWrite.Apply(saved,enabled)){Notify("无法保存服务状态设置，未开启后台提醒");return;}
        if(!saved)Notify("服务状态后台提醒已在本次关闭，但未能保存；重启后请检查设置");
        _settings=next;ConfigureOfficialStatus();BuildMenus();
    }
    private void ConfigureOfficialStatus()
    {
        if(_disposed)return;
        if(_official.Enabled!=_settings.OpenAIStatusReminders)
        {
            _officialRequest?.Cancel();_officialRequest=null;
            _official.SetEnabled(_settings.OpenAIStatusReminders);
        }
        if(_settings.OpenAIStatusReminders||_officialWindow is not null)
        {
            if(!_officialTimer.IsEnabled)
            {
                _officialTimer.Interval=TimeSpan.FromMinutes(1);
                _officialTimer.Tick+=OfficialTick;_officialTimer.Start();
            }
            if(_settings.OpenAIStatusReminders)PollOfficial(false);
        }
        else StopOfficialTimer();
        _refreshOfficial?.Invoke();
    }
    private void StopOfficialTimer(){_officialTimer.Stop();_officialTimer.Tick-=OfficialTick;}
    private void StopOfficialStatus()
    {
        StopOfficialTimer();_official.SetEnabled(false);_official.Cancel();
        var request=_officialRequest;_officialRequest=null;request?.Cancel();
    }
    private void OfficialTick(object? sender,EventArgs args)
    { _refreshOfficial?.Invoke();if(_settings.OpenAIStatusReminders)PollOfficial(false); }
    private async void PollOfficial(bool manual)
    {
        if(_disposed||_officialRequest is not null||_official.Begin(manual,DateTimeOffset.Now) is not Guid ticket)return;
        using var request=_officialRequest=new CancellationTokenSource();
        _refreshOfficial?.Invoke();
        OfficialStatusResult result=new(null,null);
        try{result=await OfficialStatusClient.FetchAsync(request.Token);}
        catch{ /* Failure never represents operational/recovery. */ }
        if(_disposed||!ReferenceEquals(_officialRequest,request))return;
        _officialRequest=null;
        var alerts=_official.Complete(ticket,result,DateTimeOffset.Now);
        if(_settings.OpenAIStatusReminders&&alerts.Count>0)
            _tray.ShowBalloonTip(5000,"RemiMate · OpenAI 服务状态",string.Join(" · ",alerts),System.Windows.Forms.ToolTipIcon.Info);
        _refreshOfficial?.Invoke();
    }
    private void OpenOfficialStatus()
    {
        if(_disposed)return;
        if(_officialWindow is {} existing){RaiseExistingPanel(existing);return;}
        _officialWindow=CreateOfficialStatusPanel(_settings,_official,()=>PollOfficial(true),()=>Process.Start(
            new ProcessStartInfo(OfficialStatusClient.Website.AbsoluteUri){UseShellExecute=true}),out _refreshOfficial);
        _officialWindow.Closed+=(_,_)=>{
            _officialWindow=null;_refreshOfficial=null;
            var request=_officialRequest;_officialRequest=null;_official.Cancel();request?.Cancel();
            if(!_settings.OpenAIStatusReminders)StopOfficialTimer();
        };
        _officialWindow.Show();
        ConfigureOfficialStatus();
    }
    internal static Window CreateOfficialStatusPanel(AppSettings settings,OfficialStatusMonitor monitor,
        Action manualRefresh,Action openWebsite,out Action refresh,Func<DateTimeOffset>? clock=null)
    {
        var window=DetailWindow(settings,"OpenAI 服务状态",out var panel);window.Height=600;
        Paragraph(panel,"OpenAI 官方公开状态，不代表个人账户或网络状态。");
        TextBox Selectable(string name,double size)
        {
            var box=new TextBox{IsReadOnly=true,IsReadOnlyCaretVisible=true,TextWrapping=TextWrapping.Wrap,
                FontSize=size,Margin=new Thickness(0,5,0,4),Padding=new Thickness(0),Background=Brushes.Transparent,
                BorderThickness=new Thickness(0),Foreground=window.Foreground,VerticalScrollBarVisibility=ScrollBarVisibility.Disabled};
            System.Windows.Automation.AutomationProperties.SetName(box,name);panel.Children.Add(box);return box;
        }
        var overall=Selectable("整体状态",16);overall.FontWeight=FontWeights.SemiBold;
        var services=Selectable("服务状态",14);
        var incidents=Selectable("最近故障",13);
        var checkedTime=Selectable("查询时间",12);
        var buttons=new WrapPanel();panel.Children.Add(buttons);
        var query=AddButton(buttons,"手动查询",(_,_)=>manualRefresh());
        AddButton(buttons,"打开官方状态页",(_,_)=>{try{openWebsite();}catch{window.Title="RemiMate · OpenAI 服务状态（无法打开官网）";}});
        void Set(TextBox box,string value){if(box.Text!=value)box.Text=value;}
        refresh=()=>{
            var now=clock?.Invoke()??DateTimeOffset.Now;
            var palette=PanelColors.Current(window)??new PanelColors(QuotaCard.Dark(settings.Theme),settings.Profile=="remielle");
            bool fresh=monitor.SummaryFresh(now);
            var summary=monitor.Summary;
            var status=fresh?summary!.Overall:OfficialStatusLevel.Unknown;
            Set(overall,"整体状态："+OfficialStatusPresentation.Label(status));
            overall.Foreground=status==OfficialStatusLevel.Operational?palette.Green:status==OfficialStatusLevel.Unknown?palette.Muted:palette.Yellow;
            string Group(string name,OfficialStatusGroup? group)=>name+"："+OfficialStatusPresentation.Label(fresh?group?.Level??OfficialStatusLevel.Unknown:OfficialStatusLevel.Unknown)+
                (fresh&&group is {} g&&g.Known<g.Expected?$"（{g.Known}/{g.Expected} 已识别）":"");
            Set(services,Group("ChatGPT",summary?.ChatGPT)+"\n"+Group("Codex",summary?.Codex)+
                "\n  Codex Desktop："+OfficialStatusPresentation.Label(fresh?summary!.Desktop:OfficialStatusLevel.Unknown)+"\n"+Group("API",summary?.Api));
            var rows=monitor.Incidents;
            string list=rows is null?"未知":rows.Count==0?"暂无官方故障记录":string.Join("\n\n",rows.Take(5).Select(i=>
                OfficialStatusPresentation.IncidentLabel(i.Status)+" · "+i.Name+"\n发布 "+i.Created.ToLocalTime().ToString("yyyy-MM-dd HH:mm")+" · 更新 "+i.Updated.ToLocalTime().ToString("MM-dd HH:mm")));
            Set(incidents,"现行 / 最近故障"+(monitor.IncidentsFresh(now)?"":rows is null?" · 未查询或失败":" · 缓存，当前未知")+"\n"+list);
            Set(checkedTime,(monitor.Pending?"查询中…":monitor.LastAttempt is null?"尚未查询":fresh?(monitor.IncidentsFresh(now)?"查询成功":"服务状态已查询 · 故障记录不可用"):"状态未知 · 查询失败或缓存已过期")+
                "\n本次查询："+(monitor.LastAttempt?.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss")??"—")+
                (summary?.SourceUpdatedAt is {} ts?"\n源更新时间："+ts.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss"):""));
            query.IsEnabled=!monitor.Pending;
        };
        refresh();
        return window;
    }
}
