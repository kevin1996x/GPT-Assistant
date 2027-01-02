using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using GptAssistant.Core;
using Forms = System.Windows.Forms;

namespace GptAssistant.Windows;

internal static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
#if PANEL_FIXTURE
        return PanelFixture.RunIsolated();
#else
        if (args.Length == 1 && args[0] == "--self-test") return SelfTest.Run();
        if (args.Length != 0) return 2; // no hidden host/account modes
        // Preserve the pre-1.0 mutex name so an old preview and this release cannot run together.
        using var singleton = new Mutex(true, @"Local\GPTAssistantWindows-0.9", out bool acquired);
        if (!acquired) return 0;
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        using var controller = new AppController(app);
        app.Run();
        return 0;
#endif
    }
}

internal sealed partial class AppController : IDisposable
{
    private readonly Application _app;
    private readonly Forms.NotifyIcon _tray;
    private readonly QuotaCard _card = new();
    private readonly PetOverlay _overlay = new();
    private readonly FloatingPet _floating;
    private readonly DispatcherTimer _pulse;
    private readonly DispatcherTimer _calibrationTimer;
    private bool _creditsExpired=false;
    private bool TaskStatistics => _settings.EffectiveCardDisplay.Any;
    private bool DailyStatistics => _settings.EffectiveStatistics.DailyTokens;
    private bool PlusStatistics => _settings.EffectiveStatistics.PlusExhaustions;
    private string? _plusAccountKey;
    private DateTimeOffset? _plusCheckedAt;
    private bool PlusVisible=>_snapshot is {Live:true} live&&
        PlusObservationAccess.Visible(PlusStatistics,live.Limits.PlanType,_plusAccountKey,_plusCheckedAt,DateTimeOffset.Now);
    private PlusExhaustionSummary? ReadPlusSummary(int days)=>PlusVisible?
        _plusExhaustion.Summary(days,DateTimeOffset.Now,true,_plusAccountKey):null;
    private void ClearPlusHistory()
    {
        if(!Confirm("清除本机全部 Plus 触底统计？不可恢复，不影响账户额度。"))return;
        if(!_plusExhaustion.Clear())Notify("未能清除本机触底统计");
        _historyWindow?.RefreshAccountDetails();
    }
    private bool CreditStatistics => _settings.EffectiveStatistics.ResetCredits;
    private bool AnyStatistics => DailyStatistics || PlusStatistics || CreditStatistics || _settings.Statistics.BillingDate;
    private void SetStatistics(StatisticsOptions next)
    {
        var previous = _settings.Statistics;
        var candidate = _settings with { Statistics = next };
        if (!candidate.Save()) { Notify("无法保存统计设置，保留原设置"); return; }
        _settings = candidate;
        if(previous.DailyTokens!=next.DailyTokens||previous.PlusExhaustions!=next.PlusExhaustions||
            previous.ResetCredits!=next.ResetCredits||previous.BillingDate!=next.BillingDate)CloseTokenHistory();

        if (!next.ResetCredits) _resetCredits=null;
        if (!next.PlusExhaustions){_plusAccountKey=null;_plusCheckedAt=null;}
        if (!next.BillingDate) _billingWindow?.Close();
        BuildMenus(); RefreshCard();
    }
    private (string Label, bool Selected, bool Available, Action Toggle)[] StatisticsMenu() =>
        new[] {
            ("Token 消耗图", _settings.Statistics.DailyTokens, _settings.Privacy.Sessions,
                (Action)(()=>SetStatistics(_settings.Statistics with {DailyTokens=!_settings.Statistics.DailyTokens}))),
            ("Plus 5小时触底记录", _settings.Statistics.PlusExhaustions, _settings.Privacy.Online,
                (Action)(()=>SetStatistics(_settings.Statistics with {PlusExhaustions=!_settings.Statistics.PlusExhaustions}))),
            ("可用重置次数", _settings.Statistics.ResetCredits, _settings.Privacy.Online,
                (Action)(()=>SetStatistics(_settings.Statistics with {ResetCredits=!_settings.Statistics.ResetCredits}))),
            ("手动订阅日期", _settings.Statistics.BillingDate, true,
                (Action)(()=>SetStatistics(_settings.Statistics with {BillingDate=!_settings.Statistics.BillingDate})))
        };
    private void SetCardDisplay(TokenDisplayOptions next)
    {
        if(_settings.CardDisplay==next)return;
        var previous=_settings.EffectiveCardDisplay.Collection();
        var candidate=_settings with {TaskCard=next,Statistics=_settings.Statistics with {TaskTokens=next.Speed}};
        if(!candidate.Save()){Notify("无法保存用量卡显示设置，保留原设置");return;}
        _settings=candidate;
        if(previous!=_settings.EffectiveCardDisplay.Collection())
        {
            ConfigureSessions(resetHistory:false);
            if(!Following)ConfigureRunMode();
        }
        BuildMenus();RefreshCard();
        if(_card.IsVisible)PositionCard();
    }
    private (string Label,bool Selected,Action Toggle)[] CardDisplayMenu()
    {
        var display=_settings.CardDisplay;
        return new[]{
            ("tok/s 估算速度",display.Speed,(Action)(()=>SetCardDisplay(display with {Speed=!display.Speed}))),
            ("本次 Token",display.Current,(Action)(()=>SetCardDisplay(display with {Current=!display.Current}))),
            ("完整对话累计 Token",display.Conversation,(Action)(()=>SetCardDisplay(display with {Conversation=!display.Conversation}))),
            ("运行时间",display.Duration,(Action)(()=>SetCardDisplay(display with {Duration=!display.Duration})))
        };
    }
    private AppSettings _settings;
    private readonly CardTriggerPolicy _cardTriggers;
    private static TimeSpan MonotonicNow => TimeSpan.FromMilliseconds(Environment.TickCount64);
    private PetArtwork? _art;
    private MotionStateMachine? _motion;
    private CalibratedTarget? _target;
    private PixelRect? _pet;
    private MouseMonitor? _mouse;
    private SessionPump? _sessions;
    private TokenBatch _tokenBatch=TokenBatch.Empty;
    private readonly PlusExhaustionStore _plusExhaustion=new();
    private CancellationTokenSource? _historyRead;
    private TokenHistoryWindow? _historyWindow;
    private SubscriptionDateWindow? _billingWindow;
    private int? _resetCredits;
    private DateTimeOffset _resetCreditsRead;
    private QuotaScheduler _quota = new();
    private QuotaSnapshot? _snapshot;
    private CancellationTokenSource _online = new();
    private int _sessionGeneration, _onlineGeneration, _calibrationGeneration;
    private TimeSpan _hideAt;
    private TimeSpan _lastDisplay = TimeSpan.FromSeconds(-1);
    private TimeSpan _lastPosition = TimeSpan.FromSeconds(-1);
    private DateTimeOffset _poseStarted = DateTimeOffset.MinValue;
    private int _lastPoseRow = -1;
    private bool _disposed, _calibrating, _useNative;
    private readonly ModalInteraction _modal = new();
    private bool MenuOpen => _modal.Active || _tray.ContextMenuStrip?.Visible == true ||
        _card.ContextMenu?.IsOpen == true || _floating.ContextMenu?.IsOpen == true || _calibrating;
    private bool FloatingVisible => !_useNative && _settings.Floating;
    private int _petSize = 112;
    private string _status = "右键设置 · 托盘手动显示";
    private readonly string _root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex", "sessions");

    public AppController(Application app)
    {
        _app = app;
        _settings = AppSettings.Load();
        _cardTriggers = new CardTriggerPolicy(_settings.CardTriggers, MonotonicNow);
        _floating = new FloatingPet(() => TriggerCard(CardTrigger.PetClick));
        _tray = new Forms.NotifyIcon { Icon = System.Drawing.SystemIcons.Application, Text = "RemiMate", Visible = true };
        _tray.MouseClick += (_, e) =>
        {
            if (e.Button == Forms.MouseButtons.Left)
                _app.Dispatcher.BeginInvoke(new Action(() => TriggerCard(CardTrigger.Explicit)));
        };
        LoadArt();
        BuildMenus();
        _calibrationTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(4) };
        _calibrationTimer.Tick += (_, _) => { _calibrationTimer.Stop(); CaptureCalibration(); };
        _pulse = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(50) };
        _pulse.Tick += (_, _) => Tick();
        ConfigureSessions();
        _motion?.Reset(greet: _settings.Floating);
        ConfigureMouse();
        _pulse.Start();
        ConfigureReleaseFeatures();
    }

    private void ShowAbout()
    {
        _modal.Run(()=>MessageBox.Show("版本 "+CurrentVersion+"\n独立 Codex 桌宠助手，非 OpenAI 官方项目。","关于 RemiMate",MessageBoxButton.OK,MessageBoxImage.Information),ExtendVisibleCard);
    }

    private void Persist()
    {
        if (!_settings.Save()) _status = "设置无法保存，本次运行仍可使用";
        BuildMenus();
    }

    private bool Confirm(string message)
    {
        return _modal.Run(()=>MessageBox.Show(message,"RemiMate · 隐私与功能授权",MessageBoxButton.YesNo,MessageBoxImage.Information,MessageBoxResult.No),ExtendVisibleCard)==MessageBoxResult.Yes;
    }

    private void ExtendVisibleCard()
    {
        if (_card.IsVisible) _hideAt=MonotonicNow+TimeSpan.FromSeconds(5);
    }

    private void SetCardTriggers(CardTriggerSettings options)
    {
        _settings=_settings with { CardTriggers=options.Normalize() };
        _cardTriggers.Configure(_settings.CardTriggers,MonotonicNow);
        ConfigureMouse();
        Persist();
    }

    private void SetInterval(int minutes) =>
        SetCardTriggers(_settings.CardTriggers with { IntervalMinutes=minutes });

    private static readonly int[] TimerIntervals={5,10,15,30,60};

    private void SetCustomInterval()
    {
        using var dialog=new Forms.Form { Text="自定义定时间隔", AutoSize=true, AutoSizeMode=Forms.AutoSizeMode.GrowAndShrink,
            FormBorderStyle=Forms.FormBorderStyle.FixedDialog, MinimizeBox=false, MaximizeBox=false,
            StartPosition=Forms.FormStartPosition.CenterScreen, ShowInTaskbar=false };
        using var layout=new Forms.FlowLayoutPanel { AutoSize=true, FlowDirection=Forms.FlowDirection.TopDown, Padding=new System.Windows.Forms.Padding(12) };
        using var label=new Forms.Label { Text="输入分钟数（1–1440）", AutoSize=true };
        using var number=new Forms.NumericUpDown { Minimum=1, Maximum=1440, Value=_settings.CardTriggers.IntervalMinutes, Width=160 };
        using var ok=new Forms.Button { Text="确定", DialogResult=Forms.DialogResult.OK };
        using var cancel=new Forms.Button { Text="取消", DialogResult=Forms.DialogResult.Cancel };
        layout.Controls.AddRange(new Forms.Control[] {label,number,ok,cancel}); dialog.Controls.Add(layout);
        dialog.AcceptButton=ok; dialog.CancelButton=cancel;
        if(_modal.Run(()=>dialog.ShowDialog(),ExtendVisibleCard)==Forms.DialogResult.OK) SetInterval((int)number.Value);
    }

    private void Notify(string text)
    {
        _status = text;
        _tray.ShowBalloonTip(3000, "RemiMate", text, Forms.ToolTipIcon.Info);
        if (_card.IsVisible) RefreshCard();
    }

    private void BuildMenus()
    {
        var old = _tray.ContextMenuStrip;
        var menu = new Forms.ContextMenuStrip();
        void Add(string title, Action action, bool check = false, bool checkedValue = false, bool enabled = true, Forms.ToolStripMenuItem? group = null)
        {
            var item = new Forms.ToolStripMenuItem(title) { Checked = check && checkedValue, Enabled = enabled };
            item.Click += (_, _) => _app.Dispatcher.BeginInvoke(action);
            (group?.DropDownItems ?? menu.Items).Add(item);
        }
        Add("显示用量卡", () => TriggerCard(CardTrigger.Explicit));
        Add("统计", OpenTokenHistory, enabled:AnyStatistics);
        if(_settings.Statistics.BillingDate)Add("订阅日期…", OpenBillingDate);
        var cardDisplay=new Forms.ToolStripMenuItem("用量卡显示");
        foreach(var option in CardDisplayMenu())Add(option.Label,option.Toggle,true,option.Selected,_settings.Privacy.Sessions||option.Selected,cardDisplay);
        menu.Items.Add(cardDisplay);
        var statistics=new Forms.ToolStripMenuItem("统计与套餐 / 提醒");
        foreach(var option in StatisticsMenu())Add(option.Label,option.Toggle,true,option.Selected,option.Available||option.Selected,statistics);
        if(_settings.Statistics.PlusExhaustions)Add("清除本机触底统计…",ClearPlusHistory,group:statistics);
        menu.Items.Add(statistics);
        if(TaskStatistics)
        {
            var batch=_tokenBatch.At(DateTimeOffset.Now);
            var detail=new Forms.ToolStripMenuItem("本次任务详情");
            foreach(var entry in batch.Tasks.Select((task,i)=>TokenBatch.DisplayTask(task,i,_settings.EffectiveCardDisplay,DateTimeOffset.Now)))
                Add(entry,()=>{},enabled:false,group:detail);
            if(detail.DropDownItems.Count==0)Add("暂无可信任务记录",()=>{},enabled:false,group:detail);
            menu.Items.Add(detail);
        }
        var triggers=new Forms.ToolStripMenuItem("用量卡弹出方式");
        void TriggerOption(string label,Action action,bool check)
        {
            var item=new Forms.ToolStripMenuItem(label) { Checked=check };
            item.Click+=(_,_)=>_app.Dispatcher.BeginInvoke(action);
            triggers.DropDownItems.Add(item);
        }
        TriggerOption("任务完成时", ()=>SetCardTriggers(_settings.CardTriggers with { Completion=!_settings.CardTriggers.Completion }),_settings.CardTriggers.Completion);
        TriggerOption("点击桌宠时", TogglePetClick, PetClickEnabled);
        TriggerOption("按时间间隔", ()=>SetCardTriggers(_settings.CardTriggers with { Timed=!_settings.CardTriggers.Timed }),_settings.CardTriggers.Timed);
        var intervals=new Forms.ToolStripMenuItem("定时间隔");
        foreach(int minutes in TimerIntervals)
        {
            var option=new Forms.ToolStripMenuItem(minutes+" 分钟") { Checked=_settings.CardTriggers.IntervalMinutes==minutes };
            option.Click+=(_,_)=>_app.Dispatcher.BeginInvoke(new Action(()=>SetInterval(minutes)));
            intervals.DropDownItems.Add(option);
        }
        var custom=new Forms.ToolStripMenuItem("自定义… ("+_settings.CardTriggers.IntervalMinutes+" 分钟)") { Checked=!TimerIntervals.Contains(_settings.CardTriggers.IntervalMinutes) };
        custom.Click+=(_,_)=>_app.Dispatcher.BeginInvoke(new Action(SetCustomInterval));
        intervals.DropDownItems.Add(custom);triggers.DropDownItems.Add(intervals);menu.Items.Add(triggers);
        menu.Closed+=(_,_)=>_app.Dispatcher.BeginInvoke(new Action(ExtendVisibleCard));
        Add("显示独立浮动桌宠", ToggleFloating, true, FloatingVisible);
        var match = new Forms.ToolStripMenuItem("匹配桌宠");
        var white = new Forms.ToolStripMenuItem("小白") { Checked = _settings.Profile != "remielle" };
        foreach (var character in Profiles.All)
        {
            var item = new Forms.ToolStripMenuItem(character.Name) { Checked = _settings.Profile == character.Id };
            var id = character.Id;
            item.Click += (_, _) => _app.Dispatcher.BeginInvoke(new Action(() => SelectProfile(id)));
            (id == "remielle" ? match : white).DropDownItems.Add(item);
        }
        match.DropDownItems.Add(white);
        menu.Items.Add(match);
        var theme = new Forms.ToolStripMenuItem("外观主题");
        foreach (var option in new[] { ("system","跟随系统"), ("light","浅色"), ("dark","深色") })
        {
            var id = option.Item1;
            var item = new Forms.ToolStripMenuItem(option.Item2) { Checked = _settings.Theme == id };
            item.Click += (_, _) => _app.Dispatcher.BeginInvoke(new Action(() => SelectTheme(id)));
            theme.DropDownItems.Add(item);
        }
        menu.Items.Add(theme);
        menu.Items.Add(new Forms.ToolStripSeparator());
        var data = new Forms.ToolStripMenuItem("用量数据与授权");
        Add("本地会话日志", ToggleSessions, true, _settings.Privacy.Sessions, group: data);
        Add("在线只读额度", ToggleOnline, true, _settings.Privacy.Online, group: data);
        Add("消息避让（屏幕检测）", ToggleScreen, true, _settings.Privacy.Screen, group: data);
        Add("选择签名 Codex CLI", SelectCli, group: data);
        menu.Items.Add(data);
        var advanced = new Forms.ToolStripMenuItem("高级：原生桌宠");
        Add("校准已验证 Codex 桌宠（4 秒后取鼠标位置）", BeginCalibration, enabled: !_calibrating, group: advanced);
        Add("清除原生桌宠校准", ClearTarget, enabled: _target is not null, group: advanced);
        var sizing = new Forms.ToolStripMenuItem("原生校准大小");
        foreach (int size in new[] { 72, 96, 112, 144, 180, 224 })
        {
            var item = new Forms.ToolStripMenuItem(size + " DIP") { Checked = _petSize == size };
            item.Click += (_, _) => _app.Dispatcher.BeginInvoke(new Action(() => { _petSize = size; ClearTarget(); BeginCalibration(); }));
            sizing.DropDownItems.Add(item);
        }
        advanced.DropDownItems.Add(sizing);
        menu.Items.Add(advanced);
        menu.Items.Add(new Forms.ToolStripSeparator());
        var running=new Forms.ToolStripMenuItem("运行方式");
        Add("随 Codex 运行",()=>SelectRunMode(RunMode.FollowCodex),true,Following,group:running);
        Add("独立运行",()=>SelectRunMode(RunMode.Independent),true,!Following,group:running);
        menu.Items.Add(running);
        var updates=new Forms.ToolStripMenuItem("软件更新");
        Add(UpdateMenuLabel(),()=>CheckUpdate(true),group:updates,enabled:_downloadRequest is null);
        Add("自动检查更新",ToggleAutomaticUpdates,true,_settings.AutoCheckUpdates,group:updates);
        menu.Items.Add(updates);
        Add("关于 RemiMate", ShowAbout);
        Add("登录时启动（仅当前用户）", ToggleStartup, true, StartupPreference.Enabled());
        Add("退出 RemiMate", () => _app.Shutdown());
        _tray.ContextMenuStrip = menu;
        old?.Dispose();
        BuildCardMenu(_card);
        BuildCardMenu(_floating);
    }

    private void BuildCardMenu(FrameworkElement element)
    {
        var menu = new ContextMenu();
        void Add(string label, Action action, bool check = false, bool checkValue = false, MenuItem? group = null, bool enabled = true)
        {
            var item = new MenuItem { Header = label, IsCheckable = check, IsChecked = checkValue, IsEnabled = enabled };
            item.Click += (_, _) => action();
            (group?.Items ?? menu.Items).Add(item);
        }
        Add("显示/刷新额度卡", () => TriggerCard(CardTrigger.Explicit));
        Add("统计", OpenTokenHistory, enabled:AnyStatistics);
        if(_settings.Statistics.BillingDate)Add("订阅日期…", OpenBillingDate);
        var cardDisplay=new MenuItem {Header="用量卡显示"};
        foreach(var option in CardDisplayMenu())Add(option.Label,option.Toggle,true,option.Selected,cardDisplay,enabled:_settings.Privacy.Sessions||option.Selected);
        menu.Items.Add(cardDisplay);
        var statistics=new MenuItem {Header="统计与套餐 / 提醒"};
        foreach(var option in StatisticsMenu())Add(option.Label,option.Toggle,true,option.Selected,statistics,enabled:option.Available||option.Selected);
        if(_settings.Statistics.PlusExhaustions)Add("清除本机触底统计…",ClearPlusHistory,group:statistics);
        menu.Items.Add(statistics);
        if(TaskStatistics)
        {
            var batch=_tokenBatch.At(DateTimeOffset.Now);
            var detail=new MenuItem {Header="本次任务详情"};
            foreach(var entry in batch.Tasks.Select((task,i)=>TokenBatch.DisplayTask(task,i,_settings.EffectiveCardDisplay,DateTimeOffset.Now)))
                Add(entry,()=>{},enabled:false,group:detail);
            if(detail.Items.Count==0)Add("暂无可信任务记录",()=>{},enabled:false,group:detail);
            menu.Items.Add(detail);
        }
        var triggers=new MenuItem { Header="用量卡弹出方式" };
        void TriggerOption(string label,Action action,bool check)
        {
            var item=new MenuItem { Header=label, IsCheckable=true, IsChecked=check };
            item.Click+=(_,_)=>action();triggers.Items.Add(item);
        }
        TriggerOption("任务完成时", ()=>SetCardTriggers(_settings.CardTriggers with { Completion=!_settings.CardTriggers.Completion }),_settings.CardTriggers.Completion);
        TriggerOption("点击桌宠时", TogglePetClick, PetClickEnabled);
        TriggerOption("按时间间隔", ()=>SetCardTriggers(_settings.CardTriggers with { Timed=!_settings.CardTriggers.Timed }),_settings.CardTriggers.Timed);
        var intervals=new MenuItem { Header="定时间隔" };
        foreach(int minutes in TimerIntervals)
        {
            var option=new MenuItem { Header=minutes+" 分钟", IsCheckable=true, IsChecked=_settings.CardTriggers.IntervalMinutes==minutes };
            option.Click+=(_,_)=>SetInterval(minutes);intervals.Items.Add(option);
        }
        var custom=new MenuItem { Header="自定义… ("+_settings.CardTriggers.IntervalMinutes+" 分钟)", IsCheckable=true, IsChecked=!TimerIntervals.Contains(_settings.CardTriggers.IntervalMinutes) };
        custom.Click+=(_,_)=>SetCustomInterval();intervals.Items.Add(custom);triggers.Items.Add(intervals);menu.Items.Add(triggers);
        menu.Closed+=(_,_)=>ExtendVisibleCard();
        Add("独立浮动桌宠", ToggleFloating, true, FloatingVisible);
        var profiles = new MenuItem { Header = "匹配桌宠" };
        var white = new MenuItem { Header = "小白" };
        foreach (var character in Profiles.All)
        {
            var id = character.Id;
            var item = new MenuItem { Header = character.Name, IsCheckable = true, IsChecked = _settings.Profile == id };
            item.Click += (_, _) => SelectProfile(id); (id == "remielle" ? profiles : white).Items.Add(item);
        }
        profiles.Items.Add(white);
        menu.Items.Add(profiles);
        var themes = new MenuItem { Header = "外观" };
        foreach (var option in new[] { ("system","跟随系统"), ("light","浅色"), ("dark","深色") })
        {
            var id = option.Item1;
            var item = new MenuItem { Header = option.Item2, IsCheckable = true, IsChecked = _settings.Theme == id };
            item.Click += (_, _) => SelectTheme(id); themes.Items.Add(item);
        }
        menu.Items.Add(themes);
        menu.Items.Add(new Separator());
        var data = new MenuItem { Header = "用量数据与授权" };
        Add("本地会话日志", ToggleSessions, true, _settings.Privacy.Sessions, group: data);
        Add("在线只读额度", ToggleOnline, true, _settings.Privacy.Online, group: data);
        Add("消息避让（屏幕检测）", ToggleScreen, true, _settings.Privacy.Screen, group: data);
        Add("选择签名 Codex CLI", SelectCli, group: data);
        menu.Items.Add(data);
        var advanced = new MenuItem { Header = "高级：原生桌宠" };
        Add("清除原生桌宠校准", ClearTarget, group: advanced, enabled: _target is not null);
        menu.Items.Add(advanced);
        var running=new MenuItem { Header="运行方式" };
        Add("随 Codex 运行",()=>SelectRunMode(RunMode.FollowCodex),true,Following,group:running);
        Add("独立运行",()=>SelectRunMode(RunMode.Independent),true,!Following,group:running);
        menu.Items.Add(running);
        var updates=new MenuItem { Header="软件更新" };
        Add(UpdateMenuLabel(),()=>CheckUpdate(true),group:updates,enabled:_downloadRequest is null);
        Add("自动检查更新",ToggleAutomaticUpdates,true,_settings.AutoCheckUpdates,group:updates);
        menu.Items.Add(updates);
        Add("关于 RemiMate", ShowAbout);
        Add("关闭用量卡", () => _card.Hide());
        Add("退出", () => _app.Shutdown());
        element.ContextMenu = menu;
    }

    private void SelectProfile(string profile)
    {
        _settings = _settings with { Profile = profile };
        RethemeOptionalPanels();
        LoadArt(); Persist(); RefreshCard();
    }

    private void SelectTheme(string theme)
    { _settings = _settings with { Theme = theme }; RethemeOptionalPanels(); Persist(); RefreshCard(); }
    private void RethemeOptionalPanels()
    {
        _historyWindow?.UpdateTheme(_settings.Theme,_settings.Profile);
        foreach(var window in new Window?[]{_billingWindow})
            if(window!=null)PanelColors.Retheme(window,_settings.Theme,_settings.Profile);
    }

    private void LoadArt()
    {
        var ready = PetArtwork.Load(_settings.Profile);
        if (ready is null)
        {
            _art = null; _overlay.Hide(); _floating.Hide(); _motion = null;
            _status = "角色素材不可用 · 手动卡仍可使用"; return;
        }
        MotionStateMachine? old = _motion;
        _art = ready;
        // Keep the current task state across matching-role changes.
        _motion = old is null ? new MotionStateMachine(ready.Timing, greet: false) : old;
        _motion.SetTiming(ready.Timing); _lastPoseRow = -1;
        ready.SetHitFrame(null);
    }

    private void ToggleFloating()
    {
        if (_useNative)
        {
            _useNative = false;
            _settings = _settings with { Floating = true };
            _overlay.Hide();
        }
        else _settings = _settings with { Floating = !_settings.Floating };
        if (!FloatingVisible) _floating.Hide();
        ConfigureMouse(); Persist();
    }

    private void BeginCalibration()
    {
        if (_calibrating) return;
        if (!Confirm("在接下来的 4 秒内将鼠标停在原生 Codex 桌宠中心。仅检查该窗口的真实进程与 Windows 签名；不读取其内容、不修改客户端。若不能核验签名，将保留独立浮动桌宠。是否开始？")) return;
        _calibrating = true; _calibrationGeneration++;
        _status = "请将鼠标停在原生桌宠中心（4 秒）";
        _overlay.Hide(); _calibrationTimer.Start(); BuildMenus();
    }

    private async void CaptureCalibration()
    {
        if (_disposed) return;
        int generation = _calibrationGeneration;
        if (!Native.GetCursorPos(out var point)) { _calibrating = false; BuildMenus(); return; }
        var result = await Task.Run(() => CalibratedTarget.Capture(point.Pixel, _petSize));
        if (_disposed || generation != _calibrationGeneration) { result?.Dispose(); return; }
        _calibrating = false;
        if (result is null) { Notify("无法核验目标窗口签名或定位；请使用独立浮动桌宠"); BuildMenus(); return; }
        _target?.Dispose(); _target = result;
        _useNative = true;
        _floating.Hide();
        if (_settings.CardTriggers.PetClick && !_settings.Privacy.Mouse && ConfirmNativeClick() && _useNative && _target == result)
        {
            _settings = _settings with { Privacy = _settings.Privacy with { Mouse = true } };
            Persist();
        }
        ConfigureMouse(); BuildMenus();
        Notify("原生桌宠已校准 · 位置可通过托盘重设");
    }

    private void ClearTarget()
    {
        _calibrating = false; _useNative = false; _calibrationGeneration++; _calibrationTimer.Stop();
        _target?.Dispose(); _target = null; _pet = null; _overlay.Hide();
        ConfigureMouse(); BuildMenus();
    }

    private void ToggleSessions()
    {
        bool enabled = !_settings.Privacy.Sessions;
        if (enabled && !Confirm("开启后，只读取本机 Codex sessions 目录中有界日志片段，用于任务状态、自动任务动作、历史额度；可另行开启本机 Token 统计。日志可能含正文；本助手不保留或上传正文。历史数据可能并非当前账号。是否授权？")) return;
        _settings = _settings with { Privacy = _settings.Privacy with { Sessions = enabled } };
        ConfigureSessions(); if(!Following) ConfigureRunMode(); Persist();BuildMenus();
    }

    private static bool ApprovedLocalSessionRoot(string path)
    {
        try
        {
            if (!Path.IsPathFullyQualified(path) || path.StartsWith(@"\\", StringComparison.Ordinal)) return false;
            var root = Path.GetPathRoot(path);
            if (root is null || new DriveInfo(root).DriveType != DriveType.Fixed) return false;
            for (DirectoryInfo? directory = new DirectoryInfo(path); directory is not null; directory = directory.Parent)
                if ((directory.Attributes & FileAttributes.ReparsePoint) != 0 || !directory.Exists) return false;
            return true;
        }
        catch { return false; }
    }

    private void ConfigureSessions(bool resetHistory=true)
    {
        int generation = ++_sessionGeneration;
        if(resetHistory&&_settings.Statistics.DailyTokens)CloseTokenHistory();_tokenBatch=TokenBatch.Empty;
        _sessions?.Dispose(); _sessions = null;
        _motion?.Reset();
        if (_snapshot is { Live: false }) _snapshot = null;
        if (!_settings.Privacy.Sessions || _disposed) {RefreshCard();return;}
        if (!ApprovedLocalSessionRoot(_root)) { _status = "本地会话目录不存在或无法安全访问"; return; }
        try
        {
            _sessions = new SessionPump(_root, (quota, update) => _app.Dispatcher.BeginInvoke(new Action(() =>
            {
                if (_disposed || generation != _sessionGeneration || !_settings.Privacy.Sessions) return;
                if (quota is not null && quota.MayReplace(_snapshot)) _snapshot = quota;
                if (update is not null)
                {
                    if(TaskStatistics&&update.TokenBatch is {} batch){if(_tokenBatch.Detail!=batch.Detail)_releaseMenuDirty=true;_tokenBatch=batch;}
                    foreach (var signal in update.Signals) _motion?.Receive(signal, DateTimeOffset.Now);
                    if (update.Completed) TriggerCard(CardTrigger.Completion);
                }
                RefreshCard();
            })), TaskStatistics,_settings.EffectiveCardDisplay.Collection());
            _status = "本地历史数据已授权";
        }
        catch { _status = "本地会话不可读 · 手动卡可用"; }
    }

    private void CloseTokenHistory()
    {
        var pending=_historyRead;_historyRead=null;pending?.Cancel();
        if(_historyWindow is {} window){_historyWindow=null;window.Close();}
    }

    private int? ResetCreditsNow() => CreditStatistics&&_snapshot is {Live:true}&&
        DateTimeOffset.Now-_resetCreditsRead<=TimeSpan.FromSeconds(60)&&DateTimeOffset.Now>=_resetCreditsRead?_resetCredits:null;

    private bool SaveBillingDate(SubscriptionDate? date)
    {
        if(date is {IsValid:false} || !_settings.Statistics.BillingDate)return false;
        var candidate=_settings with {BillingDate=date};
        if(candidate.Save()){
            _settings=candidate;_historyWindow?.UpdateBillingDate(date);_billingWindow?.UpdateBillingDate(date);return true;
        }
        Notify("订阅日期未保存；原设置保持不变");return false;
    }

    // Only explicit user menu entry points call this; background polling never
    // raises windows. Retain the existing panel and its viewport/selection/data.
    internal static void RaiseExistingPanel(Window window)
    {
        if(!window.IsEnabled)return;
        var handle=new System.Windows.Interop.WindowInteropHelper(window).Handle;
        if(handle!=IntPtr.Zero&&!Native.IsWindowEnabled(handle))return; // a modal owner is disabled
        if(window.WindowState==WindowState.Minimized)window.WindowState=WindowState.Normal;
        if(!window.IsVisible)return;
        if(window.Activate())return;
        // WPF activation can be refused after a native tray menu. A transient
        // z-order raise places the panel above normal windows, but never leaves
        // it permanently topmost. Do not raise disabled/modal windows.
        bool original=window.Topmost;
        try
        {
            window.Topmost=true;
            window.Activate();
        }
        finally{window.Topmost=original;}
    }

    private void OpenBillingDate()
    {
        if(_disposed||!_settings.Statistics.BillingDate)return;
        if(_billingWindow is {} existing){RaiseExistingPanel(existing);return;}
        var window=new SubscriptionDateWindow(_settings.BillingDate,SaveBillingDate, _settings.Theme, _settings.Profile);
        _billingWindow=window;window.Closed+=(_,_)=>{if(ReferenceEquals(_billingWindow,window))_billingWindow=null;};
        window.Show();
    }

    private async void OpenTokenHistory()
    {
        if(_disposed||!AnyStatistics)return;
        if(_historyWindow is {} existing){RaiseExistingPanel(existing);return;}
        if(_historyRead is not null)return;
        TokenHistory? history=null;
        bool local=DailyStatistics;
        var cancellation=new CancellationTokenSource();_historyRead=cancellation;
        try
        {
            if(local&&ApprovedLocalSessionRoot(_root))
                history=await Task.Run(()=>TokenHistory.Read(_root,DateTimeOffset.Now,cancellation.Token),cancellation.Token);
            if(_disposed||cancellation.IsCancellationRequested||!ReferenceEquals(_historyRead,cancellation)||local!=DailyStatistics)return;
            var window=new TokenHistoryWindow(history,
                PlusStatistics ? ReadPlusSummary : null,
                _settings.BillingDate,_settings.Statistics.BillingDate?SaveBillingDate:null,CreditStatistics?ResetCreditsNow:null, _settings.Theme, _settings.Profile, local, _settings.TokenChart, SaveChartOptions, ()=>PlusVisible, _settings.PlusAverageDays, SaveAverageDays);
            _historyWindow=window;window.Closed+=(_,_)=>{if(ReferenceEquals(_historyWindow,window))_historyWindow=null;};
            window.Show();
        }
        catch(OperationCanceledException){}
        catch(Exception){if(!_disposed&&!cancellation.IsCancellationRequested)Notify("暂时无法读取本机 Token 统计");}
        finally{if(ReferenceEquals(_historyRead,cancellation))_historyRead=null;cancellation.Dispose();}
    }

    private bool SaveAverageDays(int days)
    {
        var candidate=_settings with {PlusAverageDays=days is 7 or 30 or 60 or 90?days:7};
        if(candidate.Save()){_settings=candidate;return true;}
        Notify("平均周期未保存");return false;
    }
    private bool SaveChartOptions(TokenChartOptions options)
    {
        var candidate=_settings with {TokenChart=options.Normalize()};
        if(candidate.Save()){_settings=candidate;return true;}
        Notify("图表显示方式未保存");return false;
    }
    private void ToggleOnline()
    {
        bool enabled = !_settings.Privacy.Online;
        if (enabled && !Confirm("仅通过你选择并经过 Windows 签名核验的官方 Codex CLI 执行 account/rateLimits/read 只读请求。需要联网，不直接读取令牌或发送 AI 任务。可随时关闭并终止请求。是否授权？")) return;
        if (enabled && string.IsNullOrWhiteSpace(_settings.CodexCli) && !SelectCliPath(preferInstalled: true)) return;
        _settings = _settings with { Privacy = _settings.Privacy with { Online = enabled } };
        ResetOnline();
        Persist();
        if (enabled) UpdateQuota(true);
    }

    private bool SelectCliPath(bool preferInstalled = false)
    {
        if (preferInstalled && PublisherTrust.FindVerifiedStoreCli() is string installed &&
            Confirm("已检测到 Microsoft Store 安装的官方 Codex，签名已验证。是否使用此 CLI 进行之前授权的只读额度查询？"))
        {
            _settings = _settings with { CodexCli = installed };
            return true;
        }
        var dialog = new Microsoft.Win32.OpenFileDialog
        { Title = "选择本机官方签名 Codex CLI（codex.exe）", Filter = "Codex CLI|codex.exe", CheckFileExists = true, Multiselect = false };
        if(_modal.Run(()=>dialog.ShowDialog(),ExtendVisibleCard)!=true)return false;
        var path = Path.GetFullPath(dialog.FileName);
        // No network access or account request merely from picking a file.
        using var trust = PublisherTrust.OpenVerified(path, cli: true);
        if (trust is null) { Notify("无法验证官方签名或产品身份（可能为未支持的 MSIX、证书缓存或版本）；不会运行此文件"); return false; }
        if (_settings.Privacy.Online && !Confirm("在线额度已开启。切换至这一已验证的 CLI 后将立即尝试只读额度查询。是否确认切换并查询？")) return false;
        _settings = _settings with { CodexCli = path };
        return true;
    }

    private void SelectCli()
    {
        if (!SelectCliPath()) return;
        ResetOnline(); Persist();
        if (_settings.Privacy.Online) { Notify("官方 CLI 路径已核验，尝试只读查询"); UpdateQuota(true); }
        else Notify("官方 CLI 路径已核验；在线额度保持关闭");
    }

    private void ResetOnline()
    {
        ++_onlineGeneration;
        _plusAccountKey=null;_plusCheckedAt=null;
        _resetCredits=null;if(_settings.Statistics.PlusExhaustions||_settings.Statistics.ResetCredits)CloseTokenHistory();
        _online.Cancel(); _online.Dispose(); _online = new();
        _quota.Reset();
        if (_snapshot is { Live: true }) _snapshot = null;
        // If local permission is still enabled, a subsequent local event restores
        // only the new historical sample; never mix account buckets.
        RefreshCard();
    }

    private async void UpdateQuota(bool manual, bool automatic=false)
    {
        if (!_settings.Privacy.Online || _disposed || _settings.CodexCli is null) return;
        int generation = _onlineGeneration;
        var decision = _quota.Decide(_snapshot, DateTimeOffset.Now, manual, automatic);
        if (decision.Action != QuotaAction.Query) return;
        _status = "正在验证并查询官方额度…";
        _resetCredits=null;_plusAccountKey=null;_plusCheckedAt=null;_historyWindow?.RefreshAccountDetails();
        bool readCredits=CreditStatistics, observePlus=PlusStatistics;
        string path = _settings.CodexCli;
        var token = _online.Token;
        var limits = await Task.Run(() => QuotaTransport.ReadAsync(path, token,observePlus));
        if (_disposed || generation != _onlineGeneration || token.IsCancellationRequested || !_settings.Privacy.Online) return;
        var now = DateTimeOffset.Now;
        bool success = limits is not null && !limits.NeedsUpdate(now);
        if (limits is not null) _snapshot = new QuotaSnapshot(now, limits with {ResetCredits=null,AccountFingerprint=null}, Live: true);
        if(success&&limits is not null)
        {
            _resetCredits=readCredits&&CreditStatistics?limits.ResetCredits:null;_resetCreditsRead=now;_creditsExpired=false;
            if(observePlus&&PlusStatistics&&limits.AccountFingerprint is string verifiedAccount&&
                !string.IsNullOrWhiteSpace(limits.PlanType)&&!string.Equals(limits.PlanType,"unknown",StringComparison.OrdinalIgnoreCase)&&
                _plusExhaustion.PrepareAccount(verifiedAccount,true))
            {
                _plusAccountKey=verifiedAccount;_plusCheckedAt=now;
                if(PlusVisible&&limits.Primary is {WindowDurationVerified:true} primary)
                    _plusExhaustion.Observe(limits.PlanType,primary.WindowMinutes,primary.UsedPercent,primary.ResetsAt,now,true,true,verifiedAccount);
            }
        }
        _historyWindow?.RefreshAccountDetails();
        _quota.Finish(success, now);
        _status = success ? "已更新 · 右键设置" : "在线额度暂不可用 · 稍后重试";
        RefreshCard();
    }

    private bool PetClickEnabled => PetClickAccess.IsEnabled(_settings.CardTriggers,_settings.Privacy,_useNative);

    private bool ShouldMonitorNativeClick => !_disposed && _target is not null &&
        PetClickAccess.MonitorNative(_settings.CardTriggers,_settings.Privacy,_useNative);

    private bool ConfirmNativeClick() => Confirm("开启点击原生桌宠弹卡需被动监听全局左键按下、拖动及松开；只在已验证并校准的 Codex 桌宠窗口及角色轮廓内响应。不会拦截鼠标、监听键盘或保存点击。独立浮动桌宠点击不需要此授权；取消勾选「点击桌宠时」可撤销。是否授权？");

    private void TogglePetClick()
    {
        bool enabled = !PetClickEnabled;
        if (!enabled)
            _settings = _settings with { Privacy = PetClickAccess.Revoke(_settings.Privacy) };
        else if (_useNative && !_settings.Privacy.Mouse)
        {
            if (!ConfirmNativeClick() || !_useNative || _target is null) { BuildMenus(); return; }
            _settings = _settings with { Privacy = _settings.Privacy with { Mouse = true } };
        }
        SetCardTriggers(_settings.CardTriggers with { PetClick = enabled });
    }

    private void ConfigureMouse()
    {
        _mouse?.Dispose(); _mouse = null;
        if (!ShouldMonitorNativeClick) return;
        _mouse = new MouseMonitor(() => _target?.WindowMatches() == true ? (_target.Window, _pet) : (IntPtr.Zero, null),
            () => _app.Dispatcher.BeginInvoke(new Action(() => { if (ShouldMonitorNativeClick) TriggerCard(CardTrigger.PetClick); })),
            p => _pet is PixelRect rect && _art?.Hit(rect, p) == true);
        if (!_mouse.IsRunning) _status = "鼠标监听不可用 · 托盘手动显示";
    }

    private void ToggleScreen()
    {
        bool enabled = !_settings.Privacy.Screen;
        if (enabled && !Confirm("开启后，仅从已核验并校准的 Codex 窗口局部客户端区域采样少量颜色像素，保守判断头顶是否有内容；不录制屏幕、不保存或上传图像，无法读取时自动采用侧边布局。是否授权？")) return;
        _settings = _settings with { Privacy = _settings.Privacy with { Screen = enabled } };
        Persist();
    }

    private void ToggleStartup()
    {
        bool enabled = !StartupPreference.Enabled();
        string? previous=enabled?StartupPreference.PreviousOwnCommand():null;
        if(enabled&&!Confirm(previous is null?"将当前 RemiMate 程序路径注册到当前用户的登录启动项（无需管理员权限）。可随时关闭，是否开启？":
            "登录启动目前指向旧版：\n"+previous+"\n是否明确替换为当前新版路径？"))return;
        if(!StartupPreference.Set(enabled,previous))Notify("无法更新启动项；未改动其他路径。");
        else if(previous is not null)Notify("登录启动已切换到当前新版。");
        BuildMenus();
    }

    private void TriggerCard(CardTrigger trigger)
    {
        if (_disposed || _modal.Active && trigger==CardTrigger.Explicit) return;
        var decision=_cardTriggers.Handle(trigger,MonotonicNow,MenuOpen);
        if(decision.Show)
        {
            _hideAt=MonotonicNow+TimeSpan.FromSeconds(5);
            RefreshCard();
            // Compute safe placement before displaying the card.
            PositionCard(showIfSafe:true);
        }
        if(decision.Refresh)
        {
            if(_settings.Privacy.Sessions)_sessions?.RequestRefresh();
            bool manual=trigger is CardTrigger.Explicit or CardTrigger.PetClick;
            UpdateQuota(manual,automatic:!manual);
        }
    }

    private void PositionCard(bool showIfSafe=false)
    {
        PixelRect? pet = FloatingVisible ? _floating.Bounds : _useNative ? _pet : null;
        IntPtr monitor;
        if (pet is PixelRect p)
            monitor = Native.MonitorFromPoint(new Native.Point(p.Left + p.Width / 2, p.Top + p.Height / 2), 2);
        else
            monitor = Native.GetCursorPos(out var point) ? Native.MonitorFromPoint(point, 2) : Native.MonitorFromPoint(new Native.Point(0,0), 2);
        double scale = Native.Scale(monitor);
        bool occupied = _useNative && PlacementPolicy.HeadOccupied(_settings.Privacy.Screen,
            ()=>pet is PixelRect actual?_target?.HeadOccupied(actual):null);
        var work=Native.WorkArea(monitor);
        int width=(int)Math.Round(QuotaCard.CardWidth*scale),height=(int)Math.Round(_card.Height*scale),margin=(int)Math.Round(10*scale);
        PixelRect? placement=_useNative&&pet is PixelRect anchor
            ?PlacementPolicy.PlaceAvoidingProbe(work,anchor,width,height,occupied,margin)
            :PlacementPolicy.Place(work,pet,width,height,occupied,margin);
        if(placement is not PixelRect safe){_card.Hide();return;}
        if(showIfSafe&&!_card.IsVisible)_card.Show();
        _card.Place(safe);
    }

    private void RefreshCard()
    {
        if (_disposed) return;
        _card.ApplyTheme(_settings.Theme, _settings.Profile);
        _card.Refresh(_snapshot, _settings.Profile, _status, DateTimeOffset.Now, _quota.Failures > 0,TaskStatistics?_tokenBatch:null,_settings.EffectiveCardDisplay);
    }

    private System.Windows.Media.Imaging.BitmapSource? Frame(MotionPose pose, DateTimeOffset now)
    {
        if (_lastPoseRow != pose.Row) { _lastPoseRow = pose.Row; _poseStarted = now; }
        return _art?.Frame(pose, now - _poseStarted);
    }

    private void Tick()
    {
        if (_disposed) return;
        if(_releaseMenuDirty&&!MenuOpen){_releaseMenuDirty=false;BuildMenus();}
        if(_plusAccountKey!=null&&!PlusVisible){_plusAccountKey=null;_plusCheckedAt=null;_historyWindow?.RefreshAccountDetails();}
        if(_resetCredits.HasValue&&!_creditsExpired&&ResetCreditsNow() is null){_creditsExpired=true;_historyWindow?.RefreshAccountDetails();}
        var now = DateTimeOffset.Now;
        var monotonic=MonotonicNow;
        if (!_calibrating && monotonic - _lastPosition >= TimeSpan.FromMilliseconds(350))
        {
            _lastPosition = monotonic;
            if (_target is not null && !_target.WindowMatches())
            {
                _target.Dispose(); _target = null; _useNative = false; _overlay.Hide(); _pet = null;
                ConfigureMouse(); BuildMenus();
                _status = _settings.Floating ? "匹配窗口已关闭 · 已恢复浮动桌宠" : "匹配窗口已关闭 · 托盘手动显示";
            }
            _pet = _useNative ? _target?.Bounds() : null;
            if (ShouldMonitorNativeClick && _mouse is null) ConfigureMouse();
            if (!ShouldMonitorNativeClick && _mouse is not null) ConfigureMouse();
            if (_card.IsVisible && !MenuOpen) PositionCard();
        }
        if (_art is not null && _motion is not null)
        {
            if (FloatingVisible)
            {
                var pose = _motion.Current(now, visible: true);
                if (_floating.DragMotion is MotionKind moving)
                    pose = _art.Timing.Frame(moving, TimeSpan.FromMilliseconds(Environment.TickCount64 % 60000));
                else if (pose.Row == 0 && _floating.HoverDirection is int direction)
                    pose = new MotionPose(9 + direction / 8, direction % 8);
                var image = Frame(pose, now);
                if (image is not null)
                {
                    _art.SetHitFrame(image);
                    _floating.Present(image, _art.Hit);
                }
                _overlay.Hide();
            }
            else
            {
                _floating.Hide();
                var pose = _motion.Current(now, visible: _pet is not null);
                if (_settings.Privacy.Sessions && _pet is PixelRect rect && pose.Row != 0 &&
                    Frame(pose, now) is { } image)
                {
                    _art.SetHitFrame(image); _overlay.Present(image, rect);
                }
                else { _art.SetHitFrame(null); _overlay.Hide(); }
            }
        }
        else { _overlay.Hide(); _floating.Hide(); }

        if (_card.IsVisible && !MenuOpen && monotonic >= _hideAt) _card.Hide();
        if (monotonic - _lastDisplay >= TimeSpan.FromSeconds(1))
        {
            _lastDisplay = monotonic;
            if (TaskStatistics && _tokenBatch.Tasks.Count>0)
            {
                var current=_tokenBatch.At(now);
                if (!ReferenceEquals(current.Tasks,_tokenBatch.Tasks)) _releaseMenuDirty=true;
                _tokenBatch=current;
            }
            TriggerCard(CardTrigger.Timer);
            if (_card.IsVisible) RefreshCard();
            UpdateQuota(false);
        }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true; _pulse.Stop(); _calibrationTimer.Stop();
        StopReleaseFeatures();
        CloseTokenHistory();_billingWindow?.Close();_sessions?.Dispose(); _online.Cancel(); _online.Dispose();
        _mouse?.Dispose(); _target?.Dispose();
        try { _card.Close(); } catch (InvalidOperationException) { }
        try { _overlay.Close(); } catch (InvalidOperationException) { }
        try { _floating.Close(); } catch (InvalidOperationException) { }
        _tray.Visible = false; _tray.Dispose();
    }
}

internal static class SelfTest
{
    internal static void SavePng(System.Windows.Media.Imaging.BitmapSource image, string path)
    {
        var encoder = new System.Windows.Media.Imaging.PngBitmapEncoder();
        encoder.Frames.Add(System.Windows.Media.Imaging.BitmapFrame.Create(image));
        using var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None);
        encoder.Save(file);
    }

    public static int Run()
    {
        // No AppController, registry, settings, hooks, host/window lookup, account
        // or session operations. STA WPF controls are built but not displayed.
        try
        {
            // Isolated temp-only preflight of this exact executable; no query,
            // execution of archive contents, user settings or registry access.
            string updateSafetyResult;
            string updateFixture=Directory.CreateTempSubdirectory("RemiMate-update-safety-").FullName;
            try
            {
                string zipPath=Path.Combine(updateFixture,"manual-preflight.zip");
                string currentExe=Environment.ProcessPath??throw new InvalidOperationException("self-test main executable unavailable");
                using(var archive=System.IO.Compression.ZipFile.Open(zipPath,System.IO.Compression.ZipArchiveMode.Create))
                    System.IO.Compression.ZipFileExtensions.CreateEntryFromFile(archive,currentExe,"GptAssistant.Windows.exe");
                var version=typeof(Program).Assembly.GetName().Version!;
                var product=(System.Reflection.AssemblyProductAttribute?)Attribute.GetCustomAttribute(typeof(Program).Assembly,typeof(System.Reflection.AssemblyProductAttribute));
                if(product?.Product!="RemiMate"||version.Major!=1||version.Minor!=4||version.Build!=0)
                    throw new InvalidOperationException("1.4 identity");
                PortableUpdate.ValidateManualArchive(zipPath,new ReleaseVersion(version.Major,version.Minor,Math.Max(0,version.Build)),WindowsUpdateTrust.Platform);
                if(Directory.EnumerateFiles(updateFixture).Any(f=>!string.Equals(f,zipPath,StringComparison.OrdinalIgnoreCase)))
                    throw new InvalidOperationException("PE inspection must leave no temp binary");
                var drive=new DriveInfo(Path.GetPathRoot(updateFixture)!);
                if(string.Equals(drive.DriveFormat,"NTFS",StringComparison.OrdinalIgnoreCase))
                {
                    byte[] before=System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(zipPath));
                    if(!WindowsUpdateTrust.TryMarkInternetZone(zipPath)||!WindowsUpdateTrust.HasInternetZone(zipPath)||
                        !WindowsUpdateTrust.TryMarkInternetZone(zipPath)||
                        !before.SequenceEqual(System.Security.Cryptography.SHA256.HashData(File.ReadAllBytes(zipPath))))
                        throw new InvalidOperationException("NTFS internet zone mark/readback or ZIP integrity");
                    // Existing different/restricted markers are never overwritten.
                    string restricted=Path.Combine(updateFixture,"restricted.zip");File.Copy(zipPath,restricted);
                    File.WriteAllText(restricted+":Zone.Identifier","[ZoneTransfer]\r\nZoneId=4\r\n");
                    if(WindowsUpdateTrust.TryMarkInternetZone(restricted)||
                        !File.ReadAllText(restricted+":Zone.Identifier").Contains("ZoneId=4"))
                        throw new InvalidOperationException("restricted internet zone must not be downgraded");
                    updateSafetyResult="PASS native NTFS Internet Zone.Identifier readback, unchanged ZIP hash, Zone4 protection and manual PE preflight";
                    Console.WriteLine(updateSafetyResult);
                }
                else
                {
                    updateSafetyResult="PASS manual PE preflight; SKIP native ADS test (temporary storage not NTFS)";
                    Console.WriteLine(updateSafetyResult);
                }
            }
            finally{Directory.Delete(updateFixture,true);}
            var work = new PixelRect(-1920, 0, 0, 1040);
            var pet = new PixelRect(-180, 860, -40, 1012);
            foreach (bool occupied in new[] { true, false })
            {
                var card = PlacementPolicy.Place(work, pet, 326, 218, occupied, 10);
                if (!work.Contains(card) || pet.Intersects(card)) throw new InvalidOperationException("placement");
            }
            foreach (var screen in new[] { new PixelRect(0,0,1920,1040), new PixelRect(-1600,-800,0,100), new PixelRect(1920,0,4480,1400) })
            foreach (int scale in new[] { 1, 2 })
            foreach (int x in new[] { screen.Left + 8, (screen.Left + screen.Right) / 2, screen.Right - 148*scale })
            foreach (int y in new[] { screen.Top + 8, (screen.Top + screen.Bottom) / 2, screen.Bottom - 164*scale })
            {
                var anchor = new PixelRect(x,y,x+136*scale,y+148*scale);
                foreach (bool occupied in new[] { false,true })
                {
                    var result = PlacementPolicy.Place(screen, anchor, 326*scale, 218*scale, occupied, 10);
                    if (!screen.Contains(result)) throw new InvalidOperationException("DPI/multi-monitor layout");
                    if (result.Intersects(anchor) && screen.Width > 2*(326+136)*scale && screen.Height > (218+148)*scale)
                        throw new InvalidOperationException("avoidable overlap");
                }
            }
            var head=PlacementPolicy.PlaceAvoidingProbe(work,pet,326,218,false,10);
            if(head is not PixelRect headRect||headRect.Intersects(PlacementPolicy.HeadProbe(pet))||headRect.Intersects(pet))
                throw new InvalidOperationException("head placement must not cover own sampling strip");
            for(int i=0;i<100;i++)
            {
                bool selfOccupied=headRect.Intersects(PlacementPolicy.HeadProbe(pet));
                if(PlacementPolicy.PlaceAvoidingProbe(work,pet,326,218,selfOccupied,10)!=head)
                    throw new InvalidOperationException("head placement feedback");
            }
            var side=PlacementPolicy.PlaceAvoidingProbe(work,pet,326,218,true,10);
            if(side is PixelRect sideRect&&(sideRect.Intersects(pet)||sideRect.Intersects(PlacementPolicy.HeadProbe(pet))))
                throw new InvalidOperationException("true obstruction remains safe");
            if(PlacementPolicy.PlaceAvoidingProbe(new PixelRect(0,0,200,180),new PixelRect(20,20,180,160),326,218,false,10)!=null)
                throw new InvalidOperationException("too small safe screen must not overlap pet");
            var oldStartup=@"""C:\Old\GptAssistant.Windows.exe""";
            var newStartup=@"""C:\New\GptAssistant.Windows.exe""";
            if(!StartupPreference.IsOwnOtherCommand(oldStartup,newStartup)||
                StartupPreference.IsOwnOtherCommand(newStartup,newStartup)||
                StartupPreference.IsOwnOtherCommand(oldStartup+" --argument",newStartup)||
                StartupPreference.IsOwnOtherCommand(@"""\\network\share\GptAssistant.Windows.exe""",newStartup)||
                StartupPreference.IsOwnOtherCommand(@"""C:\Other\foreign.exe""",newStartup))
                throw new InvalidOperationException("explicit startup migration exact own path only");
            // Missing legacy JSON fields preserve the three independently configurable defaults.
            var legacy=System.Text.Json.JsonSerializer.Deserialize<AppSettings>("{}");
            if(legacy?.Statistics!=new StatisticsOptions()||legacy.EffectiveCardDisplay.Any)
                throw new InvalidOperationException("statistics default off");
            if(legacy?.CardTriggers!=new CardTriggerSettings()||legacy.RuntimeMode!=RunMode.Independent||legacy.AutoCheckUpdates||legacy.LastUpdateCheckUnix!=0)
                throw new InvalidOperationException("legacy independent/update-off/card trigger defaults");
            var runtimePreference=new AppSettings{RuntimeMode=RunMode.FollowCodex,AutoCheckUpdates=true,LastUpdateCheckUnix=123};
            var decoded=System.Text.Json.JsonSerializer.Deserialize<AppSettings>(System.Text.Json.JsonSerializer.Serialize(runtimePreference));
            if(decoded?.RuntimeMode!=RunMode.FollowCodex||!decoded.AutoCheckUpdates||decoded.LastUpdateCheckUnix!=123||decoded.Privacy.Online||decoded.Privacy.Sessions)
                throw new InvalidOperationException("independent release preferences do not broaden privacy");
            var changed=new AppSettings { CardTriggers=new CardTriggerSettings(false,true,true,30) };
            if(System.Text.Json.JsonSerializer.Deserialize<AppSettings>(System.Text.Json.JsonSerializer.Serialize(changed))?.CardTriggers!=changed.CardTriggers)
                throw new InvalidOperationException("independent card trigger settings round trip");
            var oldMotion=System.Text.Json.JsonSerializer.Deserialize<AppSettings>("""{"Motion":false,"Privacy":{"Sessions":true}}""");
            if(oldMotion?.Privacy.Sessions != true || oldMotion.Privacy.Mouse || oldMotion.Privacy.Online || oldMotion.Privacy.Screen ||
                System.Text.Json.JsonSerializer.Serialize(oldMotion).Contains("\"Motion\""))
                throw new InvalidOperationException("legacy motion removed without broadening consent");
            if (Profiles.All.Where(p => p.Id != "remielle").Any(p => Profiles.CardLabel(p.Id) != "小白") ||
                Profiles.CardLabel("remielle") != "小蕾米") throw new InvalidOperationException("shared card identity");
            var privacy = new PrivacyOptions();
            if (privacy.Sessions || privacy.Online || privacy.Mouse || privacy.Screen) throw new InvalidOperationException("privacy defaults");
            var click = new ClickFilter();
            if (click.Handle(0x201, new(10,10), 1, true, 6) ||
                !click.Handle(0x202, new(12,12), 200, true, 6)) throw new InvalidOperationException("click");
            click.Handle(0x201, new(10,10), 1, true, 6);
            click.Handle(0x200, new(40,10), 50, true, 6);
            if (click.Handle(0x202, new(10,10), 200, true, 6)) throw new InvalidOperationException("drag");
            click.Handle(0x201, new(10,10), 1, true, 6);
            if (click.Handle(0x202, new(10,10), 1000, true, 6)) throw new InvalidOperationException("hold");
            click.Handle(0x201, new(10,10), 1, false, 6);
            if (click.Handle(0x202, new(10,10), 100, true, 6)) throw new InvalidOperationException("foreign click");
            var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
            var window = new QuotaCard();
            var now = DateTimeOffset.Now;
            var sample = new QuotaSnapshot(now, new QuotaLimits("plus", new QuotaWindow(28, 300, now.AddHours(1)), new QuotaWindow(78, 10080, now.AddDays(1))), Live: true);
            string? previewDir = Environment.GetEnvironmentVariable("GPT_ASSISTANT_TEST_PREVIEW_DIR");
            if (!string.IsNullOrWhiteSpace(previewDir))
            {
                if (!Path.IsPathFullyQualified(previewDir)) throw new InvalidOperationException("preview destination");
                Directory.CreateDirectory(previewDir);
                if (Directory.EnumerateFileSystemEntries(previewDir).Any()) throw new InvalidOperationException("preview directory must be empty");
            }
            foreach (var profile in Profiles.All)
            {
                foreach (bool dark in new[] { false, true })
                {
                    window.ApplyTheme("light", profile.Id, darkOverride: dark);
                    window.Refresh(sample, profile.Id, "模拟额度 · 本地离线测试", now, false);
                    if (previewDir is not null)
                    {
                        var element = (FrameworkElement)window.Content;
                        var size = new Size(QuotaCard.CardWidth, QuotaCard.CardHeight);
                        element.Measure(size); element.Arrange(new Rect(size)); element.UpdateLayout();
                        var bitmap = new System.Windows.Media.Imaging.RenderTargetBitmap((int)(size.Width * 2), (int)(size.Height * 2), 192, 192, System.Windows.Media.PixelFormats.Pbgra32);
                        bitmap.Render(element);
                        SavePng(bitmap, Path.Combine(previewDir, profile.Id + (dark ? "-dark.png" : "-light.png")));
                    }
                }
                if (PetArtwork.Load(profile.Id) is not PetArtwork art) throw new InvalidOperationException("asset " + profile.Id);
                var motion = new MotionStateMachine(art.Timing, greet: false);
                motion.Receive(new MotionSignal(MotionSignalKind.Start, "demo"), now);
                if (art.Frame(motion.Current(now)) is not { } fixture) throw new InvalidOperationException("frame");
                if (previewDir is not null) SavePng(fixture, Path.Combine(previewDir, profile.Id + "-working.png"));
                if (art.Frame(new MotionPose(3,1), TimeSpan.FromMilliseconds(350)) is null) throw new InvalidOperationException("wave");
                art.SetHitFrame(null);
            }
            if(previewDir is not null)File.WriteAllText(Path.Combine(previewDir,"update-safety.txt"),updateSafetyResult+"\n");
            // Construct but never initialize/show an HWND for the fallback.
            var floating = new FloatingPet(() => throw new InvalidOperationException("unexpected callback"));
            floating.Close();
            window.Close(); app.Shutdown();
            return 0;
        }
        catch (Exception ex) { Console.Error.WriteLine("Offline self-test failed: " + ex.GetType().Name + ": " + ex.Message); return 1; }
    }
}
