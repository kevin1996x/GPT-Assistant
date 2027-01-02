using GptAssistant.Core;
internal static class ManualNoticeConsentFixtures
{
    public static void Run(Action<bool,string> check)
    {
        int asks=0,saves=0;
        bool AskYes(){asks++;return true;}bool AskNo(){asks++;return false;}
        bool Save(){saves++;return true;}bool FailSave(){saves++;return false;}
        check(!ResetNoticeManualConsent.Ensure(false,0,AskNo,Save)&&asks==1&&saves==0,"denied first query has no grant/save");
        check(!ResetNoticeManualConsent.Ensure(false,0,AskYes,FailSave)&&asks==2&&saves==1,"grant write failure stays unauthorized");
        check(ResetNoticeManualConsent.Ensure(false,0,AskYes,Save)&&asks==3&&saves==2,"first explicit confirmed durable grant");
        check(ResetNoticeManualConsent.Ensure(true,ResetNoticeManualConsent.Version,AskNo,FailSave)&&asks==3&&saves==2,"stored consent no repeat prompt or save");
        check(!ResetNoticeManualConsent.Ensure(true,ResetNoticeManualConsent.Version+1,AskNo,Save)&&asks==4&&saves==2,"changed scope version requires reconfirmation");
        check(!ResetNoticeManualConsent.Allowed(true,false,0,true,true),"background reminder permission does not grant manual query");
        check(ResetNoticeManualConsent.Allowed(true,true,ResetNoticeManualConsent.Version,false,true),"independent manual permission allows explicit window access");
        check(!ResetNoticeManualConsent.Allowed(true,true,ResetNoticeManualConsent.Version,false,false),"closed window prevents manual request");
        check(!ResetNoticeManualConsent.Allowed(false,true,ResetNoticeManualConsent.Version,false,true),"manual grant never enables background");
        check(ResetNoticeManualConsent.Allowed(false,false,0,true,false),"previous independent background remains authorized");
        check(!ResetNoticeManualConsent.Allowed(true,false,0,false,true),"revocation rejects late manual result");
        var now=DateTimeOffset.Parse("2027-01-02T12:00:00Z");
        var cooling=ResetNoticeManualConsent.MergeCooldown(now,4,now.AddMinutes(-30),0);
        check(cooling.Attempt==now&&cooling.Failures==4&&!ResetNoticePollPolicy.CanStart(cooling.Attempt,cooling.Failures,now.AddMinutes(6),true),"close/reopen with stale on-disk cache cannot bypass local failure backoff");
        check(ResetNoticeManualConsent.MergeCooldown(null,0,now,2)==(now,2),"restore durable cooldown on restart");
        check(!PrivacyPreferenceWrite.Apply(false,true)&&PrivacyPreferenceWrite.Apply(false,false)&&PrivacyPreferenceWrite.Apply(true,true),"persistence failure blocks enabling but always honors immediate disable");
        using var cancellation=new CancellationTokenSource();cancellation.Cancel();bool cancelled=false;
        try{_=ResetNoticeClient.FetchAsync(cancellation.Token).GetAwaiter().GetResult();}catch(OperationCanceledException){cancelled=true;}
        check(cancelled,"cancelled before HTTP client never starts network");

    }
}
