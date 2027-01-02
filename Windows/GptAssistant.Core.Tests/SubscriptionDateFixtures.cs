using GptAssistant.Core;
using System.Text.Json;

internal static class SubscriptionDateFixtures
{
    public static void Run()
    {
        static void Require(bool condition,string label)
        {
            if(!condition)throw new InvalidOperationException("SubscriptionDate: "+label);
        }
        static SubscriptionDate Make(int y,int m,int d,SubscriptionDateKind kind=SubscriptionDateKind.Renewal)
            => SubscriptionDate.Create(kind,y,m,d)!;
        static DateTimeOffset Instant(string value)=>DateTimeOffset.Parse(value,System.Globalization.CultureInfo.InvariantCulture);
        Require(SubscriptionDate.Create(SubscriptionDateKind.Expiry,2027,2,29) is null,"non-leap day rejected");
        Require(SubscriptionDate.Create(SubscriptionDateKind.Renewal,2028,2,29) is not null,"leap day accepted");
        Require(SubscriptionDate.Create(SubscriptionDateKind.Renewal,2100,2,29) is null,"century rule");
        Require(SubscriptionDate.Create(SubscriptionDateKind.Renewal,2000,2,29) is not null,"400-year rule");
        Require(SubscriptionDate.Create(SubscriptionDateKind.Renewal,0,1,1) is null,"invalid year");
        Require(SubscriptionDate.Create(SubscriptionDateKind.Renewal,10000,1,1) is null,"invalid year");
        Require(SubscriptionDate.Create(SubscriptionDateKind.Renewal,2027,13,1) is null,"invalid month");
        Require(SubscriptionDate.Create(SubscriptionDateKind.Renewal,2027,4,31) is null,"invalid day");
        Require(SubscriptionDate.Create((SubscriptionDateKind)99,2027,1,1) is null,"invalid enum");
        var expiry=Make(2027,1,31,SubscriptionDateKind.Expiry);
        Require(expiry.DateLabel=="2027-01-31","stable civil format");
        Require(expiry.DaysRemaining(new DateOnly(2027,1,30))==1,"tomorrow");
        Require(expiry.DaysRemaining(new DateOnly(2027,1,31))==0,"today");
        Require(expiry.DaysRemaining(new DateOnly(2027,2,1))==-1,"overdue: no guessed renewal");
        var pacific=TimeZoneInfo.FindSystemTimeZoneById("Pacific Standard Time");
        var tokyo=TimeZoneInfo.FindSystemTimeZoneById("Tokyo Standard Time");
        var crossing=Instant("2027-01-31T03:30:00Z");
        Require(expiry.DaysRemaining(crossing,pacific)==1,"local date before midnight");
        Require(expiry.DaysRemaining(crossing,tokyo)==0,"local date after midnight");
        Require(Make(2027,3,15).DaysRemaining(Instant("2027-03-13T20:00:00Z"),pacific)==2,"spring DST day count");
        Require(Make(2027,11,8).DaysRemaining(Instant("2027-11-06T20:00:00Z"),pacific)==2,"fall DST day count");
        Require(Make(2028,3,1).DaysRemaining(new DateOnly(2028,2,28))==2,"leap day included");
        Require(Make(2028,1,1).DaysRemaining(new DateOnly(2027,12,31))==1,"year boundary");
        // Compact row uses civil calendar days and keeps the year in the
        // manual-record tooltip. No guessed recurrence or account assertion.
        Require(expiry.CardPresentation(crossing,pacific)?.Text=="到期 1月31日 · 剩余1天","card expiry, local tomorrow");
        Require(expiry.CardPresentation(crossing,tokyo)?.Text=="到期 1月31日 · 今天","card expiry, local today");
        Require(expiry.CardPresentation(Instant("2027-02-02T12:00:00Z"),TimeZoneInfo.Utc)?.Text=="到期 1月31日 · 已过2天","card expiry, past remains manual");
        var renewal=Make(2027,1,28).CardPresentation(Instant("2027-01-02T10:00:00Z"),TimeZoneInfo.Utc);
        Require(renewal?.Text=="续费 1月28日 · 剩余26天"&&renewal.ToolTip.Contains("2027-01-28")&&renewal.ToolTip.Contains("手动")&&renewal.ToolTip.Contains("不代表"),"card renewal label and explicit manual full date tooltip");
        Require(Make(2028,1,1).CardPresentation(Instant("2027-12-31T12:00:00Z"),TimeZoneInfo.Utc)?.Text=="续费 1月1日 · 剩余1天","card year rollover");
        Require(new SubscriptionDate(SubscriptionDateKind.Expiry,2027,2,30).CardPresentation(crossing,pacific) is null,"card invalid manual date hidden");
        var saved=JsonSerializer.Deserialize<SubscriptionDate>(JsonSerializer.Serialize(expiry));
        Require(saved==expiry && saved.IsValid,"settings model round trip");
        var invalid=JsonSerializer.Deserialize<SubscriptionDate>("""{"Kind":1,"Year":2027,"Month":2,"Day":30}""");
        Require(invalid is {IsValid:false} && invalid.DaysRemaining(new DateOnly(2027,1,1)) is null,"corrupt settings not counted");
        SubscriptionDate? optional=null;
        Require(JsonSerializer.Deserialize<SubscriptionDate?>(JsonSerializer.Serialize(optional)) is null,"unset/clear round trip");
        Console.WriteLine("PASS SubscriptionDate manual civil date, validation, DST, zones and JSON persistence model");
    }
}
