using System.Globalization;
using System.Text.Json.Serialization;

namespace GptAssistant.Core;

public enum SubscriptionDateKind { Renewal, Expiry }
public sealed record SubscriptionDateCardText(string Text,string ToolTip);

/// <summary>
/// Manual Gregorian billing-calendar date. This is not an automatic subscription
/// status lookup and must never be derived from a quota window reset.
/// </summary>
public sealed record SubscriptionDate(SubscriptionDateKind Kind, int Year, int Month, int Day)
{
    [JsonIgnore]
    public DateOnly? CalendarDate
    {
        get
        {
            if(!Enum.IsDefined(Kind) || Year is <1 or >9999 || Month is <1 or >12 ||
                Day<1 || Day>DateTime.DaysInMonth(Year,Month)) return null;
            return new DateOnly(Year,Month,Day);
        }
    }
    [JsonIgnore]
    public bool IsValid => CalendarDate.HasValue;
    [JsonIgnore]
    public string DateLabel => CalendarDate?.ToString("yyyy-MM-dd",CultureInfo.InvariantCulture)??"--";

    public static SubscriptionDate? Create(SubscriptionDateKind kind,int year,int month,int day)
    {
        var value=new SubscriptionDate(kind,year,month,day);
        return value.IsValid?value:null;
    }

    public static SubscriptionDate? Create(SubscriptionDateKind kind,DateOnly date)
        =>Create(kind,date.Year,date.Month,date.Day);

    /// <summary>Natural calendar days: zero=today, negative=past billing date.</summary>
    public int? DaysRemaining(DateOnly today)
        =>CalendarDate is {} target?target.DayNumber-today.DayNumber:null;

    /// <summary>Compact, local-civil, explicitly manual card display. No lookups or automatic renewal.</summary>
    public SubscriptionDateCardText? CardPresentation(DateTimeOffset now,TimeZoneInfo? timeZone=null)
    {
        if(CalendarDate is not {} date||DaysRemaining(now,timeZone) is not int days)return null;
        string kind=Kind==SubscriptionDateKind.Expiry?"到期":"续费";
        string remaining=days==0?"今天":days>0?"剩余"+days.ToString(CultureInfo.InvariantCulture)+"天":"已过"+(-days).ToString(CultureInfo.InvariantCulture)+"天";
        return new(kind+" "+date.Month.ToString(CultureInfo.InvariantCulture)+"月"+date.Day.ToString(CultureInfo.InvariantCulture)+"日 · "+remaining,
            "手动记录 · "+kind+"日期："+DateLabel+" · "+remaining+"；仅供参考，不代表当前账号的订阅状态。");
    }

    public int? DaysRemaining(DateTimeOffset now,TimeZoneInfo? timeZone=null)
        =>DaysRemaining(DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(now,timeZone??TimeZoneInfo.Local).DateTime));
}
