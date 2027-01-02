using System.Globalization;
using System.Text.Json.Serialization;

namespace GptAssistant.Core;

public enum SubscriptionDateKind { Renewal, Expiry }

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

    public int? DaysRemaining(DateTimeOffset now,TimeZoneInfo? timeZone=null)
        =>DaysRemaining(DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(now,timeZone??TimeZoneInfo.Local).DateTime));
}
