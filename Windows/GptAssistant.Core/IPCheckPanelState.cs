namespace GptAssistant.Core;

public enum IPPanelPhase { Idle, Checking, Ready, Failed }

/// UI-thread confined, no network, no preferences, no logging. Own one per application.
/// Close first, then cancel the UI's task. Never publish or retain a stale completion.
public sealed class IPCheckPanelState
{
    Guid? active;
    public bool IsOpen { get; private set; }
    public IPPanelPhase Phase { get; private set; }
    public IPCheckResult? Result { get; private set; }
    public bool IsRevealed { get; private set; }
    public string? DisplayAddress => IsRevealed ? Result?.Address : Result?.MaskedAddress;

    public void Open()
    {
        if (IsOpen) return;
        IsOpen = true;
        Reset();
    }

    public void Close()
    {
        IsOpen = false;
        Reset();
    }

    void Reset()
    {
        active = null;
        Result = null;
        IsRevealed = false;
        Phase = IPPanelPhase.Idle;
    }

    /// Only invoked after this click's explicit, affirmative IPQuery consent.
    public Guid? Begin(bool userConfirmed)
    {
        if (!IsOpen || !userConfirmed || active.HasValue) return null;
        Reset();
        Phase = IPPanelPhase.Checking;
        active = Guid.NewGuid();
        return active;
    }

    public bool Complete(Guid ticket, IPCheckResult result)
    {
        if (!IsOpen || active != ticket) return false;
        active = null;
        Result = result;
        IsRevealed = false;
        Phase = IPPanelPhase.Ready;
        return true;
    }

    public bool Fail(Guid ticket)
    {
        if (!IsOpen || active != ticket) return false;
        Reset();
        Phase = IPPanelPhase.Failed;
        return true;
    }

    public void ToggleReveal()
    {
        if (IsOpen && Result != null) IsRevealed = !IsRevealed;
    }

    /// Only call from Copy button after explaining that the OS clipboard may persist.
    public string? AddressForCopy(bool userConfirmed) => IsOpen && userConfirmed ? Result?.Address : null;
}
