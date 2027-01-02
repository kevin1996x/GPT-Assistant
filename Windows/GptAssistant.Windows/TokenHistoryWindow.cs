using System;
using System.Globalization;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using GptAssistant.Core;

namespace GptAssistant.Windows;

/// <summary>Independent native statistics window; opening it never changes card triggers.</summary>
internal sealed class TokenHistoryWindow : ToolPanelWindow
{
    private TokenHistory? _history;
    private Func<int,PlusExhaustionSummary?>? _plusSummary;
    private SubscriptionDate? _billingDate;
    private Func<SubscriptionDate?,bool>? _saveBillingDate;
    private Func<int?>? _resetCredits;
    private readonly TextBlock _credits = Text("", 14, true);
    private readonly StackPanel _rows = new();
    private readonly TextBlock _total = Text("", 18, true);
    private readonly TextBlock _plus = Text("", 12);
    private StackPanel? _plusSection;
    private TextBlock? _plusCoverage;
    private readonly Func<bool>? _plusVisible;
    private Func<int,PlusWindowUsageSummary?>? _windowUsage;
    private Func<bool>? _windowUsageVisible;
    private StackPanel? _windowUsageSection;
    private TextBlock? _windowUsageTotals,_windowUsageRows;
    private int _windowUsageDays=7;
    private readonly TextBlock _average=Text("",12,true);
    private int _averageDays=7;
    private readonly Func<int,bool>? _saveAverageDays;
    private BillingDateControl? _billingControl;
    private readonly ScrollViewer _scroll;
    private readonly ScrollViewer _plotScroll=new() {
        HorizontalScrollBarVisibility=ScrollBarVisibility.Auto,
        VerticalScrollBarVisibility=ScrollBarVisibility.Disabled,
        Margin=new Thickness(0,0,0,8),Visibility=Visibility.Collapsed
    };
    private bool _plotNeedsRecentEnd;
    private int _plottedDays;
    private bool _plottedWeekly;
    private PanelColors _colors;
    private int _days=7;
    private TokenChartOptions _options=new();
    private readonly Func<TokenChartOptions,bool>? _saveOptions;
    private readonly bool _dailyRequested;

    public TokenHistoryWindow(TokenHistory? history, Func<int,PlusExhaustionSummary?>? plusSummary = null,
        SubscriptionDate? billingDate = null, Func<SubscriptionDate?,bool>? saveBillingDate = null, Func<int?>? resetCredits = null, string theme="system", string profile="remielle", bool dailyRequested=false,TokenChartOptions? chartOptions=null,Func<TokenChartOptions,bool>? saveOptions=null,Func<bool>? plusVisible=null,int averageDays=7,Func<int,bool>? saveAverageDays=null,Func<int,PlusWindowUsageSummary?>? windowUsage=null,Func<bool>? windowUsageVisible=null)
    {
        _averageDays=averageDays is 7 or 30 or 60 or 90?averageDays:7;_saveAverageDays=saveAverageDays;
        _options=(chartOptions??new()).Normalize();_days=_options.Days;_saveOptions=saveOptions;_plusVisible=plusVisible;
        _dailyRequested=dailyRequested||history is not null;_windowUsage=windowUsage;_windowUsageVisible=windowUsageVisible;
        _history = history; _plusSummary = plusSummary; _billingDate = billingDate; _saveBillingDate = saveBillingDate; _resetCredits=resetCredits;
        Title = "RemiMate · 统计与套餐"; Width = 650; Height = 590; MinWidth = 500; MinHeight = 410;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        _colors=PanelColors.Apply(this,theme,profile);
        var layout = new StackPanel { Margin = new Thickness(22, 17, 22, 18) };

        var top = new StackPanel();
        PanelInformation.Add(top,"统计与套餐",StatisticsLabels.Reference,_colors,Text("统计与套餐",22,true));
        if(_dailyRequested)
            PanelInformation.Add(top,"Token 消耗图","输入+输出（缓存、推理不重复）。未知不等于0。"+StatisticsLabels.Reference+" 本机有界读取：最多48文件、每尾1 MiB、合计24 MiB。",_colors);

        var controls = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 9) };
        var seven = new RadioButton { Content = "近 7 天", GroupName = "TokenRange", IsChecked = _days==7,
            Margin = new Thickness(0, 0, 20, 0) };
        var thirty = new RadioButton { Content = "近 30 天", GroupName = "TokenRange", IsChecked=_days==30,Margin=new Thickness(0,0,20,0) };
        var ninety = new RadioButton { Content = "近 90 天", GroupName = "TokenRange", IsChecked=_days==90 };
        seven.Foreground=thirty.Foreground=ninety.Foreground=_colors.Foreground;
        controls.Children.Add(seven); controls.Children.Add(thirty);controls.Children.Add(ninety);
        top.Children.Add(controls);
        var choices=new WrapPanel {Margin=new Thickness(0,0,0,8)};
        var style=new ComboBox {ItemsSource=new[]{"柱状图","折线图","柱线组合"},SelectedIndex=_options.Style=="line"?1:_options.Style=="combined"?2:0,
            MinWidth=108,Margin=new Thickness(0,0,10,0)};
        AutomationProperties.SetName(style,"图表类型");
        var group=new ComboBox {ItemsSource=new[]{"按日","按周"},SelectedIndex=_options.Weekly?1:0,MinWidth=78};
        AutomationProperties.SetName(group,"汇总周期");
        choices.Children.Add(style);choices.Children.Add(group);top.Children.Add(choices);
        _total.Margin = new Thickness(0, 0, 0, 6); top.Children.Add(_total);
        // Keep the chart and its controls together; detailed rows remain below
        // the optional account sections. The viewport survives routine refreshes.
        top.Children.Add(_plotScroll);
        _plotScroll.LayoutUpdated+=(_,_)=>{
            if(!_plotNeedsRecentEnd||_plotScroll.Content is not TokenPlot plot||
                _plotScroll.ViewportWidth<=0||Math.Abs(_plotScroll.ExtentWidth-plot.ActualWidth)>1||
                plot.ActualWidth<=0)return;
            _plotNeedsRecentEnd=false;
            _plotScroll.ScrollToRightEnd();
        };

        if (!_dailyRequested)
        {
            _total.Visibility=choices.Visibility=Visibility.Collapsed;
            if (_plusSummary is null) controls.Visibility=Visibility.Collapsed;
        }
        if (_plusSummary is not null)
        {
            _plusSection=new StackPanel();
            _plusCoverage=PanelInformation.Add(_plusSection,StatisticsLabels.PlusCount,"",_colors);
            _plus.Foreground = _colors.Muted; _plus.Margin = new Thickness(0, 0, 0, 8);
            _plusSection.Children.Add(_plus);
            var averageLine=new WrapPanel {Margin=new Thickness(0,0,0,8)};
            var averageRange=new ComboBox {ItemsSource=new[]{7,30,60,90},SelectedItem=_averageDays,MinWidth=66,Margin=new Thickness(0,0,10,0)};
            AutomationProperties.SetName(averageRange,"日均统计天数");
            averageLine.Children.Add(new TextBlock {Text="日均 · 近",VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,5,0)});
            averageLine.Children.Add(averageRange);
            averageLine.Children.Add(new TextBlock {Text="天",VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,8,0)});
            _average.VerticalAlignment=VerticalAlignment.Center;averageLine.Children.Add(_average);_plusSection.Children.Add(averageLine);
            averageRange.SelectionChanged+=(_,_)=>{if(averageRange.SelectedItem is int n){_averageDays=n;_saveAverageDays?.Invoke(n);Draw();}};
            top.Children.Add(_plusSection);
        }
        if(_windowUsage is not null)
        {
            _windowUsageSection=new StackPanel {Margin=new Thickness(0,4,0,10)};
            PanelInformation.Add(_windowUsageSection,StatisticsLabels.PlusUsage,"只统计已触底的 Plus 5 小时窗口，每窗一次，未触底不纳入。Token 为本机可读记录中的实际消耗；其他设备、日志缺失或部分观察可能偏低，显示部分或未知。均值只计有效数值样本；无样本/— 不表示0，0是明确读取的0。"+StatisticsLabels.Reference+"",_colors);
            var range=new ComboBox{ItemsSource=new[]{7,30,60,90},SelectedItem=7,MinWidth=70,Margin=new Thickness(0,0,7,6)};
            AutomationProperties.SetName(range,"触底前 Token 统计天数");
            var line=new WrapPanel();line.Children.Add(new TextBlock{Text="近",VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(0,0,6,0)});
            line.Children.Add(range);line.Children.Add(new TextBlock{Text="天",VerticalAlignment=VerticalAlignment.Center});_windowUsageSection.Children.Add(line);
            _windowUsageTotals=Text("",14,true);_windowUsageRows=Text("",12);
            _windowUsageSection.Children.Add(_windowUsageTotals);_windowUsageSection.Children.Add(_windowUsageRows);
            range.SelectionChanged+=(_,_)=>{if(range.SelectedItem is int d){_windowUsageDays=d;RefreshWindowUsage();}};
            top.Children.Add(_windowUsageSection);
        }
        if (_resetCredits is not null)
        {
            _credits.Foreground = _colors.Foreground;
            PanelInformation.Add(top,"可用重置","仅显示官方只读查询返回的剩余次数；未知表示未返回，不是 0。",_colors,_credits);
            RefreshCredits();
        }
        if (_saveBillingDate is not null)
        {
            _billingControl=new BillingDateControl(_billingDate, next=>{
                if (_saveBillingDate?.Invoke(next)!=true) return false;
                _billingDate=next; return true;
            },_colors);
            top.Children.Add(_billingControl);
        }
        layout.Children.Add(top);layout.Children.Add(_rows);
        _scroll = new ScrollViewer { Content=layout,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled };
        Content = _scroll;
        seven.Checked += (_,_) => SetRange(7); thirty.Checked += (_,_) => SetRange(30);ninety.Checked+=(_,_)=>SetRange(90);
        style.SelectionChanged+=(_,_)=>SetOptions(_options with {Style=style.SelectedIndex==1?"line":style.SelectedIndex==2?"combined":"bar"});
        group.SelectionChanged+=(_,_)=>SetOptions(_options with {Weekly=group.SelectedIndex==1});
        Closed += (_,_) => ClearHistory();
        Draw();
    }

    private static TextBlock Text(string text,double size,bool bold=false) => new()
    {
        Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap,
        FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal,
        FontFamily = new FontFamily("Segoe UI, Microsoft YaHei UI")
    };
    private static string Number(long n) => n.ToString("N0", CultureInfo.CurrentCulture);
    private static string Observed(PlusExhaustionSummary? value) =>
        value?.KnownTotal is int known ? Number(known) + " 次" : "未知";
    private void SetRange(int days)=>SetOptions(_options with {Days=days});
    private void SetOptions(TokenChartOptions next)
    {
        var oldDays=_days;
        _options=next.Normalize();_days=_options.Days;_saveOptions?.Invoke(_options);
        Draw();if(oldDays!=_days)_scroll.ScrollToTop();
    }
    public void UpdateTheme(string theme,string profile)
    {
        _colors=PanelColors.Retheme(this,theme,profile);
        if(_plotScroll.Content is TokenPlot plot)plot.UpdateColors(_colors);
    }
    public void UpdateBillingDate(SubscriptionDate? date){_billingDate=date;_billingControl?.UpdateSavedDate(date);}

    private void RefreshWindowUsage()
    {
        if(_windowUsageSection==null)return;
        bool visible=_windowUsageVisible?.Invoke()??true;
        _windowUsageSection.Visibility=visible?Visibility.Visible:Visibility.Collapsed;
        var summary=visible?_windowUsage?.Invoke(_windowUsageDays):null;
        _windowUsageTotals!.Text=!visible?"":summary?.Average is decimal amount?
            "平均 "+amount.ToString("#,0.#",CultureInfo.InvariantCulture)+" Token · "+summary.Samples+" / "+summary.Windows.Count+" 个有效样本":
            "平均 未知 · 0 个有效样本";
        _windowUsageRows!.Text=!visible?"":summary?.Windows.Count>0?
            string.Join("\n",summary.Windows.Reverse().Select(w=>w.Completed.ToLocalTime().ToString("MM/dd HH:mm")+" · "+(w.Tokens is long n?TokenBatch.FormatTotal(n)+" Token":"未知")+"（本机部分）")):
            "暂无已确认记录";
    }
    private void Draw()
    {
        _rows.Children.Clear();
        RefreshWindowUsage();
        bool showPlus=_plusSummary is not null&&(_plusVisible?.Invoke()??true);
        var plus=showPlus?_plusSummary!(_days):null;
        if(_plusSection is not null)_plusSection.Visibility=showPlus?Visibility.Visible:Visibility.Collapsed;
        if(showPlus)
        {
            int[] spans=[1,7,30,60,90];
            var summaries=spans.Select(n=>n==_days?plus:_plusSummary!(n)).ToArray();
            _plus.Text=string.Join(" · ",spans.Select((n,i)=>(n==1?"今日":n+" 天")+" "+Observed(summaries[i])));
            var average=summaries[Array.IndexOf(spans,_averageDays)];
            _average.Text=(average?.ObservedDailyAverageLabel??"—")+(average?.ObservedDailyAverage is not null?" 次/日":"");
            if(_plusCoverage!=null)_plusCoverage.Text="仅当前已验证 Plus 的本机观察，每 5 小时窗口计一次；未知非0。日均 = 触底次数 ÷ 有效观察日（0 纳入，未知不纳入；无观察显示 —）。"+StatisticsLabels.Reference+"\n已观察天数："+string.Join(" · ",spans.Select((n,i)=>(n==1?"今日":n+" 天")+" "+(summaries[i]?.ObservedDays??0)+"/"+n));
        }
        else { _plus.Text="";_average.Text="";if(_plusCoverage!=null)_plusCoverage.Text=""; }

        if(_history is null)
        {
            _plotScroll.Visibility=Visibility.Collapsed;
            _plotScroll.Content=null;_plotNeedsRecentEnd=false;
            if(_dailyRequested)_total.Text="Token 消耗图：未知（暂无可靠记录）";
            if(plus is not null)
            {
                // Keep the existing date interval; hide only wholly unobserved rows.
                var plusDays=plus.Days.Select(day=>new TokenHistoryDay(day.Date,day.Count is int n?(long?)n:null)).ToArray();
                foreach(var bucket in TokenChartModel.Buckets(plusDays,_days,_dailyRequested&&_options.Weekly).Reverse())
                    if(bucket.Total is decimal total)
                    {
                        string date=bucket.Start.ToString("MM/dd",CultureInfo.InvariantCulture)+
                            (bucket.End==bucket.Start?"":"–"+bucket.End.ToString("MM/dd",CultureInfo.InvariantCulture));
                        _rows.Children.Add(Text(date+"    "+Number((long)total)+" 次",13));
                    }
            }
            if((_dailyRequested||showPlus)&&_rows.Children.Count==0)_rows.Children.Add(Text("暂无记录",13));
            if(_dailyRequested)_rows.Children.Add(Text("请检查本地会话目录与权限。",12));
            else if(!showPlus&&_windowUsageSection?.Visibility!=Visibility.Visible&&_resetCredits is null&&_saveBillingDate is null)_rows.Children.Add(Text("暂无可显示的统计。",13));
            return;
        }
        var buckets=TokenChartModel.Buckets(_history.Days,_days,_options.Weekly);
        int known=buckets.Sum(b=>b.KnownDays);
        decimal sum=buckets.Where(b=>b.Total.HasValue).Sum(b=>b.Total!.Value);
        _total.Text="近 "+_days+" 天已记录："+(known==0?"未知":TokenBatch.FormatTotal(sum)+" Token")+
            "（"+known+"/"+_days+" 天有记录）";
        if(_plotScroll.Content is TokenPlot existing&&_plottedDays==_days&&_plottedWeekly==_options.Weekly)
            existing.UpdateStyle(_options.Style);
        else
        {
            _plottedDays=_days;_plottedWeekly=_options.Weekly;
            _plotNeedsRecentEnd=true;
            _plotScroll.Content=new TokenPlot(buckets,_options.Style,_colors);
        }
        _plotScroll.Visibility=Visibility.Visible;
        foreach(var bucket in buckets.Reverse())
        {
            var observed=plus?.Days.Where(x=>x.Date>=bucket.Start&&x.Date<=bucket.End&&x.Count.HasValue).ToArray()
                ??Array.Empty<PlusExhaustionDay>();
            // Deliberately filter the detailed list, not graph buckets or coverage.
            // Zero is a real observation; a partly known week/other metric remains.
            if(!bucket.Total.HasValue&&observed.Length==0)continue;
            var row=new Grid {Margin=new Thickness(0,3,0,3),MinHeight=25};
            row.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(_options.Weekly?120:70)});
            row.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(1,GridUnitType.Star)});
            if(plus is not null)row.ColumnDefinitions.Add(new ColumnDefinition {Width=new GridLength(95)});
            string dateLabel=bucket.Start.ToString("MM/dd",CultureInfo.InvariantCulture)+
                (bucket.End==bucket.Start?"":"–"+bucket.End.ToString("MM/dd",CultureInfo.InvariantCulture));
            var date=Text(dateLabel,12);
            date.VerticalAlignment=VerticalAlignment.Center;row.Children.Add(date);
            string amount=bucket.Total is decimal value?TokenBatch.FormatTotal(value):"未知";
            var amountLabel=Text(amount,12,true);
            amountLabel.HorizontalAlignment=HorizontalAlignment.Right;amountLabel.VerticalAlignment=VerticalAlignment.Center;
            Grid.SetColumn(amountLabel,1);row.Children.Add(amountLabel);
            if(plus is not null)
            {
                var detail=Text("5h "+(observed.Length==0?"未知":Number(observed.Sum(x=>(long)x.Count!.Value))),11);
                detail.Foreground=_colors.Muted;detail.HorizontalAlignment=HorizontalAlignment.Right;detail.VerticalAlignment=VerticalAlignment.Center;
                Grid.SetColumn(detail,2);row.Children.Add(detail);
            }
            row.ToolTip=bucket.Start.ToString("yyyy-MM-dd",CultureInfo.InvariantCulture)+
                (bucket.Start==bucket.End?"":" 至 "+bucket.End.ToString("yyyy-MM-dd",CultureInfo.InvariantCulture))+"："+amount+
                " Token，"+bucket.KnownDays+"/"+bucket.Days+" 天有记录";
            AutomationProperties.SetName(row,(string)row.ToolTip);_rows.Children.Add(row);
        }
        if(_rows.Children.Count==0)_rows.Children.Add(Text("暂无记录",13));
    }

    private void RefreshCredits()
    {
        int? value=_resetCredits?.Invoke();
        _credits.Text="可用重置：" + (value is int n && n>=0 ? Number(n)+" 次" : "未知");
    }
    public void RefreshAccountDetails()
    {
        if (_resetCredits is not null) RefreshCredits();
        if (_plusSummary is not null || _windowUsage is not null) Draw();
    }

    private void ClearHistory()
    {
        _history=null; _plusSummary=null; _saveBillingDate=null; _billingDate=null; _resetCredits=null;
        _plotNeedsRecentEnd=false;_plotScroll.Content=null;_plotScroll.Visibility=Visibility.Collapsed;
        _rows.Children.Clear(); _total.Text=""; _plus.Text=""; _billingControl?.ClearDisplay(); _credits.Text="";
        _windowUsage=null;_windowUsageVisible=null;
        if(_windowUsageSection is not null)_windowUsageSection.Visibility=Visibility.Collapsed;
        if(_windowUsageTotals is not null)_windowUsageTotals.Text="";
        if(_windowUsageRows is not null)_windowUsageRows.Text="";
    }
}

/// Clickable explanations, not permanent prose competing with the status.
internal static class PanelInformation
{
    public static TextBlock Add(Panel parent,string title,string explanation,PanelColors colors,TextBlock? heading=null)
    {
        var header=new DockPanel { Margin=new Thickness(0,8,0,4) };
        var info=new Button { Content="ⓘ", Padding=new Thickness(6,2,6,2), Margin=new Thickness(8,0,0,0),
            FontSize=15,FontWeight=FontWeights.SemiBold,MinWidth=28,MinHeight=24,
            Foreground=colors.Accent,Background=colors.Background,BorderBrush=colors.BorderBrush };
        AutomationProperties.SetName(info,title+"说明");
        DockPanel.SetDock(info,Dock.Right);header.Children.Add(info);
        header.Children.Add(heading??new TextBlock {Text=title,FontSize=14,FontWeight=FontWeights.SemiBold,VerticalAlignment=VerticalAlignment.Center});
        var text=new TextBlock {Text=explanation,TextWrapping=TextWrapping.Wrap,Foreground=colors.Muted,
            FontSize=12,Visibility=Visibility.Collapsed,Margin=new Thickness(0,3,0,8)};
        info.Click+=(_,_)=>text.Visibility=text.Visibility==Visibility.Visible?Visibility.Collapsed:Visibility.Visible;
        parent.Children.Add(header);parent.Children.Add(text);return text;
    }
}

// A saved civil date collapses the editor. Only a successful save changes the summary.
internal sealed class BillingDateControl : StackPanel
{
    private SubscriptionDate? _saved;
    private readonly TextBlock _summary;
    private readonly StackPanel _editor;
    private readonly ComboBox _kind;
    private readonly DatePicker _picker;
    private readonly Button _modify;
    private readonly TextBlock _error;
    public BillingDateControl(SubscriptionDate? current,Func<SubscriptionDate?,bool> save,PanelColors colors)
    {
        _saved=current;Margin=new Thickness(0,0,0,10);
        PanelInformation.Add(this,"手动订阅日期","按本地自然日计算续费或到期时间，与额度刷新时间无关；不查询账号。",colors);
        var line=new DockPanel {Margin=new Thickness(0,0,0,6)};
        _modify=new Button {Padding=new Thickness(12,4,12,4)};
        DockPanel.SetDock(_modify,Dock.Right);line.Children.Add(_modify);
        _summary=new TextBlock {TextWrapping=TextWrapping.Wrap,VerticalAlignment=VerticalAlignment.Center};
        line.Children.Add(_summary);Children.Add(line);
        _editor=new StackPanel {Margin=new Thickness(0,4,0,0)};
        var inputs=new DockPanel();
        _kind=new ComboBox {ItemsSource=new[]{"续费日","到期日"},MinWidth=82,Margin=new Thickness(0,0,8,0)};
        DockPanel.SetDock(_kind,Dock.Left);inputs.Children.Add(_kind);
        _picker=new DatePicker();inputs.Children.Add(_picker);_editor.Children.Add(inputs);
        _error=new TextBlock {Foreground=colors.Red,Margin=new Thickness(0,4,0,4),TextWrapping=TextWrapping.Wrap};_editor.Children.Add(_error);
        var buttons=new WrapPanel {HorizontalAlignment=HorizontalAlignment.Right};
        Button Button(string title,Action action)
        {
            var b=new Button {Content=title,Padding=new Thickness(12,4,12,4),Margin=new Thickness(8,0,0,0)};
            b.Click+=(_,_)=>action();buttons.Children.Add(b);return b;
        }
        void Persist(SubscriptionDate? value)
        {
            if (!save(value)) {_error.Text="未保存，原日期保持不变";return;}
            _saved=value;Collapse();
        }
        Button("清除",()=>Persist(null));
        Button("取消",Collapse);
        Button("保存",()=>{
            if (_picker.SelectedDate is not DateTime selected) {_error.Text="请选择有效日期。";return;}
            var value=SubscriptionDate.Create(_kind.SelectedIndex==1?SubscriptionDateKind.Expiry:SubscriptionDateKind.Renewal,DateOnly.FromDateTime(selected));
            if (value is null) {_error.Text="日期无效，请核对。";return;}
            Persist(value);
        });
        _editor.Children.Add(buttons);Children.Add(_editor);
        _modify.Click+=(_,_)=>Expand();
        Collapse();
    }
    private void Expand()
    {
        _kind.SelectedIndex=_saved?.Kind==SubscriptionDateKind.Expiry?1:0;
        _picker.SelectedDate=_saved?.CalendarDate?.ToDateTime(TimeOnly.MinValue);
        _error.Text="";_editor.Visibility=Visibility.Visible;_modify.Visibility=Visibility.Collapsed;
    }
    private void Collapse()
    {
        _summary.Text=SubscriptionDateWindow.Label(_saved);
        _modify.Content=_saved is null?"设置日期…":"修改";
        _modify.Visibility=Visibility.Visible;_editor.Visibility=Visibility.Collapsed;
        _error.Text="";
    }
    public void UpdateSavedDate(SubscriptionDate? date)
    {
        _saved=date;
        if(_editor.Visibility!=Visibility.Visible)Collapse();
        else _summary.Text=SubscriptionDateWindow.Label(_saved);
    }
    public void ClearDisplay()
    {
        _saved=null;_summary.Text="";_picker.SelectedDate=null;_error.Text="";
        _editor.Visibility=Visibility.Collapsed;
    }
}

/// Manual subscription date only, no query/inference or session consent dependency.
internal sealed class SubscriptionDateWindow : ToolPanelWindow
{
    private readonly BillingDateControl _editor;
    public void UpdateBillingDate(SubscriptionDate? date)=>_editor.UpdateSavedDate(date);
    public static string Label(SubscriptionDate? date)
    {
        if (date?.IsValid != true || date.DaysRemaining(DateTimeOffset.Now) is not int remaining)
            return "手动订阅日期：未设置";
        var kind = date.Kind==SubscriptionDateKind.Renewal ? "续费日" : "到期日";
        return kind + "：" + date.DateLabel + " · " +
            (remaining == 0 ? "今天" : remaining < 0 ? "已过日期，待核对" : "剩余 " + remaining + " 天");
    }

    public SubscriptionDateWindow(SubscriptionDate? current, Func<SubscriptionDate?,bool> save, string theme="system", string profile="remielle")
    {
        var colors=PanelColors.Apply(this,theme,profile);
        Title="RemiMate · 手动订阅日期"; Width=440; Height=300; MinHeight=200; MinWidth=400;
        WindowStartupLocation=WindowStartupLocation.CenterScreen; ShowInTaskbar=false;
        _editor=new BillingDateControl(current,save,colors){Margin=new Thickness(20)};
        Content=new ScrollViewer {Content=_editor,VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
    }
}


// A fixed-height, horizontally scrollable plot; exact values and coverage are
// available in the accompanying accessible rows. Unknown buckets have no marks.
internal sealed class TokenPlot : FrameworkElement
{
    private readonly IReadOnlyList<TokenChartBucket> _buckets;
    private string _style;
    private PanelColors _colors;
    public TokenPlot(IReadOnlyList<TokenChartBucket> buckets,string style,PanelColors colors)
    {
        _buckets=buckets;_style=style;_colors=colors;
        Width=Math.Max(430,buckets.Count*16+52);Height=175;
        UpdateStyle(style);
    }
    public void UpdateStyle(string style)
    {
        _style=style;
        AutomationProperties.SetName(this,"Token 消耗图："+style+"，详细数值见下方列表");
        InvalidateVisual();
    }
    public void UpdateColors(PanelColors colors){_colors=colors;InvalidateVisual();}
    protected override void OnRender(DrawingContext dc)
    {
        base.OnRender(dc);
        if(_buckets.Count==0)return;
        const double left=34,top=10,bottom=138;
        double span=Math.Max(1,ActualWidth-left-16),step=span/_buckets.Count;
        decimal max=Math.Max(1,_buckets.Max(b=>b.Total??0));
        double X(int i)=>left+step*(i+.5);
        double Y(decimal value)=>bottom-(bottom-top)*(double)(value/max);
        // Track is decorative; the semantic marks and zero dots use ink/accent.
        dc.DrawLine(new Pen(_colors.Muted,1),new Point(left,bottom),new Point(left+span,bottom));
        dc.DrawLine(new Pen(_colors.Track,1),new Point(left,top),new Point(left+span,top));
        if(_style is "bar" or "combined")
            for(int i=0;i<_buckets.Count;i++)if(_buckets[i].Total is decimal value)
            {
                if(value==0){dc.DrawEllipse(_colors.Accent,null,new Point(X(i),bottom),2.4,2.4);continue;}
                dc.DrawRectangle(_colors.Accent,null,new Rect(X(i)-step*.28,Y(value),Math.Max(2,step*.56),bottom-Y(value)));
            }
        if(_style is "line" or "combined")
        {
            var ink=new Pen(_colors.Foreground,2);
            foreach(var edge in TokenChartModel.Segments(_buckets))
                dc.DrawLine(ink,new Point(X(edge.Start),Y(_buckets[edge.Start].Total!.Value)),
                    new Point(X(edge.End),Y(_buckets[edge.End].Total!.Value)));
            for(int i=0;i<_buckets.Count;i++)if(_buckets[i].Total is decimal value)
                dc.DrawEllipse(_colors.Foreground,new Pen(_colors.Background,1),new Point(X(i),Y(value)),2.5,2.5);
        }
        int interval=Math.Max(1,(int)Math.Ceiling(54/step));
        double dpi=VisualTreeHelper.GetDpi(this).PixelsPerDip;
        for(int i=0;i<_buckets.Count;i++)if(i%interval==0||(_buckets.Count-1==i&&i%interval>=interval/2))
        {
            var text=new FormattedText(_buckets[i].Start.ToString("MM/dd",CultureInfo.InvariantCulture),CultureInfo.InvariantCulture,FlowDirection.LeftToRight,
                new Typeface("Segoe UI"),11,_colors.Muted,dpi);
            dc.DrawText(text,new Point(X(i)-text.Width/2,bottom+6));
        }
    }
}
