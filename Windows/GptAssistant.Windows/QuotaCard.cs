using System;
using System.Windows;
using System.Windows.Automation;

using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.Win32;
using GptAssistant.Core;

namespace GptAssistant.Windows;

internal sealed class QuotaCard : PassiveWindow
{
    private readonly Border _border;
    private readonly TextBlock _plan, _profile, _source, _status, _token;
    private readonly TextBlock _current, _conversation, _duration, _billingDate;
    public static double DisplayHeight(TokenDisplayOptions options,bool showBillingDate=false)=>CardHeight+18*((options.Current?1:0)+(options.Conversation?1:0)+(options.Duration?1:0)+(showBillingDate?1:0));
    private readonly Row _short, _long;
    public const double CardWidth = 326, CardHeight = 218;
    private Brush _foreground = Brushes.Black, _muted = Brushes.Gray, _track = Brushes.LightGray, _accent = Brushes.MediumPurple;
    private Brush _green = Brushes.SeaGreen, _yellow = Brushes.DarkGoldenrod, _red = Brushes.IndianRed;

    private sealed class Row
    {
        public TextBlock Label { get; }
        public TextBlock Balance { get; }
        public TextBlock Countdown { get; }
        public TextBlock Reset { get; }
        public ProgressBar Bar { get; }
        public Row(StackPanel parent, string name)
        {
            var first = new DockPanel { Margin = new Thickness(0, 7, 0, 2) };
            Label = Text(name, 13, FontWeights.SemiBold);
            Balance = Text("余量未知", 13, FontWeights.SemiBold);
            DockPanel.SetDock(Balance, Dock.Right);
            first.Children.Add(Balance); first.Children.Add(Label);
            Bar = new ProgressBar { Minimum = 0, Maximum = 100, Height = 6, Margin = new Thickness(0, 2, 0, 4), IsHitTestVisible = false };
            var second = new DockPanel();
            Countdown = Text("下次重置时间待定", 11, FontWeights.Normal);
            Reset = Text("", 11, FontWeights.Normal);
            DockPanel.SetDock(Reset, Dock.Right);
            second.Children.Add(Reset); second.Children.Add(Countdown);
            parent.Children.Add(first); parent.Children.Add(Bar); parent.Children.Add(second);
        }
    }

    public QuotaCard() : base(clickThrough: false)
    {
        Width = CardWidth; Height = CardHeight;
        _border = new Border { CornerRadius = new CornerRadius(15), BorderThickness = new Thickness(1), Padding = new Thickness(16, 12, 16, 10) };
        var stack = new StackPanel();
        var title = new DockPanel();
        _profile = Text("小蕾米", 12, FontWeights.SemiBold);
        _plan = Text("◇  套餐未知", 18, FontWeights.SemiBold);
        DockPanel.SetDock(_profile, Dock.Right);
        _token = Text("", 11, FontWeights.SemiBold);
        _token.Margin = new Thickness(0,0,8,0);_token.Visibility=Visibility.Collapsed;
        DockPanel.SetDock(_token,Dock.Right);
        _plan.TextTrimming=TextTrimming.CharacterEllipsis;
        title.Children.Add(_profile); title.Children.Add(_token); title.Children.Add(_plan);
        stack.Children.Add(title);
        _source = Text("暂无额度数据", 11, FontWeights.Normal);
        _source.Margin = new Thickness(0, 2, 0, 0);
        stack.Children.Add(_source);
        _short = new Row(stack, "5 小时");
        _long = new Row(stack, "7 天");
        TextBlock Metric()
        {
            var row=Text("",11,FontWeights.SemiBold);
            row.Height=18;row.Visibility=Visibility.Collapsed;row.TextTrimming=TextTrimming.CharacterEllipsis;
            stack.Children.Add(row);return row;
        }
        _current=Metric();_conversation=Metric();_duration=Metric();
        _status = Text("右键设置 · 手动显示无需敏感权限", 10, FontWeights.Normal);
        _status.Margin = new Thickness(0, 9, 0, 0);
        _status.TextWrapping = TextWrapping.NoWrap;
        stack.Children.Add(_status);
        _billingDate=Metric();
        AutomationProperties.SetAutomationId(_billingDate,"QuotaCardBillingDate");
        _border.Child = stack;
        Content = _border;
        ApplyTheme("light", "remielle", darkOverride: false);
    }

    private static TextBlock Text(string text, double size, FontWeight weight) => new()
    {
        Text = text, FontSize = size, FontWeight = weight, VerticalAlignment = VerticalAlignment.Center,
        FontFamily = new FontFamily("Segoe UI, Microsoft YaHei UI")
    };

    internal static bool Dark(string theme)
    {
        if (theme == "dark") return true;
        if (theme == "light") return false;
        try { return Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) is int value && value == 0; }
        catch { return false; }
    }

    public void ApplyTheme(string theme, string profile, bool? darkOverride = null)
    {
        bool dark = darkOverride ?? Dark(theme), pink = profile == "remielle";
        var colors = new PanelColors(dark,pink);
        _border.Background = colors.Background;
        _border.BorderBrush = colors.BorderBrush;
        _foreground = colors.Foreground;
        _muted = colors.Muted;
        _track = colors.Track;
        _accent = colors.Accent;
        _green = colors.Green;
        _yellow = colors.Yellow;
        _red = colors.Red;
        _plan.Foreground = _foreground; _profile.Foreground = _accent;
        _source.Foreground = _muted; _status.Foreground = _muted; _token.Foreground=_muted;_current.Foreground=_conversation.Foreground=_duration.Foreground=_billingDate.Foreground=_foreground;
        foreach (var row in new[] { _short, _long })
        {
            row.Label.Foreground = _foreground; row.Countdown.Foreground = _muted;
            row.Reset.Foreground = _muted; row.Bar.Background = _track;
        }
    }

    private static string Plan(string? plan) => plan?.ToLowerInvariant() switch
    { "plus" => "Plus 套餐", "pro" => "Pro", "free" => "Free", "team" => "Team", "business" => "Business", "enterprise" => "Enterprise", "edu" => "Edu", _ => "套餐未知" };

    public void Refresh(QuotaSnapshot? snapshot, string profile, string status, DateTimeOffset now, bool delayed, TokenBatch? tokenBatch=null,TokenDisplayOptions? display=null,SubscriptionDate? billingDate=null,TimeZoneInfo? dateZone=null)
    {
        _plan.Text = "◇  " + Plan(snapshot?.Limits.PlanType);
        _profile.Text = Profiles.CardLabel(profile);
        _source.Text = snapshot is null ? "暂无额度数据" : (snapshot.Live ? "在线只读额度" : "本地历史额度 · 可能并非当前账号") + "  " + snapshot.Timestamp.ToLocalTime().ToString("HH:mm:ss");
        _status.Text = status;
        var options=display??(tokenBatch is null?new():new(Speed:true));
        TokenBatch? meter=options.Any?tokenBatch?.At(now):null;
        var date=billingDate?.CardPresentation(now,dateZone);
        Height=DisplayHeight(options,date is not null);
        _billingDate.Visibility=date is null?Visibility.Collapsed:Visibility.Visible;
        _billingDate.Text=date?.Text??"";
        _billingDate.ToolTip=date?.ToolTip;
        AutomationProperties.SetName(_billingDate,_billingDate.Text);
        bool show=options.Speed;
        _token.Visibility=show?Visibility.Visible:Visibility.Collapsed;
        _token.Text=show?(meter?.CardSpeedLabel??"— tok/s"):"";
        string? detail=options.Any?(meter??TokenBatch.Empty).DisplayDetail(options,now):null;
        _token.ToolTip=show?detail:null;
        _border.ToolTip=detail;
        void Metric(TextBlock row,bool enabled,string text)
        {
            row.Visibility=enabled?Visibility.Visible:Visibility.Collapsed;
            row.Text=enabled?text:"";row.ToolTip=enabled?detail:null;
        }
        Metric(_current,options.Current,"本次 Token："+(meter?.CurrentLabel??"未知"));
        Metric(_conversation,options.Conversation,"对话累计 Token："+(meter?.ConversationLabel??"未知"));
        Metric(_duration,options.Duration,"运行时间："+TokenBatch.DurationLabel(meter?.Elapsed(now)));
        RefreshRow(_short, snapshot?.Limits.Primary, now, delayed);
        RefreshRow(_long, snapshot?.Limits.Secondary, now, delayed);
        AutomationProperties.SetName(this, _plan.Text + "，" + _short.Balance.Text + "，" + _long.Balance.Text + "，" + _source.Text + (options.Any?"，"+string.Join("，",new[]{_token.Text,_current.Text,_conversation.Text,_duration.Text}):"")+(date is null?"":"，"+date.Text));
    }

    private void RefreshRow(Row row, QuotaWindow? value, DateTimeOffset now, bool delayed)
    {
        int? remaining = value?.Remaining(now);
        row.Balance.Text = value?.BalanceLabel(now, delayed) ?? "余量未知";
        row.Countdown.Text = value?.Countdown(now) ?? "下次重置时间待定";
        row.Reset.Text = value?.ResetsAt?.ToLocalTime().ToString("MM/dd HH:mm") ?? "";
        row.Bar.Value = remaining ?? 0;
        row.Bar.Foreground = row.Balance.Foreground = value?.IsEstimated(now) == true && delayed ? _muted :
            remaining is int n ? n < 20 ? _red : n < 40 ? _yellow : _green : _muted;
        row.Bar.Opacity = value?.IsEstimated(now) == true ? 0.55 : 1;
    }
}

internal sealed class PanelColors
{
    private static readonly System.Runtime.CompilerServices.ConditionalWeakTable<Window,PanelColors> Palettes=new();
    public readonly Brush Background, BorderBrush, Foreground, Muted, Track, Accent, Green, Yellow, Red;
    private static Brush C(byte r, byte g, byte b)
    { var brush = new SolidColorBrush(Color.FromRgb(r, g, b)); brush.Freeze(); return brush; }

    public PanelColors(bool dark,bool pink)
    {
        Background = dark ? (pink ? C(51, 35, 51) : C(38, 34, 56)) : (pink ? C(255, 241, 246) : C(246, 243, 255));
        BorderBrush = dark ? (pink ? C(128, 81, 118) : C(107, 95, 151)) : (pink ? C(227, 181, 202) : C(196, 184, 234));
        Foreground = dark ? C(249, 244, 255) : C(52, 40, 78);
        Muted = dark ? C(193, 182, 212) : C(100, 86, 132);
        Track = dark ? C(78, 68, 97) : C(223, 214, 246);
        Accent = dark ? (pink ? C(243, 168, 203) : C(210, 184, 255)) : (pink ? C(147, 66, 114) : C(114, 78, 180));
        Green = dark ? C(118, 235, 184) : C(4, 101, 70);
        Yellow = dark ? C(255, 217, 125) : C(153, 81, 0);
        Red = dark ? C(255, 155, 166) : C(175, 35, 55);
    }

    internal static PanelColors? Current(Window window)=>Palettes.TryGetValue(window,out var colors)?colors:null;

    public static PanelColors Retheme(Window window,string theme,string profile)
    {
        if(!Palettes.TryGetValue(window,out var previous))return Apply(window,theme,profile);
        var next=new PanelColors(QuotaCard.Dark(theme),profile=="remielle");
        var old=new[]{previous.Background,previous.BorderBrush,previous.Foreground,previous.Muted,previous.Track,previous.Accent,previous.Green,previous.Yellow,previous.Red};
        var replacements=new[]{next.Background,next.BorderBrush,next.Foreground,next.Muted,next.Track,next.Accent,next.Green,next.Yellow,next.Red};
        void Replace(DependencyObject node,DependencyProperty property)
        {
            if(node.ReadLocalValue(property) is not Brush brush)return;
            for(int i=0;i<old.Length;i++)if(brush.ToString()==old[i].ToString())
            {node.SetCurrentValue(property,replacements[i]);return;}
        }
        void Walk(DependencyObject node)
        {
            if(node is Control){Replace(node,Control.ForegroundProperty);Replace(node,Control.BackgroundProperty);Replace(node,Control.BorderBrushProperty);}
            if(node is TextBlock){Replace(node,TextBlock.ForegroundProperty);Replace(node,TextBlock.BackgroundProperty);}
            if(node is Panel)Replace(node,Panel.BackgroundProperty);
            if(node is Border){Replace(node,Border.BackgroundProperty);Replace(node,Border.BorderBrushProperty);}
            foreach(var child in LogicalTreeHelper.GetChildren(node))if(child is DependencyObject d)Walk(d);
        }
        Walk(window);window.Background=next.Background;window.Foreground=next.Foreground;
        Palettes.Remove(window);Palettes.Add(window,next);
        return next;
    }
    public static PanelColors Apply(Window window,string theme,string profile)
    {
        var colors=new PanelColors(QuotaCard.Dark(theme),profile=="remielle");
        window.Background=colors.Background;
        window.Foreground=colors.Foreground;
        Palettes.Remove(window);Palettes.Add(window,colors);
        return colors;
    }
}
