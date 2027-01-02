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
            Expect(empty.Statistics==new StatisticsOptions()&&!empty.EffectiveResetNoticeQuery,"default off, manual notice authorization off");
            var grant=empty with {ResetNoticeQueryAuthorized=true,ResetNoticeQueryConsentVersion=ResetNoticeManualConsent.Version};
            Expect(grant.SaveIn(temp.FullName)&&AppSettings.LoadFrom(temp.FullName).EffectiveResetNoticeQuery&&!AppSettings.LoadFrom(temp.FullName).Statistics.ResetNotices,
                "manual notice grant persists independently after reopen");
            Expect((grant with {ResetNoticeQueryConsentVersion=ResetNoticeManualConsent.Version+1}).SaveIn(temp.FullName)&&!AppSettings.LoadFrom(temp.FullName).EffectiveResetNoticeQuery,"wrong consent version fails closed");
            File.WriteAllText(Path.Combine(temp.FullName,"settings.json"),"""{"ResetNoticeQueryAuthorized":"true","ResetNoticeQueryConsentVersion":1}""");
            Expect(!AppSettings.LoadFrom(temp.FullName).EffectiveResetNoticeQuery,"non-boolean grant fails closed");
            Expect(empty.SaveIn(temp.FullName)&&!AppSettings.LoadFrom(temp.FullName).EffectiveResetNoticeQuery,"manual revoke persists");
            File.WriteAllText(Path.Combine(temp.FullName,"settings.json"),"""{"ResetNoticeQueryAuthorized":false,"ResetNoticeQueryAuthorized":true,"ResetNoticeQueryConsentVersion":1}""");
            Expect(!AppSettings.LoadFrom(temp.FullName).EffectiveResetNoticeQuery,"ambiguous duplicate grant fails closed");
            File.WriteAllText(Path.Combine(temp.FullName,"settings.json"),new string('x',32769));
            Expect(!AppSettings.LoadFrom(temp.FullName).EffectiveResetNoticeQuery,"oversized settings fail closed");
            var previously=new StatisticsOptions{TokenDetails=true,ResetNotices=true};
            var requested=new StatisticsOptions{DailyTokens=true};
            Expect(previously.RevocationsOnly(requested)==new StatisticsOptions(),"failed settings write applies only explicit revocations, never grants");

            var legacyIP=JsonSerializer.Deserialize<AppSettings>("""{"Statistics":{"IPCheck":true}}""");
            Expect(legacyIP?.Statistics==new StatisticsOptions()&&!JsonSerializer.Serialize(legacyIP).Contains("IPCheck")&&
                !empty.OpenAIStatusReminders,"manual IP legacy ignored, services default off");
            var all=new StatisticsOptions {TaskTokens=true,DailyTokens=true,PlusExhaustions=true,
                ResetCredits=true,BillingDate=true,PlusWindowUsage=true,TokenDetails=true};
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
            Expect(!(options with {Privacy=new PrivacyOptions(Sessions:true)}).EffectiveStatistics.PlusWindowUsage&&
                (options with {Privacy=new PrivacyOptions(Sessions:true)}).EffectiveStatistics.TokenDetails,
                "new details and Plus window grants independent online permission");
            Expect(!(options with {Privacy=new PrivacyOptions(Online:true)}).EffectiveStatistics.PlusWindowUsage&&
                !(options with {Privacy=new PrivacyOptions(Online:true)}).EffectiveStatistics.TokenDetails,
                "new modules require local session consent");
            Expect(AppController.MenuSections.SequenceEqual(new[]{"外观与桌宠","用量卡","统计与套餐","服务与工具","数据与隐私","运行与更新"}),
                "six common tray/card/pet menu sections");
            foreach (var profile in new[]{"remielle","a"})
            foreach (var theme in new[]{"light","dark"})
            {
                var settings=options with {Profile=profile,Theme=theme};
                Statistics(settings,temp.FullName,output);
                NewTokenDetails(settings,output);
                SelectionAndWidths(settings,output);
                QuotaCardSubscriptionFixtures.Run(settings,Expect,(window,name)=>Render(window,settings,output,name));
                IndependentWindows(settings);
                ToolPanelNativeLayer();
                IP(settings,output);Notices(settings,output);OfficialStatus(settings,output);
            }
            PlacementRegression();
#if PANEL_FIXTURE
            PlacementRegressionFixtures.Run(Expect);
#endif
        }
        finally {temp.Delete(true);}
    }

    private static void NewTokenDetails(AppSettings settings,string? output)
    {
        var noon=new DateTime(2027,1,2,12,0,0,DateTimeKind.Unspecified);
        var now=new DateTimeOffset(noon,TimeZoneInfo.Local.GetUtcOffset(noon));
        string stamp=now.AddMinutes(-1).ToString("O");
        string log="{\"type\":\"session_meta\",\"payload\":{\"id\":\"fixture\",\"source\":\"cli\"}}\n"+
            "{\"timestamp\":\""+stamp+"\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_started\",\"turn_id\":\"t\",\"root_turn_id\":\"t\"}}\n"+
            JsonSerializer.Serialize(new{timestamp=now.AddSeconds(-59).ToString("O"),type="turn_context",payload=new{turn_id="t",model="fixture-model"}})+"\n"+
            JsonSerializer.Serialize(new{timestamp=now.AddSeconds(-57).ToString("O"),type="response_item",payload=new{type="message",role="assistant"}})+"\n"+
            "{\"timestamp\":\""+now.AddSeconds(-56).ToString("O")+"\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":100,\"output_tokens\":20,\"cached_input_tokens\":50,\"reasoning_output_tokens\":5},\"last_token_usage\":{\"input_tokens\":100,\"output_tokens\":20,\"cached_input_tokens\":50,\"reasoning_output_tokens\":5}}}}\n";
        using var stream=new MemoryStream(Encoding.UTF8.GetBytes(log));
        var data=TokenAccounting.ReadStreams(new[]{stream},now,default);
        string fullTitle="测试会话 👋 "+string.Concat(Enumerable.Repeat("超长中文标题",24));
        using var titles=new MemoryStream(Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new{id="fixture",thread_name=fullTitle,updated_at="2027-01-02T12:00:00.123Z"})+"\n"));
        data.ApplyTitleIndex(titles,true,default);
        bool visible=true;
        var samples=new PlusWindowUsageSummary(new[]{new PlusWindowSample(now.AddHours(5),now,0),new PlusWindowSample(now.AddHours(10),now,100),new PlusWindowSample(now.AddHours(15),now,null)});
        int reads=0;
        var stats=new TokenHistoryWindow(null,theme:settings.Theme,profile:settings.Profile,windowUsage:_=>{reads++;return samples;},windowUsageVisible:()=>visible);
        Expect(Text(stats).Contains(StatisticsLabels.PlusUsage)&&StatisticsLabels.PlusCount=="Plus 5 小时触底次数"&&StatisticsLabels.PlusUsage=="Plus 5 小时触底用量"&&Text(stats).Contains("平均 50 Token")&&Text(stats).Contains("2 / 3")&&Text(stats).Contains("0 Token")&&Text(stats).Contains("未知"),"Plus window sample mean, zero and unknown");
        var usageInfo=Controls<Button>(stats).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="Plus 5 小时触底用量说明");
        var usageText=Controls<TextBlock>(stats).Single(t=>t.Text.Contains("未触底不纳入")&&t.Text.Contains(StatisticsLabels.Reference));
        Expect(usageText.Visibility==Visibility.Collapsed&&usageText.Text.Contains("均值只计有效数值样本")&&usageText.Text.Contains("— 不表示0"),"usage explanation initially compact and clear");
        usageInfo.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));Expect(usageText.Visibility==Visibility.Visible,"exact new usage label opens local observation explanation");
        usageInfo.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));Expect(usageText.Visibility==Visibility.Collapsed,"usage explanation closes");
        Render(stats,settings,output,"plus-before-token");
        int beforeHide=reads;
        visible=false;stats.RefreshAccountDetails();
        Expect(!Text(stats).Contains("平均 50 Token")&&!Text(stats).Contains("0 Token")&&reads==beforeHide,"Plus window data hidden when account no longer verified");
        // A-only, independent of the pre-existing Plus exhaustion toggle:
        // another verified account must see only its own fresh summary.
        samples=new PlusWindowUsageSummary(new[]{new PlusWindowSample(now.AddHours(5),now,222)});
        visible=true;stats.RefreshAccountDetails();
        Expect(Text(stats).Contains("平均 222 Token")&&!Text(stats).Contains("平均 50 Token"),"Plus switch replaces previous account data");
        visible=false;stats.RefreshAccountDetails();
        Expect(!Text(stats).Contains("222 Token"),"second revocation wipes new account contents");
        var detail=new TokenDetailWindow(settings.Theme,settings.Profile,()=>{});
        detail.Update(data,now);Expect(detail.Topmost,"Token detail tool panel stays above normal windows");
        Expect(Text(detail).Contains("总 Token：120")&&Text(detail).Contains("缓存命中率：50%")&&Text(detail).Contains("推理输出"),"detail subset composition");
        foreach(var range in Enum.GetValues<TokenDetailRange>())
        {detail.SelectRange(range);Expect(Text(detail).Contains("总 Token：120"),"detail range "+range);}
        var header=Controls<Grid>(detail).Single(x=>System.Windows.Automation.AutomationProperties.GetAutomationId(x)=="TokenDetailHeader");
        var row=Controls<Grid>(detail).Single(x=>System.Windows.Automation.AutomationProperties.GetAutomationId(x)=="TokenDetailRow");
        Expect(header.ColumnDefinitions.Count==6&&row.ColumnDefinitions.Count==6&&header.ColumnDefinitions.Select(c=>c.Width).SequenceEqual(row.ColumnDefinitions.Select(c=>c.Width)),"real aligned six-column grids");
        var expectedHeaders=new[]{"会话标题","Token 用量","缓存命中率","输出速度 (tok/s)","运行时间","工具调用次数"};
        Expect(Controls<TextBlock>(header).Select(t=>t.Text).SequenceEqual(expectedHeaders),"exact six headers in requested order");
        Expect(Controls<TextBlock>(row).Any(t=>Grid.GetColumn(t)==2&&t.Text=="50%"&&t.TextAlignment==TextAlignment.Right)&&
            Controls<TextBlock>(row).Any(t=>Grid.GetColumn(t)==3&&t.Text=="≈10*"&&t.TextAlignment==TextAlignment.Right),"each row cache ratio and valid partial generation speed");
        var name=Controls<TextBlock>(row).First(t=>t.Text.StartsWith("测试会话"));
        Expect(name.TextTrimming==TextTrimming.CharacterEllipsis&&name.ToolTip is string h&&h.Contains(fullTitle)&&
            name.TextAlignment==TextAlignment.Left&&Controls<TextBlock>(row).Any(t=>t.Text=="120"&&t.TextAlignment==TextAlignment.Right),"long CJK/emoji title, hover full title, numeric alignment");
        detail.Width=340;Render(detail,settings,output,"token-detail-narrow");
        data.ClearTitles();detail.Update(data,now);
        Expect(Text(detail).Contains("未命名会话")&&!Text(detail).Contains("测试会话"),"fallback and title metadata clearing");
        detail.Update(null,now);Expect(!Text(detail).Contains("总 Token：120")&&!Text(detail).Contains("测试会话")&&Text(detail).Contains("暂无可信记录"),"clear detail runtime");
        detail.Close();stats.Close();
        Expect(!Text(stats).Contains("222 Token"),"closing stats clears detached data");
    }

    private static void SelectionAndWidths(AppSettings settings,string? output)
    {
        var now=new DateTimeOffset(new DateTime(2027,1,2,12,0,0),TimeZoneInfo.Local.GetUtcOffset(new DateTime(2027,1,2,12,0,0)));
        string Event(DateTimeOffset at,string kind,string id)=>JsonSerializer.Serialize(new{timestamp=at.ToString("O"),type="event_msg",payload=new{type=kind,turn_id=id,root_turn_id=id}});
        string Count(DateTimeOffset at,long input,long last)=>JsonSerializer.Serialize(new{timestamp=at.ToString("O"),type="event_msg",payload=new{type="token_count",info=new{total_token_usage=new{input_tokens=input,output_tokens=0},last_token_usage=new{input_tokens=last,output_tokens=0}}}});
        TokenAccounting Book(bool both)
        {
            string a=string.Join("\n",new[]{JsonSerializer.Serialize(new{type="session_meta",payload=new{id="a",source="cli"}}),
                Event(now.AddMinutes(-20),"task_started","t1"),Count(now.AddMinutes(-19),10,10),Event(now.AddMinutes(-18),"task_complete","t1"),
                Event(now.AddMinutes(-3),"task_started","t2"),Count(now.AddMinutes(-2),30,20),Event(now.AddMinutes(-1),"task_complete","t2")})+"\n";
            string b=string.Join("\n",new[]{JsonSerializer.Serialize(new{type="session_meta",payload=new{id="b",source="cli"}}),
                Event(now.AddDays(-1),"task_started","t"),Count(now.AddDays(-1).AddMinutes(1),40,40),Event(now.AddDays(-1).AddMinutes(2),"task_complete","t")})+"\n";
            using var sa=new MemoryStream(Encoding.UTF8.GetBytes(a));using var sb=new MemoryStream(Encoding.UTF8.GetBytes(b));
            var book=TokenAccounting.ReadStreams(both?new[]{sa,sb}:new[]{sb},now,default);
            using var index=new MemoryStream(Encoding.UTF8.GetBytes("""{"id":"a","thread_name":"同名会话","updated_at":"2027-01-02T12:00:00Z"}"""+"\n"+"""{"id":"b","thread_name":"同名会话","updated_at":"2027-01-01T12:00:00Z"}"""+"\n"));
            book.ApplyTitleIndex(index,true,default);return book;
        }
        var detail=new TokenDetailWindow(settings.Theme,settings.Profile,()=>{});
        detail.Update(Book(true),now);
        ComboBox Picker(string title)=>Controls<ComboBox>(detail).Single(c=>System.Windows.Automation.AutomationProperties.GetName(c)==title);
        var range=Picker("Token详情范围");var session=Picker("会话选择");var task=Picker("任务选择");
        Expect(range.Items.Cast<string>().SequenceEqual(new[]{"会话与任务","今天","近 7 天","近 30 天"})&&session.Items.Count==2&&task.Items.Count==3&&task.SelectedIndex==1,"unified hierarchy and latest task default");
        Expect(Text(detail).Contains("总 Token：20"),"latest task shows only this root turn");
        task.SelectedIndex=0;Expect(Text(detail).Contains("总 Token：30"),"all tasks session cumulative");
        task.SelectedIndex=2;Expect(Text(detail).Contains("总 Token：10"),"choose older visible task");
        detail.Update(Book(true),now);Expect(task.SelectedIndex==2&&Text(detail).Contains("总 Token：10"),"refresh preserves selected stable task");
        detail.Update(Book(false),now);Expect(Text(detail).Contains("未知")&&!Text(detail).Contains("总 Token：40")&&!Text(detail).Contains("总 Token：10"),"missing selected task never jumps");
        detail.Update(Book(true),now);Expect(task.SelectedIndex==2&&Text(detail).Contains("总 Token：10"),"selection recovers after reappearance");
        session.SelectedIndex=1;Expect(Text(detail).Contains("总 Token：40"),"other same-title session isolated");
        range.SelectedIndex=1;Expect(Text(detail).Contains("总 Token：30"),"history independent of session picker");
        range.SelectedIndex=0;Expect(Text(detail).Contains("总 Token：40"),"return to same selection");
        detail.Width=340;Render(detail,settings,output,"token-selection-narrow");
        Grid Header()=>Controls<Grid>(detail).Single(x=>System.Windows.Automation.AutomationProperties.GetAutomationId(x)=="TokenDetailHeader");
        var resize=Controls<System.Windows.Controls.Primitives.Thumb>(detail).Single(t=>System.Windows.Automation.AutomationProperties.GetAutomationId(t)=="TokenDetailResize0");
        double original=Header().ColumnDefinitions[0].Width.Value;
        resize.RaiseEvent(new System.Windows.Controls.Primitives.DragDeltaEventArgs(110,0){RoutedEvent=System.Windows.Controls.Primitives.Thumb.DragDeltaEvent});
        double changed=Header().ColumnDefinitions[0].Width.Value;
        Expect(changed>original+100,"real column thumb drag adjusts width");
        for(int i=1;i<6;i++){
            int idx=i;double previousWidth=Header().ColumnDefinitions[idx].Width.Value;
            var thumb=Controls<System.Windows.Controls.Primitives.Thumb>(detail).Single(t=>System.Windows.Automation.AutomationProperties.GetAutomationId(t)=="TokenDetailResize"+idx);
            thumb.RaiseEvent(new System.Windows.Controls.Primitives.DragDeltaEventArgs(15,0){RoutedEvent=System.Windows.Controls.Primitives.Thumb.DragDeltaEvent});
            Expect(Header().ColumnDefinitions[idx].Width.Value>previousWidth+14,"each of six columns independently resizes");
        }
        detail.Update(Book(true),now);
        Expect(Math.Abs(Header().ColumnDefinitions[0].Width.Value-changed)<.1&&Controls<Grid>(detail).Where(x=>System.Windows.Automation.AutomationProperties.GetAutomationId(x)=="TokenDetailRow").All(r=>Math.Abs(r.ColumnDefinitions[0].Width.Value-changed)<.1),"refresh preserves adjusted width and header/rows aligned");
        Render(detail,settings,output,"token-selection-resized");
        detail.Update(null,now);Expect(!Text(detail).Contains("同名会话")&&Text(detail).Contains("暂无可信记录"),"unavailable details clear title data");
        detail.Close();
    }

    private static void IndependentWindows(AppSettings settings)
    {
        var stat=new TokenHistoryWindow(null,null,null,_=>true,null,settings.Theme,settings.Profile);
        var date=new SubscriptionDateWindow(null,_=>true,settings.Theme,settings.Profile);
        bool statClosed=false,dateClosed=false;
        stat.Closed+=(_,_)=>statClosed=true;date.Closed+=(_,_)=>dateClosed=true;
        stat.WindowState=WindowState.Minimized;date.WindowState=WindowState.Minimized;
        AppController.RaiseExistingPanel(stat);AppController.RaiseExistingPanel(date);
        Expect(stat.WindowState==WindowState.Normal&&date.WindowState==WindowState.Normal&&stat.Topmost&&date.Topmost,"explicit reopen restores independent statistics/date panels");
        using(ToolPanelWindow.SuspendForModal())
        {
            Expect(!stat.Topmost&&!date.Topmost&&ToolPanelWindow.ModalActive,"synchronous permission dialog has priority over utility windows");
            using(ToolPanelWindow.SuspendForModal())
                Expect(!stat.Topmost&&!date.Topmost,"nested modal does not restore topmost prematurely");
            Expect(!stat.Topmost&&!date.Topmost,"inner modal close leaves suspension");
        }
        Expect(stat.Topmost&&date.Topmost&&!ToolPanelWindow.ModalActive,"outer modal restores tool layers without activation");
        stat.UpdateTheme(settings.Theme=="dark"?"light":"dark",settings.Profile);
        PanelColors.Retheme(date,settings.Theme=="dark"?"light":"dark",settings.Profile);
        Expect(!statClosed&&!dateClosed,"theme/navigation does not close sibling statistics/date windows");
        stat.Close();Expect(statClosed&&!dateClosed,"closing stats leaves manual date");
        date.Close();Expect(dateClosed,"manual date close");
    }

    private static void ToolPanelNativeLayer()
    {
        var ordinary=new Window();var tool=new ToolPanelWindow();
        try
        {
            var handle=new System.Windows.Interop.WindowInteropHelper(tool).EnsureHandle();
            var other=new System.Windows.Interop.WindowInteropHelper(ordinary).EnsureHandle();
            bool Top(IntPtr h)=>(Native.GetWindowLongPtr(h,-20).ToInt64()&8)!=0;
            Expect(!tool.IsVisible&&!ordinary.IsVisible&&Top(handle)&&!Top(other),"native WS_EX_TOPMOST belongs only to hidden isolated utility HWND");
            var guard=new ModalInteraction(ToolPanelWindow.SuspendForModal);
            guard.Run(()=>{
                Expect(!Top(handle)&&!Top(other),"native modal demotes utility HWND; ordinary window untouched");
                guard.Run(()=>{Expect(!Top(handle),"nested native modality remains demoted");return true;},()=>{});
                return true;
            },()=>{});
            Expect(Top(handle)&&!tool.IsVisible&&!ordinary.IsVisible,"native topmost restored without showing or activation");
        }
        finally{tool.Close();ordinary.Close();}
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
        var finishedBatch=batch with {Tasks=batch.Tasks.Select(t=>t with {End=now,Rate=null}).ToArray(),Rate=31,RatePartial=true};
        card.Refresh(sample,settings.Profile,"",now,false,finishedBatch,TokenDisplayOptions.All);
        Expect(Text(card).Contains("均* ≈31 tok/s")&&((Border)card.Content).ToolTip is string note&&
            note.Contains("部分平均 ≈31 tok/s")&&note.Contains("部分平均：只有有效生成区间"),"partial average and explanation");
        Render(card,settings,output,"tasks-partial");
        card.Refresh(sample,settings.Profile,"",now,false,finishedBatch with {RatePartial=false},TokenDisplayOptions.All);
        Expect(Text(card).Contains("均 ≈31 tok/s"),"full average");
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
        foreach(var title in new[]{"统计与套餐说明","Token 消耗图说明","Plus 5 小时触底次数说明","可用重置说明","手动订阅日期说明"})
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
        Expect(chart.WindowState==WindowState.Normal&&chart.Topmost&&Math.Abs(PlotScroll().HorizontalOffset-browseOffset)<1,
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

    private static void IP(AppSettings settings,string? output)
    {
        int confirmations=0,requests=0;
        bool accept=false,enabled=true;
        string? copied=null;
        CancellationToken token=default;
        var delayed=new TaskCompletionSource<IPCheckResult>();
        var value=new IPCheckResult {Address="192.0.2.20",Family="IPv4",CheckedAt=DateTimeOffset.UnixEpoch,
            RiskScore=0,Asn=64500,Isp="Example",Vpn=false,Proxy=true};
        Window Make(IPCheckPanelState state,bool legacyPreference=false)=>AppController.CreateIPPanel(
            settings,state,()=>enabled,
            (_,_,_)=>{confirmations++;return accept;},
            ct=>{token=ct;return ++requests==1?Task.FromResult(value):delayed.Task;},(_,ip)=>copied=ip);
        var refused=new IPCheckPanelState();
        Click(Make(refused,true),"检测…");
        Expect(!refused.IsOpen && requests==0 && confirmations==1,"declined consent");
        var state=new IPCheckPanelState();
        var panel=Make(state);
        Expect(panel.Title=="RemiMate · 检测出口 IP"&&requests==0&&confirmations==1&&!ButtonFor(panel,"显示").IsEnabled,
            "legacy unchecked preference still opens manual panel without network or prompt");
        accept=true; Click(panel,"检测…");
        Expect(requests==1 && confirmations==2 && state.Phase==IPPanelPhase.Ready &&
            !Text(panel).Contains(value.Address) && Text(panel).Contains("IPQuery 风险指标  0 / 100") && Text(panel).Contains("未匹配") && Text(panel).Contains("ProdClub TRUST") && Text(panel).Contains("Tor 未知"),"masked response");
        Expect(Text(panel).Contains("不代表 Codex 实际出口；低风险不保证安全。"),"concise essential IP caution");
        var help=Controls<Button>(panel).Single(b=>Equals(b.Content,"ⓘ"));
        var explain=(TextBlock)((Panel)System.Windows.LogicalTreeHelper.GetParent(System.Windows.LogicalTreeHelper.GetParent(help))).Children[
            ((Panel)System.Windows.LogicalTreeHelper.GetParent(System.Windows.LogicalTreeHelper.GetParent(help))).Children.IndexOf((UIElement)System.Windows.LogicalTreeHelper.GetParent(help))+1];
        Expect(explain.Visibility==Visibility.Collapsed&&explain.Text.Contains("留存情况未知")&&explain.Text.Contains("不能换算"),"IP privacy and source caveats available but collapsed");
        help.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));Expect(explain.Visibility==Visibility.Visible,"IP explanation opens");
        help.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));Expect(explain.Visibility==Visibility.Collapsed,"IP explanation closes");
        Expect(panel.Topmost,"IP tool panel always on top");Render(panel,settings,output,"ip");
        Click(panel,"显示");
        Expect(Text(panel).Contains(value.Address),"reveal");
        Click(panel,"隐藏");
        accept=false; Click(panel,"复制…");
        Expect(copied==null && !Text(panel).Contains(value.Address),"copy refused");
        accept=true; Click(panel,"复制…");
        Expect(copied==value.Address,"mock copy");
        Click(panel,"检测…");
        Expect(confirmations==5 && requests==2 && state.Result==null && !ButtonFor(panel,"检测…").IsEnabled,"pending check");
        Click(panel,"取消并清除");
        Expect(token.IsCancellationRequested && !state.IsOpen,"cancellation");
        delayed.SetResult(value);
        Dispatcher.CurrentDispatcher.Invoke(()=>{},DispatcherPriority.Background);
        Expect(state.Result==null && !Text(panel).Contains("Example") && !Text(panel).Contains(value.Address),"late response");
        enabled=false;
        var disabled=Make(new IPCheckPanelState(),true);
        Click(disabled,"检测…");
        Expect(requests==2 && confirmations==5,"app lifecycle disabled check, regardless of legacy preference");
        disabled.Close();
    }

    private static void Notices(AppSettings settings,string? output)
    {
        var now=new DateTimeOffset(2027,1,2,13,16,21,TimeSpan.FromHours(8));
        ResetNotice? latest=null;
        string? opened=null;
        int refreshes=0;
        string status="尚未查询";
        DateTimeOffset? checkedAt=null;
        ResetNoticeArchive? archive=null;
        bool busy=false;
        var window=AppController.CreateNoticePanel(settings,()=> (status,latest),url=>opened=url,out var refresh,()=>refreshes++,()=>archive,()=>now,()=>checkedAt,()=> (busy,checkedAt?.AddMinutes(5)));
        Expect(window.Title=="RemiMate · 特殊额度重置公告","consistent notice title");
        var queryTime=Controls<TextBox>(window).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="本次查询时间");
        Expect(queryTime.IsReadOnly&&queryTime.IsReadOnlyCaretVisible&&queryTime.Text=="—","first query time unknown and selectable");
        Expect(Controls<Button>(window).Count()==3&&!Controls<Button>(window).Any(b=>Equals(b.Content,"关闭")),"native titlebar only");
        var summary=Controls<TextBox>(window).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="公开重置统计");
        Expect(summary.IsReadOnly&&summary.IsReadOnlyCaretVisible&&summary.Text.Contains("今年累计：总 —")&&summary.Text.Contains("近 30 天：总 —"),"first public statistics unknown");
        var info=Controls<Button>(window).Single(b=>Equals(b.Content,"ⓘ"));
        info.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Expect(Text(window).Contains("适用范围看原帖")&&Text(window).Contains("近 30 天含今天，可跨年")&&Text(window).Contains("非个人余额"),"short public statistics explanation");
        info.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        archive=new ResetNoticeArchive(now,now,[]);
        refresh();Expect(summary.Text.Contains("今年累计：总 0 次")&&summary.Text.Contains("近 30 天：总 0 次"),"valid empty archive zero");
        Click(window,"手动查询");Expect(refreshes==1,"manual refresh callback");
        bool closed=false;
        window.Closed+=(_,_)=>closed=true;
        Expect(!ButtonFor(window,"打开 X 原帖").IsEnabled,"no source");
        var state=new ResetNoticeState();
        ResetNoticeFeed Feed(ResetNotice record)=>new(now,[record],new(){{record.Id,record.Revision}});
        latest=new ResetNotice("reset-demo",1,"automatic_global","announced",
            "https://x.com/thsottiaux/status/1",now.AddMinutes(-2),now.AddHours(1),["plus"]);
        Expect(state.Evaluate(Feed(latest),now,true).Count==0,"first snapshot");
        now=now.AddMinutes(20);
        var duplicate=latest with {Id="reset-alias",Published=now};
        Expect(state.Evaluate(Feed(duplicate),now,true).Count==0,"same original post across IDs is deduplicated");
        latest=latest with {Id="reset-new",Post="https://x.com/thsottiaux/status/2",Published=now};
        Expect(state.Evaluate(Feed(latest),now,false).Count==0 &&
            state.Evaluate(Feed(latest),now,false).Count==0 &&
            state.Evaluate(Feed(latest),now,true).Count==1 &&
            state.Evaluate(Feed(latest),now,true).Count==0,"quiet retains distinct alert until allowed, once");
        archive=new ResetNoticeArchive(now,now,[
            latest with {Stage="confirmed",Kind="automatic_global",Revision=2},
            latest with {Id="reset-card",Kind="banked",Stage="confirmed",Post="https://x.com/thsottiaux/status/3",Revision=1}
        ]);
        checkedAt=now;status="来源覆盖范围未知";
        refresh();
        Expect(summary.Text.Contains("总 2 次 · 全员重置 1 · 重置卡 1")&&summary.Text.Contains("源更新时间"),"confirmed public totals displayed");
        Expect(queryTime.Text==now.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss",System.Globalization.CultureInfo.InvariantCulture)&&!queryTime.Text.Contains("UTC")&&!queryTime.Text.Contains("查询"),"compact local query timestamp with seconds and no prefix/timezone");
        Expect(!summary.Text.Contains("统计依据查询")&&!summary.Text.Contains("本次查询"),"no duplicate query line");
        var body=Controls<TextBox>(window).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="公告正文与时间");
        var expectedBox=Controls<TextBox>(window).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="预计重置时间");
        var scopeBox=Controls<TextBox>(window).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="公告范围");
        var countdown=Controls<TextBlock>(window).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="预计重置时间倒计时");
        var noticeColors=new PanelColors(settings.Theme=="dark",settings.Profile=="remielle");
        Expect(expectedBox.IsReadOnly&&expectedBox.IsReadOnlyCaretVisible&&expectedBox.Text.Contains("UTC")&&expectedBox.FontWeight==FontWeights.SemiBold&&
            expectedBox.Foreground.ToString()==noticeColors.Green.ToString()&&countdown.Visibility==Visibility.Visible&&countdown.Text=="倒计时 40 分 0 秒",
            "future pending time is emphasized with real local countdown");
        Expect(scopeBox.IsReadOnly&&scopeBox.IsReadOnlyCaretVisible&&scopeBox.Text=="范围：Plus"&&scopeBox.FontWeight==FontWeights.SemiBold&&
            scopeBox.Foreground.ToString()==noticeColors.Green.ToString()&&scopeBox.Foreground.ToString()==expectedBox.Foreground.ToString(),"named scope matches future time color without claiming everyone");
        Expect(Text(window).Contains("预告")&&body.IsReadOnly&&body.IsReadOnlyCaretVisible&&
            Text(window).Contains("公告发布时间")&&Text(window).Contains("预计重置时间")&&!Text(window).Contains("发布公告时间")&&Text(window).Contains("UTC")&&
            Text(window).Contains("范围：Plus")&&!Text(window).Contains("原始来源已核验")&&opened==null,"selectable concise announcement");
        int start=body.Text.IndexOf("公告发布时间",StringComparison.Ordinal);
        body.Select(start,"公告发布时间".Length);refresh();
        Expect(body.SelectedText=="公告发布时间","redundant refresh retains user selection");
        summary.Select(0,4);refresh();
        Expect(summary.SelectedText=="今年累计","statistics selectable, redundant refresh keeps selection");
        expectedBox.Select(0,"预计重置时间".Length);scopeBox.Select(3,4);now=now.AddSeconds(1);refresh();
        Expect(countdown.Text=="倒计时 39 分 59 秒"&&expectedBox.SelectedText=="预计重置时间"&&scopeBox.SelectedText=="Plus"&&body.SelectedText=="公告发布时间"&&scopeBox.Foreground.ToString()==expectedBox.Foreground.ToString(),
            "clock tick changes countdown, not selectable content and keeps matching color");
        string opposite=settings.Theme=="dark"?"light":"dark";
        var movedTheme=PanelColors.Retheme(window,opposite,settings.Profile);refresh();
        Expect(expectedBox.Foreground.ToString()==movedTheme.Green.ToString()&&scopeBox.Foreground.ToString()==expectedBox.Foreground.ToString(),
            "retiming uses the current theme palette for both fields");
        PanelColors.Retheme(window,settings.Theme,settings.Profile);refresh();
        Expect(window.Topmost,"notice tool panel always on top");Render(window,settings,output,"notice");
        var button=ButtonFor(window,"手动查询");
        Expect(System.Windows.LogicalTreeHelper.GetParent(button)==System.Windows.LogicalTreeHelper.GetParent(queryTime),"query timestamp follows button in same row");
        Expect(button.ToolTip is string && !body.Text.Contains("可查询时间"),"cooldown stays in tooltip");
        var previousTime=queryTime.Text;
        busy=true;refresh();
        Expect(!button.IsEnabled && queryTime.Text==previousTime,"pending request keeps successful timestamp");
        busy=false;refresh();
        double originalWidth=window.Width;window.Width=window.MinWidth;
        Render(window,settings,output,"notice-narrow");
        var row=(FrameworkElement)System.Windows.LogicalTreeHelper.GetParent(queryTime);
        var right=queryTime.TransformToAncestor(row).Transform(new Point(queryTime.ActualWidth,0)).X;
        Expect(right<=row.ActualWidth+1&&queryTime.ActualWidth+queryTime.Margin.Left+queryTime.Margin.Right>=queryTime.DesiredSize.Width-1,"narrow notice date is not clipped");
        var forecast=(FrameworkElement)System.Windows.LogicalTreeHelper.GetParent(expectedBox);
        foreach(var part in new FrameworkElement[]{expectedBox,countdown})
        {
            var edge=part.TransformToAncestor(forecast).Transform(new Point(part.ActualWidth,0)).X;
            Expect(edge<=forecast.ActualWidth+1 && part.ActualHeight+part.Margin.Top+part.Margin.Bottom>=part.DesiredSize.Height-1,
                "long expected-reset label and countdown fit narrow wrap layout");
        }

        window.Width=originalWidth;
        status="查询失败 · 显示缓存";
        now=now.AddMinutes(1);
        refresh();Expect(Text(window).Contains("查询失败")&&Text(window).Contains("显示缓存")&&Text(window).Contains("公告发布时间")&&summary.Text.Contains("总 2 次")&&queryTime.Text==previousTime,"failed refresh retains cache and last successful query");
        Render(window,settings,output,"notice-cache-error");
        status="来源覆盖范围未知";
        refresh();
        Click(window,"打开 X 原帖");
        Expect(opened==latest.Post,"mock post");
        latest=latest with {Stage="confirmed",Revision=2};
        Expect(state.Evaluate(Feed(latest),now,true).Count==1,"completion");
        state=JsonSerializer.Deserialize<ResetNoticeState>(JsonSerializer.Serialize(state))!;
        Expect(state.Evaluate(Feed(latest),now,true).Count==0,"dedup after restart");
        refresh();
        Expect(body.Text.Contains("已确认 ·")&&!body.Text.Contains("预告")&&countdown.Visibility==Visibility.Collapsed&&
            expectedBox.FontWeight==FontWeights.Normal&&expectedBox.Foreground.ToString()==noticeColors.Muted.ToString()&&
            scopeBox.Foreground.ToString()==expectedBox.Foreground.ToString(),"confirmed expected time and scope are neutral with no countdown");
        Render(window,settings,output,"notice-confirmed");
        latest=latest with {Stage="rolling_out",Expected=now.AddSeconds(3),Plans=[]};refresh();
        Expect(countdown.Text=="倒计时 3 秒"&&scopeBox.Text=="范围：范围未说明"&&scopeBox.Foreground.ToString()==noticeColors.Green.ToString(),"pending rollout countdown and matching scope color");
        var priorScopeColor=scopeBox.Foreground.ToString();
        now=now.AddSeconds(4);refresh();
        Expect(countdown.Text=="等待确认"&&countdown.Visibility==Visibility.Visible&&expectedBox.FontWeight==FontWeights.Normal&&
            scopeBox.Foreground.ToString()!=priorScopeColor&&scopeBox.Foreground.ToString()==expectedBox.Foreground.ToString()&&
            expectedBox.Foreground.ToString()==noticeColors.Muted.ToString(),
            "elapsed pending time and scope simultaneously neutral, waiting instead of claiming completed");
        Render(window,settings,output,"notice-waiting");
        latest=latest with {Expected=null};refresh();
        Expect(expectedBox.Text=="预计重置时间 未说明"&&countdown.Visibility==Visibility.Collapsed&&
            scopeBox.Foreground.ToString()==expectedBox.Foreground.ToString()&&expectedBox.Foreground.ToString()==noticeColors.Muted.ToString(),"unknown expected time never invented; scope matches neutral state");
        latest=latest with {Post="https://example.invalid/"};
        refresh();
        Expect(!ButtonFor(window,"打开 X 原帖").IsEnabled,"untrusted source");
        window.Close();
        Expect(closed,"notice closed");
    }
    private static void OfficialStatus(AppSettings settings,string? output)
    {
        var now=DateTimeOffset.Parse("2027-01-02T06:00:00Z");var monitor=new OfficialStatusMonitor();
        int manual=0,links=0;
        var window=AppController.CreateOfficialStatusPanel(settings,monitor,()=>manual++,()=>links++,out var refresh,()=>now);
        Expect(!monitor.Enabled&&monitor.LastAttempt==null&&Text(window).Contains("尚未查询")&&Text(window).Contains("整体状态：未知"),"official panel default offline/unknown");
        Click(window,"手动查询");Expect(manual==1&&monitor.LastAttempt==null,"manual callback isolated");
        var group=new OfficialStatusGroup(OfficialStatusLevel.Operational,5,5);
        var summary=new OfficialStatusSummary(OfficialStatusLevel.Operational,group,group,group,OfficialStatusLevel.Operational,now,now.AddDays(-1));
        var ticket=monitor.Begin(true,now)!.Value;
        refresh();Expect(!ButtonFor(window,"手动查询").IsEnabled,"official in-flight coalesced");
        monitor.Complete(ticket,new(summary,[]),now);refresh();
        Expect(Text(window).Contains("整体状态：正常")&&Text(window).Contains("Codex Desktop：正常")&&Text(window).Contains("暂无官方故障记录"),"authoritative normal states");
        var services=Controls<TextBox>(window).Single(b=>System.Windows.Automation.AutomationProperties.GetName(b)=="服务状态");
        services.Select(0,7);refresh();Expect(services.IsReadOnly&&services.SelectedText=="ChatGPT","selectable stable status text");
        Expect(window.Topmost,"official status tool panel always on top");Render(window,settings,output,"official-status");
        now=now.AddMinutes(5);ticket=monitor.Begin(true,now)!.Value;monitor.Complete(ticket,new(null,null),now);refresh();
        Expect(Text(window).Contains("整体状态：未知")&&Text(window).Contains("缓存")&&!Text(window).Contains("Codex Desktop：正常"),"failure shows unknown not cache-normal");
        Render(window,settings,output,"official-status-offline");
        Click(window,"打开官方状态页");Expect(links==1,"only explicit website callback");
        window.Close();
    }
}
