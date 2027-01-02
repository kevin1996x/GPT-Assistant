using System;
using System.Linq;
using System.Collections.Generic;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Automation;
using System.Windows.Media;
using GptAssistant.Core;

namespace GptAssistant.Windows;

internal sealed class TokenDetailWindow:ToolPanelWindow
{
    private readonly StackPanel _rows=new();
    private readonly ComboBox _range=new(){ItemsSource=new[]{"会话与任务","今天","近 7 天","近 30 天"},SelectedIndex=0,MinWidth=130};
    private sealed record Choice(Guid? Id,string Label);
    private readonly ComboBox _sessions=new(){DisplayMemberPath=nameof(Choice.Label),Width=230,MaxDropDownHeight=320};
    private readonly ComboBox _tasks=new(){DisplayMemberPath=nameof(Choice.Label),Width=210,MaxDropDownHeight=320};
    private readonly WrapPanel _pickers=new(){Margin=new Thickness(0,0,0,8)};
    private readonly TokenDetailSelection _selection=new();
    private IReadOnlyList<TokenSessionOption> _options=Array.Empty<TokenSessionOption>();
    private bool _syncSelection;
    private readonly TokenColumnSizing _sizing=new();
    private readonly List<Grid> _tableGrids=new();
    private StackPanel? _tableBody;
    private ScrollViewer? _tableScroll;
    private double _tableOffset;
    private readonly Button _previous=new(){Content="上一页",Margin=new Thickness(0,0,8,0)};
    private readonly Button _next=new(){Content="下一页",Margin=new Thickness(8,0,0,0)};
    private readonly TextBlock _pageLabel=new(){VerticalAlignment=VerticalAlignment.Center};
    private readonly WrapPanel _pages=new(){Margin=new Thickness(0,7,0,0)};
    private int _page;
    private const int PageSize=40;
    private readonly TextBlock _query=new(){Text="暂无记录",VerticalAlignment=VerticalAlignment.Center,TextWrapping=TextWrapping.Wrap};
    private readonly Button _refresh=new(){Content="刷新",Margin=new Thickness(10,0,8,0),Padding=new Thickness(9,3,9,3)};
    private TokenAccounting? _book;
    private DateTimeOffset _now;
    private PanelColors _colors;
    public TokenDetailWindow(string theme,string profile,Action refresh)
    {
        Title="RemiMate · Token 详情";Width=720;Height=590;MinWidth=340;MinHeight=300;WindowStartupLocation=WindowStartupLocation.CenterScreen;ResizeMode=ResizeMode.CanResize;
        _colors=PanelColors.Apply(this,theme,profile);
        var root=new StackPanel{Margin=new Thickness(18)};
        root.Children.Add(Label("Token 详情",21,true));
        PanelInformation.Add(root,"本地 Token 构成与效率","本机可见记录，可能不完整；非套餐扣减。输入+输出；缓存属于输入，推理属于输出，不重复相加。缓存命中率=缓存输入÷输入；未知不等于 0。任务与会话去重，运行及工具时间按区间并集；速度为有效生成阶段估算。未证明首 Token 时间时不显示 TTFT。"+StatisticsLabels.Reference+" 会话标题仅在本窗口打开并获授权时从本机固定标题索引匹配，不读取正文、不上传或保存；无法核验时显示未命名会话。",_colors);
        var controls=new WrapPanel{Margin=new Thickness(0,6,0,12)};
        AutomationProperties.SetName(_range,"Token详情范围");controls.Children.Add(_range);controls.Children.Add(_refresh);controls.Children.Add(_query);root.Children.Add(controls);
        AutomationProperties.SetName(_sessions,"会话选择");AutomationProperties.SetName(_tasks,"任务选择");
        var sessionBox=new StackPanel{Margin=new Thickness(0,0,8,6)};sessionBox.Children.Add(Label("会话",12,true));sessionBox.Children.Add(_sessions);
        var taskBox=new StackPanel{Margin=new Thickness(0,0,0,6)};taskBox.Children.Add(Label("任务",12,true));taskBox.Children.Add(_tasks);
        _pickers.Children.Add(sessionBox);_pickers.Children.Add(taskBox);root.Children.Add(_pickers);
        _sessions.SelectionChanged+=(_,_)=>{if(!_syncSelection&&_sessions.SelectedItem is Choice c&&c.Id is Guid id&&_selection.SelectSession(id,_options)){_page=0;SyncPickers();Draw();}};
        _tasks.SelectionChanged+=(_,_)=>{if(!_syncSelection&&_tasks.SelectedItem is Choice c&&_selection.SelectTask(c.Id,_options)){_tasks.ToolTip=c.Label;_page=0;Draw();}};
        _pages.Children.Add(_previous);_pages.Children.Add(_pageLabel);_pages.Children.Add(_next);
        _previous.Click+=(_,_)=>{if(_page>0){_page--;Draw();}};_next.Click+=(_,_)=>{_page++;Draw();};
        root.Children.Add(_rows);root.Children.Add(_pages);Content=new ScrollViewer{Content=root,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};
        _range.SelectionChanged+=(_,_)=>{_page=0;Draw();};
        _refresh.Click+=(_,_)=>refresh();
        Closed+=(_,_)=>{_book?.ClearTitles();_book=null;_selection.Clear();_options=Array.Empty<TokenSessionOption>();_sizing.Clear();SyncPickers();_rows.Children.Clear();_tableGrids.Clear();_tableBody=null;_tableScroll=null;};SyncPickers();Draw();
    }
    private TextBlock Label(string text,double size=13,bool bold=false,Brush? brush=null)=>new(){Text=text,FontSize=size,FontWeight=bold?FontWeights.SemiBold:FontWeights.Normal,TextWrapping=TextWrapping.Wrap,Foreground=brush??_colors.Foreground,Margin=new Thickness(0,0,0,5)};
    private static string N(long? x)=>x is long v?TokenBatch.FormatTotal(v):"未知";
    private static string Duration(TimeSpan? span)=>TokenBatch.DurationLabel(span);
    private static string Speed(double? value)=>value is double d&&double.IsFinite(d)&&d>0?"≈"+Math.Round(d).ToString(CultureInfo.InvariantCulture)+" tok/s":"未知";
    private StackPanel Breakdown(AccountedUsage a)
    {
        var box=new StackPanel();
        box.Children.Add(Label("总 Token："+N(a.Total),17,true));
        box.Children.Add(Label("输入："+N(a.Input)+"　输出："+N(a.Output)));
        box.Children.Add(Label("缓存输入："+N(a.CachedInput)+"　未缓存输入："+N(a.UncachedInput)));
        box.Children.Add(Label("推理输出（输出子集）："+N(a.ReasoningOutput)));
        box.Children.Add(Label("缓存命中率："+(a.CacheRate is decimal c?c.ToString("0.#",CultureInfo.InvariantCulture)+"%":"未知")));
        return box;
    }
    private void SyncPickers()
    {
        _syncSelection=true;
        try
        {
            string stamp(DateTimeOffset time)=>time.ToLocalTime().ToString("MM-dd HH:mm:ss",CultureInfo.InvariantCulture);
            var baseLabels=_options.Select(o=>(o.Id,Label:(o.Title??"未命名会话")+" · "+stamp(o.Latest))).ToArray();
            var duplicates=baseLabels.GroupBy(x=>x.Label).SelectMany(g=>g.OrderBy(x=>x.Id).Select((x,i)=>(x.Id,Label:g.Count()>1?x.Label+" · 同名 "+(i+1):x.Label)))
                .ToDictionary(x=>x.Id,x=>x.Label);
            var choices=baseLabels.Select(o=>new Choice(o.Id,duplicates[o.Id])).ToList();
            if(_selection.Session is Guid missing&&!choices.Any(c=>c.Id==missing))choices.Insert(0,new Choice(missing,"所选会话暂不可见"));
            _sessions.ItemsSource=choices;
            _sessions.SelectedItem=choices.FirstOrDefault(c=>c.Id==_selection.Session);
            _sessions.ToolTip=(_sessions.SelectedItem as Choice)?.Label;
            _sessions.IsEnabled=choices.Count>0;
            var session=_options.FirstOrDefault(o=>o.Id==_selection.Session);
            var tasks=new List<Choice>();
            if(session!=null)
            {
                tasks.Add(new(null,"所有任务（累计）"));
                var times=session.Tasks.Select(t=>(t.Id,Label:stamp(t.Start)+(t.End.HasValue?" · 已结束":" · 未观察到结束"))).ToArray();
                var taskLabels=times.GroupBy(x=>x.Label).SelectMany(g=>g.OrderBy(x=>x.Id).Select((x,i)=>(x.Id,Label:g.Count()>1?x.Label+" · "+(i+1):x.Label)))
                    .ToDictionary(x=>x.Id,x=>x.Label);
                tasks.AddRange(times.Select(t=>new Choice(t.Id,taskLabels[t.Id])));
            }
            if(_selection.Session.HasValue&&!tasks.Any(c=>c.Id==_selection.Turn))tasks.Insert(0,new Choice(_selection.Turn,"所选任务暂不可见"));
            _tasks.ItemsSource=tasks;
            _tasks.SelectedItem=tasks.FirstOrDefault(c=>c.Id==_selection.Turn);
            _tasks.ToolTip=(_tasks.SelectedItem as Choice)?.Label;
            _tasks.IsEnabled=session!=null;
        }
        finally{_syncSelection=false;}
    }
    private double AvailableColumns()=>_tableScroll is {} scroll&&scroll.ViewportWidth>0&&double.IsFinite(scroll.ViewportWidth)?
        scroll.ViewportWidth:Math.Max(260,(double.IsFinite(ActualWidth)&&ActualWidth>0?ActualWidth:Width)-54);
    private void ApplyColumnWidths()
    {
        if(_tableBody==null)return;
        var widths=_sizing.Widths(AvailableColumns());
        _tableBody.Width=widths.Sum();
        foreach(var row in _tableGrids)
            for(int i=0;i<row.ColumnDefinitions.Count;i++)row.ColumnDefinitions[i].Width=new GridLength(widths[i]);
    }
    private void Draw()
    {
        if(_tableScroll!=null)_tableOffset=_tableScroll.HorizontalOffset;
        _tableGrids.Clear();_tableBody=null;_tableScroll=null;
        _rows.Children.Clear();_pages.Visibility=Visibility.Collapsed;
        _pickers.Visibility=_range.SelectedIndex==0?Visibility.Visible:Visibility.Collapsed;
        if(_book==null)
        {_rows.Children.Add(Label("暂无可信记录",14,true));return;}
        var view=_range.SelectedIndex switch {
            1=>_book.Details(TokenDetailRange.Today,_now),2=>_book.Details(TokenDetailRange.Last7,_now),3=>_book.Details(TokenDetailRange.Last30,_now),
            _=>_book.SelectedDetails(_selection.Session,_selection.Turn,_now)
        };
        _rows.Children.Add(Label("本地可见 · 部分记录",12,brush:_colors.Muted));
        _rows.Children.Add(Breakdown(view.Usage));
        int sessions=view.Turns.Select(t=>t.Session).Distinct().Count();
        _rows.Children.Add(Label("会话："+(sessions>0?sessions.ToString():"未知")+"　已观察任务："+(view.Turns.Count>0?view.Turns.Count.ToString():"未知")));
        _rows.Children.Add(Label("已核验请求："+N(view.Requests)+"　已观察工具："+N(view.Tools)));
        _rows.Children.Add(Label("运行时间："+Duration(view.Wall)+"　工具时间："+Duration(view.ToolTime)));
        _rows.Children.Add(Label("生成阶段估算："+Speed(view.Rate),13,true));
        int pageCount=Math.Max(1,(view.Turns.Count+PageSize-1)/PageSize);_page=Math.Clamp(_page,0,pageCount-1);
        _pages.Visibility=pageCount>1?Visibility.Visible:Visibility.Collapsed;
        _previous.IsEnabled=_page>0;_next.IsEnabled=_page+1<pageCount;_pageLabel.Text=(_page+1)+" / "+pageCount;
        var table=new StackPanel{Margin=new Thickness(0,8,0,0)};
        var header=Columns("TokenDetailHeader");
        for(int i=0;i<TokenDetailColumns.Headers.Count;i++)
        {
            var field=Cell(TokenDetailColumns.Headers[i],true,i>0);
            if(i==2)field.ToolTip="缓存输入 ÷ 输入；无可信计数或输入为0时为—。";
            if(i==3)field.ToolTip="模型有效生成阶段的平均输出速度；* 表示部分估算，不以总 Token 或总运行时间计算。";
            Put(header,field,i);
        }
        table.Children.Add(header);
        for(int column=0;column<TokenDetailColumns.Headers.Count;column++)
        {
            int index=column;
            Put(header,new Border{Width=1,HorizontalAlignment=HorizontalAlignment.Right,Background=_colors.BorderBrush,Margin=new Thickness(0,0,1,0)},index);
            var thumb=new Thumb { Width=7,HorizontalAlignment=HorizontalAlignment.Right,VerticalAlignment=VerticalAlignment.Stretch,
                Cursor=Cursors.SizeWE,Background=Brushes.Transparent,ToolTip="拖动调整列宽" };
            AutomationProperties.SetName(thumb,"调整"+TokenDetailColumns.Headers[index]+"列宽");
            AutomationProperties.SetAutomationId(thumb,"TokenDetailResize"+index);
            thumb.DragDelta+=(_,e)=>{_sizing.Resize(index,e.HorizontalChange,AvailableColumns());ApplyColumnWidths();};
            Put(header,thumb,index);
        }
        foreach(var task in view.Turns.OrderByDescending(t=>t.Start).ThenBy(t=>t.Turn).Skip(_page*PageSize).Take(PageSize))
        {
            var body=new StackPanel{Margin=new Thickness(0,5,0,5)};
            var row=Columns("TokenDetailRow");
            string timestamp=task.Start.ToLocalTime().ToString("MM-dd HH:mm:ss",CultureInfo.InvariantCulture);
            string title=task.Title??"未命名会话";
            var full=title+" · "+timestamp;
            var identity=new StackPanel();
            var name=Cell(title,true,false);name.TextWrapping=TextWrapping.NoWrap;name.TextTrimming=TextTrimming.CharacterEllipsis;
            name.ToolTip=full;AutomationProperties.SetName(name,full);
            identity.Children.Add(name);
            identity.Children.Add(Cell(timestamp,false,false,11,_colors.Muted));
            Put(row,identity,0);
            var amount=TokenBatch.FormatTotal(task.Usage.Total.GetValueOrDefault());
            var number=new StackPanel();
            if(task.Usage.Total is long n)
            {
                number.Children.Add(Cell(n.ToString("N0",CultureInfo.InvariantCulture),true,true));
                int mark=amount.IndexOf("（约",StringComparison.Ordinal);
                if(mark>=0)number.Children.Add(Cell(amount[(mark+1)..^1],false,true,11,_colors.Muted));
            }
            else number.Children.Add(Cell("—",false,true));
            Put(row,number,1);
            var cache=Cell(TokenDetailColumns.CacheRate(task.Usage.CacheRate),false,true);
            cache.ToolTip="缓存输入 ÷ 输入；未知或输入为0时为—。";Put(row,cache,2);
            var speed=Cell(TokenDetailColumns.Speed(task.Rate,task.RatePartial),false,true);
            speed.ToolTip="有效生成阶段平均输出速度 (tok/s)；* 部分估算；未知—。";Put(row,speed,3);
            Put(row,Cell(task.Wall.HasValue?Duration(task.Wall):"—",false,true),4);
            Put(row,Cell(task.Tools.HasValue?N(task.Tools):"—",false,true),5);
            row.ToolTip=full+" · "+(task.End.HasValue?"结束":"未观察到结束");
            body.Children.Add(row);
            // Keep all formerly displayed per-turn components accessible under
            // the aligned columns, without making the six columns unstable.
            body.Children.Add(Label("输入 "+N(task.Usage.Input)+" · 输出 "+N(task.Usage.Output)+" · 缓存 "+N(task.Usage.CachedInput)+" · 推理 "+N(task.Usage.ReasoningOutput)+" · 请求 "+N(task.Requests),11,brush:_colors.Muted));
            body.Children.Add(Label("工具时间 "+Duration(task.ToolTime),11,brush:_colors.Muted));
            table.Children.Add(new Border{Child=body,BorderBrush=_colors.BorderBrush,BorderThickness=new Thickness(0,1,0,0)});
        }
        if(view.Turns.Count==0)table.Children.Add(Label(_range.SelectedIndex==0&&_selection.Session.HasValue?"所选会话或任务暂不可见 · 未知":"暂无可信会话记录",12,brush:_colors.Muted));
        _tableBody=table;
        var tableScroll=new ScrollViewer{Content=table,HorizontalScrollBarVisibility=ScrollBarVisibility.Auto,VerticalScrollBarVisibility=ScrollBarVisibility.Disabled};
        _tableScroll=tableScroll;tableScroll.SizeChanged+=(_,_)=>{if(ReferenceEquals(_tableScroll,tableScroll))ApplyColumnWidths();};
        _rows.Children.Add(tableScroll);ApplyColumnWidths();
        tableScroll.Dispatcher.BeginInvoke(new Action(()=>{if(ReferenceEquals(_tableScroll,tableScroll)){ApplyColumnWidths();tableScroll.ScrollToHorizontalOffset(_tableOffset);}}));
    }
    private Grid Columns(string id)
    {
        var grid=new Grid{Margin=new Thickness(0,0,0,3)};
        AutomationProperties.SetAutomationId(grid,id);
        foreach(double width in _sizing.Widths(AvailableColumns()))
            grid.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(width)});
        _tableGrids.Add(grid);return grid;
    }
    private TextBlock Cell(string text,bool bold,bool right,double size=12,Brush? brush=null)
    {
        var label=Label(text,size,bold,brush);
        label.TextAlignment=right?TextAlignment.Right:TextAlignment.Left;
        label.Margin=new Thickness(3,0,right?9:5,2);
        return label;
    }
    private static void Put(Grid row,FrameworkElement field,int column){Grid.SetColumn(field,column);row.Children.Add(field);}
    public void SetLoading(bool value){_refresh.IsEnabled=!value;_query.Text=value?"读取中…":_book==null?"暂无记录":_now.ToString("HH:mm:ss");}
    public void Update(TokenAccounting? book,DateTimeOffset now){if(!ReferenceEquals(_book,book))_book?.ClearTitles();_book=book;_now=now;_options=book?.SelectionOptions(now)??Array.Empty<TokenSessionOption>();_selection.Reconcile(_options);SyncPickers();SetLoading(false);Draw();}
    public void UpdateTheme(string theme,string profile){_colors=PanelColors.Retheme(this,theme,profile);Draw();}
    internal void SelectRange(TokenDetailRange range)=>_range.SelectedIndex=range switch {TokenDetailRange.Today=>1,TokenDetailRange.Last7=>2,TokenDetailRange.Last30=>3,_=>0};
}
