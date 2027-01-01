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
    private readonly TextBlock _plan, _profile, _source, _status;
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
        title.Children.Add(_profile); title.Children.Add(_plan);
        stack.Children.Add(title);
        _source = Text("暂无额度数据", 11, FontWeights.Normal);
        _source.Margin = new Thickness(0, 2, 0, 0);
        stack.Children.Add(_source);
        _short = new Row(stack, "5 小时");
        _long = new Row(stack, "7 天");
        _status = Text("右键设置 · 手动显示无需敏感权限", 10, FontWeights.Normal);
        _status.Margin = new Thickness(0, 9, 0, 0);
        _status.TextWrapping = TextWrapping.NoWrap;
        stack.Children.Add(_status);
        _border.Child = stack;
        Content = _border;
        ApplyTheme("light", "remielle", darkOverride: false);
    }

    private static TextBlock Text(string text, double size, FontWeight weight) => new()
    {
        Text = text, FontSize = size, FontWeight = weight, VerticalAlignment = VerticalAlignment.Center,
        FontFamily = new FontFamily("Segoe UI, Microsoft YaHei UI")
    };

    private static Brush C(byte r, byte g, byte b)
    { var brush = new SolidColorBrush(Color.FromRgb(r, g, b)); brush.Freeze(); return brush; }

    private static bool Dark(string theme)
    {
        if (theme == "dark") return true;
        if (theme == "light") return false;
        try { return Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) is int value && value == 0; }
        catch { return false; }
    }

    public void ApplyTheme(string theme, string profile, bool? darkOverride = null)
    {
        bool dark = darkOverride ?? Dark(theme), pink = profile == "remielle";
        _border.Background = dark ? (pink ? C(51, 35, 51) : C(38, 34, 56)) : (pink ? C(255, 241, 246) : C(246, 243, 255));
        _border.BorderBrush = dark ? (pink ? C(128, 81, 118) : C(107, 95, 151)) : (pink ? C(227, 181, 202) : C(196, 184, 234));
        _foreground = dark ? C(249, 244, 255) : C(52, 40, 78);
        _muted = dark ? C(193, 182, 212) : C(100, 86, 132);
        _track = dark ? C(78, 68, 97) : C(223, 214, 246);
        _accent = dark ? (pink ? C(243, 168, 203) : C(210, 184, 255)) : (pink ? C(147, 66, 114) : C(114, 78, 180));
        _green = dark ? C(118, 235, 184) : C(4, 101, 70);
        _yellow = dark ? C(255, 217, 125) : C(153, 81, 0);
        _red = dark ? C(255, 155, 166) : C(175, 35, 55);
        _plan.Foreground = _foreground; _profile.Foreground = _accent;
        _source.Foreground = _muted; _status.Foreground = _muted;
        foreach (var row in new[] { _short, _long })
        {
            row.Label.Foreground = _foreground; row.Countdown.Foreground = _muted;
            row.Reset.Foreground = _muted; row.Bar.Background = _track;
        }
    }

    private static string Plan(string? plan) => plan?.ToLowerInvariant() switch
    { "plus" => "Plus 套餐", "pro" => "Pro", "free" => "Free", "team" => "Team", "business" => "Business", "enterprise" => "Enterprise", "edu" => "Edu", _ => "套餐未知" };

    public void Refresh(QuotaSnapshot? snapshot, string profile, string status, DateTimeOffset now, bool delayed)
    {
        _plan.Text = "◇  " + Plan(snapshot?.Limits.PlanType);
        _profile.Text = Profiles.CardLabel(profile);
        _source.Text = snapshot is null ? "暂无额度数据" : (snapshot.Live ? "在线只读额度" : "本地历史额度 · 可能并非当前账号") + "  " + snapshot.Timestamp.ToLocalTime().ToString("HH:mm:ss");
        _status.Text = status;
        RefreshRow(_short, snapshot?.Limits.Primary, now, delayed);
        RefreshRow(_long, snapshot?.Limits.Secondary, now, delayed);
        AutomationProperties.SetName(this, _plan.Text + "，" + _short.Balance.Text + "，" + _long.Balance.Text + "，" + _source.Text);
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
