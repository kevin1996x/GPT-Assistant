namespace GptAssistant.Core;

// The version is tied to the fixed public NextReset endpoint, disclosed IP
// visibility and no-account scope. A future material source/scope change
// must increment it; older or malformed grants then fail closed.
public static class ResetNoticeManualConsent
{
    public const int Version=1;
    public static bool Granted(bool consent,int version)=>consent&&version==Version;
    public static bool Ensure(bool consent,int version,Func<bool> confirm,Func<bool> persist)
    {
        if(Granted(consent,version))return true;
        try{return confirm()&&persist();}catch{return false;}
    }
    public static bool Allowed(bool manual,bool consent,int version,bool background,bool windowOpen)=>
        manual?windowOpen&&Granted(consent,version):background;
    public static (DateTimeOffset? Attempt,int Failures) MergeCooldown(DateTimeOffset? memory,int memoryFailures,DateTimeOffset? saved,int savedFailures)
    {
        if(memory is {} m&&(saved is null||m>saved.Value))return (memory,Math.Clamp(memoryFailures,0,4));
        if(memory==saved)return (saved,Math.Clamp(Math.Max(memoryFailures,savedFailures),0,4));
        return (saved,Math.Clamp(savedFailures,0,4));
    }
}

// Security-sensitive opt-outs take effect immediately even when local
// persistence fails. A failed write must never grant a new permission.
public static class PrivacyPreferenceWrite
{
    public static bool Apply(bool persisted,bool requestedEnabled)=>persisted||!requestedEnabled;
}
