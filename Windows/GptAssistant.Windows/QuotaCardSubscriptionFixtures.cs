using System;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using GptAssistant.Core;

namespace GptAssistant.Windows;

// Offscreen synthetic card fixture, never a controller / real settings / network.
internal static class QuotaCardSubscriptionFixtures
{
    public static void Run(AppSettings settings,Action<bool,string> expect,Action<Window,string> render)
    {
        var now=new DateTimeOffset(2027,1,2,10,0,0,TimeSpan.Zero);
        var date=new SubscriptionDate(SubscriptionDateKind.Expiry,2027,1,28);
        var renewal=new SubscriptionDate(SubscriptionDateKind.Renewal,2027,1,2);
        var past=new SubscriptionDate(SubscriptionDateKind.Expiry,2026,12,31);
        var invalid=new SubscriptionDate(SubscriptionDateKind.Expiry,2027,2,30);
        var temp=Directory.CreateTempSubdirectory("RemiMate-card-date-");
        try
        {
            File.WriteAllText(Path.Combine(temp.FullName,"settings.json"),"{}");
            var defaults=AppSettings.LoadFrom(temp.FullName);
            expect(defaults.ShowBillingDateOnCard&&defaults.CardBillingDate is null,"card date default on but unset hidden");
            var saved=defaults with {BillingDate=date};
            expect(saved.CardBillingDate==date&&saved.Statistics==new StatisticsOptions()&&
                !saved.EffectiveCardDisplay.Any&&!saved.Privacy.Sessions&&!saved.Privacy.Online,
                "card date independent of all statistics, session and quota grants");
            expect(saved.SaveIn(temp.FullName)&&AppSettings.LoadFrom(temp.FullName).CardBillingDate==date,"card date valid saved round trip");
            var off=saved with {ShowBillingDateOnCard=false};
            expect(off.SaveIn(temp.FullName)&&AppSettings.LoadFrom(temp.FullName) is {} read&&
                !read.ShowBillingDateOnCard&&read.CardBillingDate is null&&read.BillingDate==date,"card opt-off persists and retains manual date");
            expect((saved with {BillingDate=invalid}).CardBillingDate is null&&
                (saved with {BillingDate=null}).CardBillingDate is null,"invalid and cleared dates hidden");
        }
        finally{temp.Delete(true);}

        var card=new QuotaCard();
        try
        {
            card.ApplyTheme(settings.Theme,settings.Profile);
            var border=(Border)card.Content;var stack=(StackPanel)border.Child;
            var row=stack.Children.OfType<TextBlock>().Single(t=>AutomationProperties.GetAutomationId(t)=="QuotaCardBillingDate");
            void Show(SubscriptionDate? value,TokenDisplayOptions? metrics=null)=>card.Refresh(null,settings.Profile,"模拟 · 非账户数据",now,false,null,metrics??new(),value,TimeZoneInfo.Utc);
            Show(date);render(card,"card-billing-expiry");
            expect(row.Visibility==Visibility.Visible&&row.Text=="到期 1月28日 · 剩余26天"&&
                row.ToolTip is string hint&&hint.Contains("2027-01-28")&&hint.Contains("手动")&&
                AutomationProperties.GetName(card).Contains(row.Text),"card expiry label tooltip accessible");
            expect(card.Height==QuotaCard.DisplayHeight(new(),true)&&
                Math.Abs(row.ActualHeight-18)<0.1&&row.TranslatePoint(new Point(0,row.ActualHeight),border).Y<=card.Height,
                "date row measured at bottom with no clipping");
            expect(ReferenceEquals(stack.Children[stack.Children.Count-1],row),"date last row");
            Show(renewal);render(card,"card-billing-today");
            expect(row.Text=="续费 1月2日 · 今天","card renewal today");
            Show(past);render(card,"card-billing-past");
            expect(row.Text=="到期 12月31日 · 已过2天","card past no recurrence");
            Show(date,TokenDisplayOptions.All);render(card,"card-billing-metrics");
            expect(card.Height==QuotaCard.DisplayHeight(TokenDisplayOptions.All,true),"date participates in metric card height");
            var work=new PixelRect(0,0,800,600);var pet=new PixelRect(600,410,740,560);
            var placed=PlacementPolicy.PlaceFullCard(work,pet,(int)card.Width,(int)card.Height,true,false,10);
            expect(placed is PixelRect safe&&work.Contains(safe)&&!safe.Intersects(pet)&&!safe.Intersects(PlacementPolicy.HeadProbe(pet)),"date metric card placement avoids pet");
            Show(date);
            var cramped=new PixelRect(0,0,700,255);var anchor=new PixelRect(550,110,690,250);
            expect(PlacementPolicy.PlaceFullCard(cramped,anchor,(int)card.Width,(int)card.Height,false,false,10)==null,
                "actual measured WPF date card hides whole in one-pixel insufficient work area");
            Show(null);render(card,"card-billing-hidden");
            expect(PlacementPolicy.PlaceFullCard(cramped,anchor,(int)card.Width,(int)card.Height,false,false,10) is {Height:218},
                "same area still permits ordinary measured card after date disabled");
            expect(row.Visibility==Visibility.Collapsed&&row.Text==""&&row.ToolTip is null&&
                !AutomationProperties.GetName(card).Contains("1月28日")&&card.Height==QuotaCard.CardHeight,"date unchecked clears layout tooltip accessible name");
            Show(invalid);
            expect(row.Visibility==Visibility.Collapsed&&card.Height==QuotaCard.CardHeight,"invalid direct date fails closed");
        }
        finally{card.Close();}
    }
}
