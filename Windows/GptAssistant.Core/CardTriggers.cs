namespace GptAssistant.Core;

public sealed record CardTriggerSettings(bool Completion=true, bool PetClick=true, bool Timed=false, int IntervalMinutes=15)
{
    public CardTriggerSettings Normalize() => IntervalMinutes is >=1 and <=1440
        ? this : this with { IntervalMinutes=15 };
}

/// <summary>Local floating clicks and consented native-window clicks share one preference.</summary>
public static class PetClickAccess
{
    public static bool IsEnabled(CardTriggerSettings triggers, PrivacyOptions privacy, bool native) =>
        triggers.PetClick && (!native || privacy.Mouse);

    public static bool MonitorNative(CardTriggerSettings triggers, PrivacyOptions privacy, bool native) =>
        native && IsEnabled(triggers,privacy,native);

    public static PrivacyOptions Revoke(PrivacyOptions privacy) => privacy with { Mouse=false };
}

public enum CardTrigger { Completion, PetClick, Timer, Explicit }
public readonly record struct CardDecision(bool Show, bool Refresh);

/// <summary>Pure UI policy. Times must come from a monotonic clock, not wall time.</summary>
public sealed class CardTriggerPolicy
{
    private static readonly TimeSpan Cooldown = TimeSpan.FromSeconds(10);
    private static readonly TimeSpan LateTolerance = TimeSpan.FromMinutes(1);
    private CardTriggerSettings settings;
    private TimeSpan? nextTimer, lastShown;

    public CardTriggerPolicy(CardTriggerSettings options, TimeSpan now)
    {
        settings=options.Normalize();
        if(settings.Timed)nextTimer=now+TimeSpan.FromMinutes(settings.IntervalMinutes);
    }

    public void Configure(CardTriggerSettings options, TimeSpan now)
    {
        var next=options.Normalize();
        if(next.Timed!=settings.Timed || next.IntervalMinutes!=settings.IntervalMinutes)
            nextTimer=next.Timed ? now+TimeSpan.FromMinutes(next.IntervalMinutes) : null;
        settings=next;
    }

    public CardDecision Handle(CardTrigger trigger, TimeSpan now, bool menuOpen)
    {
        bool show;
        switch(trigger)
        {
            case CardTrigger.Explicit:
                show=true;
                break;
            case CardTrigger.PetClick:
                if(!settings.PetClick || menuOpen)return default;
                show=true;
                break;
            case CardTrigger.Completion:
                show=settings.Completion && CanAutomaticallyShow(now,menuOpen);
                break;
            case CardTrigger.Timer:
                if(!settings.Timed || nextTimer is not TimeSpan due || now<due)return default;
                // Skip missed slots; a long suspend/dispatcher interruption refreshes
                // once, but never replays cards on wake or creates a catchup burst.
                nextTimer=now+TimeSpan.FromMinutes(settings.IntervalMinutes);
                show=now-due<=LateTolerance && CanAutomaticallyShow(now,menuOpen);
                break;
            default:
                return default;
        }
        if(show)lastShown=now;
        return new(show,true);
    }

    private bool CanAutomaticallyShow(TimeSpan now,bool menuOpen) =>
        !menuOpen && (lastShown is null || now-lastShown.Value>=Cooldown);
}
