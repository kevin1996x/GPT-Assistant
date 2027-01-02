using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using GptAssistant.Core;

namespace GptAssistant.Windows;

// No controller instance, Show(), real providers, clipboard, browser, or user preferences.
internal static class PanelFixture
{
#if PANEL_FIXTURE
    public static int RunIsolated()
    {
        var output=Directory.CreateTempSubdirectory("RemiMate-panels-").FullName;
        Console.WriteLine(output);
        try
        {
            var app=new Application { ShutdownMode=ShutdownMode.OnExplicitShutdown };
            Verify(output);
            app.Shutdown();
            const string result="PASS: isolated settings, opt-ins, concurrent tasks, 7/30/90 day/week charts, 0/unknown, date, placement and four palettes";
            File.WriteAllText(Path.Combine(output,"PASS.txt"),result);
            Console.WriteLine(result);
            return 0;
        }
        catch(Exception error)
        {
            File.WriteAllText(Path.Combine(output,"FAIL.txt"),error.ToString());
            Console.Error.WriteLine(error);
            return 1;
        }
    }
#endif

    private static void Expect(bool value,string name)
    {
        if (!value) throw new InvalidOperationException("Panel fixture: "+name);
    }

    // Walk the controls created by the windows, independent of the installed WPF control templates.
    private static IEnumerable<T> Controls<T>(object? node) where T:FrameworkElement
    {
        if (node is T item) yield return item;
        if (node is Panel panel)
        {
            foreach (var child in panel.Children)
                foreach (var found in Controls<T>(child)) yield return found;
        }
        else if (node is Decorator decorator)
        {
            foreach (var found in Controls<T>(decorator.Child)) yield return found;
        }
        else if (node is ContentControl parent)
        {
            foreach (var found in Controls<T>(parent.Content)) yield return found;
        }
    }

    private static string Text(Window window)=>string.Join("\n",Controls<TextBlock>(window).Select(t=>t.Text).Concat(Controls<TextBox>(window).Select(t=>t.Text)));
    private static Button ButtonFor(Window window,string title)=>
        Controls<Button>(window).Single(b=>Equals(b.Content,title));
    private static void Click(Window window,string title)
    {
        var button=ButtonFor(window,title);
        Expect(button.IsEnabled,title);
        button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
    }

    private static void Render(Window window,AppSettings settings,string? output,string name)
    {
        var content=(FrameworkElement)window.Content;
        var size=new Size(window.Width,window.Height);
        content.Measure(size);
        content.Arrange(new Rect(size));
        content.UpdateLayout();
        // WPF queues ScrollToRightEnd and other scrolling commands until layout.
        content.Dispatcher.Invoke(()=>{},DispatcherPriority.ApplicationIdle);
        content.UpdateLayout();
        var colors=new PanelColors(settings.Theme=="dark",settings.Profile=="remielle");
        var background=window is QuotaCard ? ((Border)content).Background : window.Background;
        Expect(background.ToString()==colors.Background.ToString(),name+" background");
        static double Luminance(Brush brush)
        {
            var c=((SolidColorBrush)brush).Color;
            return .2126*c.ScR+.7152*c.ScG+.0722*c.ScB;
        }
        double bg=Luminance(background);
        foreach (var brush in new[]{colors.Foreground,colors.Muted,colors.Accent,colors.Green,colors.Yellow,colors.Red})
        {
            double fg=Luminance(brush);
            Expect((Math.Max(bg,fg)+.05)/(Math.Min(bg,fg)+.05)>=4.5,name+" small text contrast");
        }
        var bitmap=new RenderTargetBitmap((int)size.Width,(int)size.Height,96,96,PixelFormats.Pbgra32);
        var backdrop=new DrawingVisual();
        using (var dc=backdrop.RenderOpen()) dc.DrawRectangle(background,null,new Rect(size));
        bitmap.Render(backdrop);
        bitmap.Render(content);
        Expect(!window.IsVisible && new System.Windows.Interop.WindowInteropHelper(window).Handle==IntPtr.Zero,
            "offscreen "+name);
        if (output!=null)
            SelfTest.SavePng(bitmap,Path.Combine(output,$"{settings.Profile}-{settings.Theme}-{name}.png"));
    }

    public static void Verify(string? output)
    {
        var temp=Directory.CreateTempSubdirectory("RemiMate-settings-");
        try
        {
            var empty=AppSettings.LoadFrom(temp.FullName);
            Expect(empty.Statistics==new StatisticsOptions(),"default off");
            var future=JsonSerializer.Deserialize<AppSettings>("""{"Statistics":{"IPCheck":true,"ResetNotices":true},"OpenAIStatusReminders":true}""");
            Expect(future?.Statistics==new StatisticsOptions()&&future.CardDisplay==new TokenDisplayOptions()&&
                !JsonSerializer.Serialize(future).Contains("ResetNotices")&&!JsonSerializer.Serialize(future).Contains("IPCheck"),
                "future options cannot enable any 1.4 tracking");
            var all=new StatisticsOptions {TaskTokens=true,DailyTokens=true,PlusExhaustions=true,
                ResetCredits=true,BillingDate=true};
            foreach (var property in typeof(StatisticsOptions).GetProperties())
            {
                var one=new StatisticsOptions();
                property.SetValue(one,true);
                var test=empty with {Statistics=one};
                Expect(test.SaveIn(temp.FullName) && AppSettings.LoadFrom(temp.FullName)==test,property.Name);
                Expect(empty.SaveIn(temp.FullName) && AppSettings.LoadFrom(temp.FullName)==empty,"disable "+property.Name);
            }
            var legacy=empty with {Statistics=new StatisticsOptions {TaskTokens=true},Privacy=new PrivacyOptions(Sessions:true)};
            Expect(legacy.CardDisplay==new TokenDisplayOptions(Speed:true)&&legacy.EffectiveCardDisplay.Speed,"legacy speed migration only");
            Expect(!empty.CardDisplay.Any&&!empty.EffectiveCardDisplay.Any,"new displays default off");
            for(int mask=0;mask<16;mask++)
            {
                var choice=new TokenDisplayOptions((mask&1)!=0,(mask&2)!=0,(mask&4)!=0,(mask&8)!=0);
                var selected=empty with {TaskCard=choice,Privacy=new PrivacyOptions(Sessions:true)};
                Expect(selected.SaveIn(temp.FullName)&&AppSettings.LoadFrom(temp.FullName).CardDisplay==choice
                    &&!selected.EffectiveStatistics.DailyTokens,"card independent "+mask);
                Expect(!(selected with {Privacy=new()}).EffectiveCardDisplay.Any,"card privacy revoke "+mask);
            }
            Expect(!(empty with {Statistics=new StatisticsOptions{DailyTokens=true},Privacy=new PrivacyOptions(Sessions:true)}).EffectiveCardDisplay.Any,"history alone never enables card");
            var options=empty with {Statistics=all};
            var display=empty with {TokenChart=new TokenChartOptions(90,true,"combined"),PlusAverageDays=60};
            Expect(display.SaveIn(temp.FullName)&&AppSettings.LoadFrom(temp.FullName)==display&&
                AppSettings.LoadFrom(temp.FullName).EffectiveStatistics==new StatisticsOptions(),"display choices never grant statistics");
            Expect(options.EffectiveStatistics==new StatisticsOptions {BillingDate=true},
                "sources revoked");
            Expect((options with {Privacy=new PrivacyOptions(Sessions:true,Online:true)}).EffectiveStatistics==all,
                "sources allowed");
            foreach (var profile in new[]{"remielle","a"})
            foreach (var theme in new[]{"light","dark"})
            {
                var settings=options with {Profile=profile,Theme=theme};
                Statistics(settings,temp.FullName,output);
                IndependentWindows(settings);
            }
            PlacementRegression();
#if PANEL_FIXTURE
            PlacementRegressionFixtures.Run(Expect);
#endif
        }
        finally {temp.Delete(true);}
    }

    private static void IndependentWindows(AppSettings settings)
    {
        var stat=new TokenHistoryWindow(null,null,null,_=>true,null,settings.Theme,settings.Profile);
        var date=new SubscriptionDateWindow(null,_=>true,settings.Theme,settings.Profile);
        bool statClosed=false,dateClosed=false;
        stat.Closed+=(_,_)=>statClosed=true;date.Closed+=(_,_)=>dateClosed=true;
        stat.WindowState=WindowState.Minimized;date.WindowState=WindowState.Minimized;
        AppController.RaiseExistingPanel(stat);AppController.RaiseExistingPanel(date);
        Expect(stat.WindowState==WindowState.Normal&&date.WindowState==WindowState.Normal&&!stat.Topmost&&!date.Topmost,"explicit reopen restores independent statistics/date panels");
        stat.UpdateTheme(settings.Theme=="dark"?"light":"dark",settings.Profile);
        PanelColors.Retheme(date,settings.Theme=="dark"?"light":"dark",settings.Profile);
        Expect(!statClosed&&!dateClosed,"theme/navigation does not close sibling statistics/date windows");
        stat.Close();Expect(statClosed&&!dateClosed,"closing stats leaves manual date");
        date.Close();Expect(dateClosed,"manual date close");
    }

    private static void PlacementRegression()
    {
        var work=new PixelRect(0,0,1920,1040);var pet=new PixelRect(1600,780,1740,930);
        var probe=PlacementPolicy.HeadProbe(pet);
        var head=PlacementPolicy.PlaceAvoidingProbe(work,pet,326,218,false,10);
        Expect(head is PixelRect h&&!h.Intersects(probe)&&!h.Intersects(pet)&&h.Bottom<=probe.Top,"first head placement never covers own probe");
        bool selfOcclusion=head!.Value.Intersects(probe);
        var repeated=PlacementPolicy.PlaceAvoidingProbe(work,pet,326,218,selfOcclusion,10);
        Expect(repeated==head,"clear→head→self observation stable");
        var side=PlacementPolicy.PlaceAvoidingProbe(work,pet,326,218,true,10);
        Expect(side is PixelRect s&&side!=head&&!s.Intersects(probe)&&!s.Intersects(pet)&&
            (s.Top>=pet.Top||s.Right<=pet.Left||s.Left>=pet.Right),
            "real external obstruction immediately avoids head");
        var tiny=new PixelRect(0,0,300,270);var edge=new PixelRect(75,75,225,235);
        Expect(PlacementPolicy.PlaceAvoidingProbe(tiny,edge,280,245,false,10)==null,"undersized work area hides instead of occluding probe");
        foreach(int x in new[]{0,250,1780})
        foreach(int y in new[]{0,300,890})
        foreach(bool occupied in new[]{false,true})
        {
            var anchor=new PixelRect(x,y,x+140,y+150);
            var candidate=PlacementPolicy.PlaceAvoidingProbe(work,anchor,326,218,occupied,10);
            if(candidate is PixelRect q)Expect(work.Contains(q)&&!q.Intersects(anchor)&&!q.Intersects(PlacementPolicy.HeadProbe(anchor)),"edge safe");
        }
    }

    private static void Statistics(AppSettings settings,string temp,string? output)
    {
        var now=new DateTimeOffset(2027,1,10,12,0,0,TimeSpan.Zero);
        var start=now.AddSeconds(-5);
        var book=new TokenBatchBook();
        TokenTask TaskSample(long amount,double speed)=>new(Guid.NewGuid(),start,null,now,amount,false,
            new TokenRate(speed,start,now),TokenPhase.Generating,Guid.NewGuid(),amount*10);
        book.Apply([TaskSample(100,10)]);
        Expect(book.View(now).Total==100 && book.View(now).Rate==10,"single task");
        book.Apply([TaskSample(120,20)]);
        var batch=book.View(now);
        Expect(batch.Total==220 && batch.Rate==30 && batch.Tasks.Count==2,"parallel task totals");
        var card=new QuotaCard();
        card.ApplyTheme(settings.Theme,settings.Profile);
        var sample=new QuotaSnapshot(now,new QuotaLimits("plus",new QuotaWindow(100,300,now.AddHours(1)),null),true);
        card.Refresh(sample,settings.Profile,"合成任务",now,false,batch,TokenDisplayOptions.All);
        Expect(Text(card).Contains("≈30 tok/s")&&Text(card).Contains("本次 Token：220")&&Text(card).Contains("对话累计 Token：2,200")&&Text(card).Contains("运行时间：5 秒"),"task labels");
        Expect(((Border)card.Content).ToolTip is string taskDetail&&taskDetail.Contains("任务 1")&&taskDetail.Contains("任务 2")&&taskDetail.Contains("并发按墙钟"),"individual concurrent task details");
        Render(card,settings,output,"tasks");
        for(int mask=0;mask<16;mask++)
        {
            var choice=new TokenDisplayOptions((mask&1)!=0,(mask&2)!=0,(mask&4)!=0,(mask&8)!=0);
            card.Refresh(sample,settings.Profile,"",now,false,batch,choice);
            string text=Text(card);
            Expect(text.Contains("≈30 tok/s")==choice.Speed&&text.Contains("本次 Token：")==choice.Current&&text.Contains("对话累计 Token：")==choice.Conversation&&text.Contains("运行时间：")==choice.Duration
                &&card.Height==QuotaCard.DisplayHeight(choice),"independent layout "+mask);
            Render(card,settings,null,"card-metrics-"+mask);
            var work=new PixelRect(0,0,800,600);var pet=new PixelRect(600,410,740,560);
            var placed=PlacementPolicy.PlaceAvoidingProbe(work,pet,(int)card.Width,(int)card.Height,false,10);
            if(placed is PixelRect actual)Expect(work.Contains(actual)&&!actual.Intersects(pet)&&!actual.Intersects(PlacementPolicy.HeadProbe(pet)),"card metrics safe small-screen placement");
        }
        card.Refresh(sample,settings.Profile,"",now.AddMinutes(1),false,batch,TokenDisplayOptions.All);
        Expect(!Text(card).Contains("≈30"),"stale rate");
        card.Refresh(sample,settings.Profile,"",now,false);
        Expect(!Text(card).Contains("本次 Token")&&((Border)card.Content).ToolTip is null&&card.Height==QuotaCard.CardHeight,"task opt-out clears");
        card.Close();

        MemoryStream Record(int day,long amount)
        {
            var timestamp=now.AddDays(-day).AddMinutes(-5).ToString("O");
            var usage=new {input_tokens=amount,output_tokens=0,total_tokens=amount};
            var lines=new[]{
                JsonSerializer.Serialize(new {type="session_meta",payload=new {id="fixture-"+day,source="cli"}}),
                JsonSerializer.Serialize(new {timestamp,type="event_msg",payload=new {type="task_started",turn_id="root",root_turn_id="root"}}),
                JsonSerializer.Serialize(new {timestamp,type="event_msg",payload=new {type="token_count",info=new {total_token_usage=usage,last_token_usage=usage}}})
            };
            return new MemoryStream(Encoding.UTF8.GetBytes(string.Join("\n",lines)+"\n"));
        }
        using var zero=Record(0,0);
        using var recent=Record(2,50);
        using var older=Record(9,80);
        var history=TokenHistory.ReadStreams([zero,recent,older],now,default,TimeZoneInfo.Utc);
        var today=DateOnly.FromDateTime(now.DateTime);
        // Include both mixed rows: Plus-only observation and Token-only observation.
        PlusExhaustionSummary Plus(int days)=>new(history.Days.TakeLast(days)
            .Select(day=>new PlusExhaustionDay(day.Day,day.Day==today.AddDays(-1)?2:day.Day==today.AddDays(-2)?null:day.Tokens==null?null:day.Tokens==0?0:2)).ToArray());
        int? credits=0;
        bool Save(SubscriptionDate? date)
        {
            settings=settings with {BillingDate=date};
            Expect(settings.SaveIn(temp) && AppSettings.LoadFrom(temp)==settings,"save date"); return true;
        }
        var manualOnly=new TokenHistoryWindow(null,null,null,Save,null,settings.Theme,settings.Profile);
        Expect(Controls<StackPanel>(manualOnly).Any(p=>p.Visibility==Visibility.Collapsed &&
            Controls<RadioButton>(p).Count()==3) && !Text(manualOnly).Contains("可用重置") &&
            !Text(manualOnly).Contains("Plus 5") && Text(manualOnly).Contains("未设置"),"manual-only panel");
        manualOnly.Close();
        var unavailable=new TokenHistoryWindow(null,Plus,null,Save,()=>credits,settings.Theme,settings.Profile,true);
        Expect(Text(unavailable).Contains("Token 消耗图：未知")&&Text(unavailable).Contains(today.ToString("MM/dd",System.Globalization.CultureInfo.InvariantCulture)+"    0 次")&&
            !Text(unavailable).Contains(today.AddDays(-3).ToString("MM/dd",System.Globalization.CultureInfo.InvariantCulture)),"unavailable Token history shows known Plus zero only, hides wholly unknown days");
        unavailable.Close();
        var emptyHistory=TokenHistory.ReadStreams([],now,default,TimeZoneInfo.Utc);
        var emptyChart=new TokenHistoryWindow(emptyHistory,null,null,null,null,settings.Theme,settings.Profile);
        Expect(Text(emptyChart).Contains("暂无记录")&&Text(emptyChart).Contains("近 7 天已记录：未知")&&Controls<TokenPlot>(emptyChart).Count()==1&&
            !Controls<Grid>(emptyChart).Any(g=>(System.Windows.Automation.AutomationProperties.GetName(g)??"").Contains(" Token，")),"no rows for completely unknown dates, chart retains unknown buckets");
        Render(emptyChart,settings,output,"unknown-history");
        emptyChart.Close();
        bool plusVisible=true;
        int averageSaved=0;
        var chart=new TokenHistoryWindow(history,Plus,null,Save,()=>credits,settings.Theme,settings.Profile,false,null,null,()=>plusVisible,7,
            n=>{averageSaved=n;return true;}){Height=760};
        var labels=Controls<TextBlock>(chart).Select(t=>t.Text).ToArray();
        Expect(labels.Contains("0") && labels.Contains("未知") && labels.Contains("5h 0") && labels.Contains("5h 未知")
            && Text(chart).Contains("50 Token") && Text(chart).Contains("可用重置：0 次"),"observed zero and gaps");
        foreach(var title in new[]{"Token 消耗图说明","Plus 5 小时触底说明","可用重置说明","手动订阅日期说明"})
        {
            var info=Controls<Button>(chart).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)==title);
            var header=(DockPanel)System.Windows.LogicalTreeHelper.GetParent(info);
            var section=(Panel)System.Windows.LogicalTreeHelper.GetParent(header);
            var explanation=(TextBlock)section.Children[section.Children.IndexOf(header)+1];
            var palette=new PanelColors(settings.Theme=="dark",settings.Profile=="remielle");
            Expect(info.Visibility==Visibility.Visible && info.Content.Equals("ⓘ") &&
                info.Foreground.ToString()==palette.Accent.ToString() && info.Background.ToString()==palette.Background.ToString() &&
                info.MinWidth>=28 && info.MinHeight>=24,"info affordance "+title);
            Expect(explanation.Visibility==Visibility.Collapsed,"info closed "+title);
            info.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Expect(explanation.Visibility==Visibility.Visible,"info shown "+title);
            info.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Expect(explanation.Visibility==Visibility.Collapsed,"info closes "+title);
        }
        Expect(Text(chart).Contains("60 天")&&Text(chart).Contains("90 天")&&Text(chart).Contains("日均 · 近"),"extended Plus totals and average label");
        var avg=Controls<ComboBox>(chart).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="日均统计天数");
        foreach(int span in new[]{7,30,60,90}){avg.SelectedItem=span;Expect(averageSaved==span||span==7,"average period choice "+span);}
        Render(chart,settings,output,"plus-90-average");
        plusVisible=false;chart.RefreshAccountDetails();
        Expect(!Text(chart).Contains("60 天")&&!Text(chart).Contains("90 天")&&!Text(chart).Contains("次/日")&&Text(chart).Contains("可用重置：0 次")&&
            Controls<StackPanel>(chart).Any(p=>p.Visibility==Visibility.Collapsed&&Controls<ComboBox>(p).Contains(avg)),"Pro or unknown plan hides Plus content, not other statistics");
        plusVisible=true;chart.RefreshAccountDetails();
        Render(chart,settings,output,"7days");
        var style=Controls<ComboBox>(chart).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="图表类型");
        var group=Controls<ComboBox>(chart).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="汇总周期");
        foreach(int n in new[]{7,30,90})
        foreach(int mode in new[]{0,1,2})
        foreach(int period in new[]{0,1})
        {
            Controls<RadioButton>(chart).Single(b=>Equals(b.Content,$"近 {n} 天")).IsChecked=true;
            style.SelectedIndex=mode;group.SelectedIndex=period;
            Expect(Controls<TokenPlot>(chart).Count()==1&&Text(chart).Contains("近 "+n+" 天已记录"),"range, style and grouping plot "+n+"/"+mode+"/"+period);
            if(period==1&&n==90)Expect(Text(chart).Contains("–"),"partial weekly labels");
            var expected=TokenChartModel.Buckets(history.Days,n,period==1).Where(b=>b.Total.HasValue||
                Plus(n).Days.Any(d=>d.Date>=b.Start&&d.Date<=b.End&&d.Count.HasValue)).ToArray();
            var displayed=Controls<Grid>(chart).Select(g=>System.Windows.Automation.AutomationProperties.GetName(g))
                .Where(label=>label!=null&&label.Contains(" Token，")).ToArray();
            Expect(displayed.Length==expected.Length&&expected.All(b=>displayed.Any(label=>label.StartsWith(b.Start.ToString("yyyy-MM-dd",System.Globalization.CultureInfo.InvariantCulture),StringComparison.Ordinal))),
                "only observed dates or weeks "+n+"/"+mode+"/"+period);
            // One screenshot per style/range on each theme plus one weekly case.
            if(period==0||n==90&&mode==2)Render(chart,settings,output,$"plot-{n}-{mode}-{period}");
        }
        // Actual WPF viewport: a fresh 90-day daily chart starts at the recent end.
        group.SelectedIndex=0;style.SelectedIndex=1;
        Controls<RadioButton>(chart).Single(b=>Equals(b.Content,"近 7 天")).IsChecked=true;
        Controls<RadioButton>(chart).Single(b=>Equals(b.Content,"近 90 天")).IsChecked=true;
        Render(chart,settings,output,"plot-90-recent-default");
        ScrollViewer PlotScroll()=>Controls<ScrollViewer>(chart).Single(s=>s.Content is TokenPlot);
        var plotScroll=PlotScroll();
        Expect(plotScroll.ScrollableWidth>100&&Math.Abs(plotScroll.HorizontalOffset-plotScroll.ScrollableWidth)<1,
            "90-day viewport starts at most recent data");
        plotScroll.ScrollToHorizontalOffset(plotScroll.ScrollableWidth/3);
        Render(chart,settings,null,"plot-90-left");
        double browseOffset=plotScroll.HorizontalOffset;
        Expect(browseOffset>0&&browseOffset<plotScroll.ScrollableWidth-1,"user can browse older values");
        chart.WindowState=WindowState.Minimized;AppController.RaiseExistingPanel(chart);
        Render(chart,settings,null,"plot-90-reopen");
        Expect(chart.WindowState==WindowState.Normal&&!chart.Topmost&&Math.Abs(PlotScroll().HorizontalOffset-browseOffset)<1,
            "explicit reopen restores original chart viewport");
        chart.RefreshAccountDetails();
        Render(chart,settings,null,"plot-90-refresh");
        Expect(Math.Abs(PlotScroll().HorizontalOffset-browseOffset)<1,"refresh retains viewport");
        style.SelectedIndex=2;
        Render(chart,settings,null,"plot-90-style");
        Expect(Math.Abs(PlotScroll().HorizontalOffset-browseOffset)<1,"style change retains viewport");
        Controls<RadioButton>(chart).Single(b=>Equals(b.Content,"近 30 天")).IsChecked=true;
        Controls<RadioButton>(chart).Single(b=>Equals(b.Content,"近 90 天")).IsChecked=true;
        Render(chart,settings,null,"plot-90-range");
        Expect(Math.Abs(PlotScroll().HorizontalOffset-PlotScroll().ScrollableWidth)<1,"range resets to recent");
        style.SelectedIndex=0;group.SelectedIndex=0;
        Controls<RadioButton>(chart).Single(b=>Equals(b.Content,"近 30 天")).IsChecked=true;
        credits=null; chart.RefreshAccountDetails();
        Expect(Text(chart).Contains("130 Token") && Text(chart).Contains("可用重置：未知"),"30-day range");
        Render(chart,settings,output,"30days");
        chart.Close();
        Expect(!Text(chart).Contains("130 Token"),"closed history");
        using var large=Record(1,4_540_000_000L);
        var largeHistory=TokenHistory.ReadStreams([large],now,default,TimeZoneInfo.Utc);
        var largeChart=new TokenHistoryWindow(largeHistory,null,null,null,null,settings.Theme,settings.Profile);
        const string fortyFive="4,540,000,000（约45.4亿）";
        Expect(Text(largeChart).Contains(fortyFive+" Token") &&
            Controls<TextBlock>(largeChart).Any(t=>t.Text==fortyFive),"large total exact and Chinese unit");
        Render(largeChart,settings,output,"large-45-4yi");
        largeChart.Close();
        var date=new SubscriptionDateWindow(null,Save,settings.Theme,settings.Profile);
        Click(date,"设置日期…");
        Controls<ComboBox>(date).Single().SelectedIndex=1;
        Controls<DatePicker>(date).Single().SelectedDate=new DateTime(2028,2,29);
        Render(date,settings,output,"expiry");
        Click(date,"保存");
        Expect(settings.BillingDate==new SubscriptionDate(SubscriptionDateKind.Expiry,2028,2,29),"manual expiry");
        Expect(ButtonFor(date,"修改").Visibility==Visibility.Visible &&
            Controls<StackPanel>(date).Any(p=>p.Visibility==Visibility.Collapsed&&Controls<DatePicker>(p).Any()) &&
            Text(date).Contains("到期日：2028-02-29") && Text(date).Contains("剩余"),"saved date editor collapsed");
        Render(date,settings,output,"expiry-saved");
        Click(date,"修改"); Controls<DatePicker>(date).Single().SelectedDate=new DateTime(2029,1,1);
        Click(date,"取消");
        Expect(settings.BillingDate==new SubscriptionDate(SubscriptionDateKind.Expiry,2028,2,29),"cancel preserves date");
        Click(date,"修改"); Click(date,"清除");
        Expect(settings.BillingDate==null&&ButtonFor(date,"设置日期…").Visibility==Visibility.Visible,"clear expiry");
        date.Close();
        var failed=new SubscriptionDateWindow(null,_=>false,settings.Theme,settings.Profile);
        Click(failed,"设置日期…");Controls<DatePicker>(failed).Single().SelectedDate=new DateTime(2028,1,1);
        Click(failed,"保存");
        Expect(Text(failed).Contains("未保存")&&ButtonFor(failed,"设置日期…").Visibility==Visibility.Collapsed,"failed save remains open");
        failed.Close();
    }

}
