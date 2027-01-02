using System;
using System.Threading;
using System.Threading.Tasks;
using GptAssistant.Core;

namespace GptAssistant.Windows;

internal sealed partial class AppController
{
    private readonly PlusWindowUsageStore _windowUsage=new();
    private CancellationTokenSource? _plusWindowRead;
    private string? _windowAccountKey;
    private DateTimeOffset? _windowCheckedAt;
    private bool PlusWindowEnabled=>_settings.EffectiveStatistics.PlusWindowUsage;
    private bool PlusWindowVisible=>_snapshot is {Live:true} live&&PlusObservationAccess.Visible(
        PlusWindowEnabled,live.Limits.PlanType,_windowAccountKey,_windowCheckedAt,DateTimeOffset.Now);
    private PlusWindowUsageSummary? ReadPlusWindowSummary(int days)=>PlusWindowVisible?
        _windowUsage.Summary(days,DateTimeOffset.Now,true,_windowAccountKey):null;
    private void CancelPlusWindow()
    {
        var pending=_plusWindowRead;_plusWindowRead=null;pending?.Cancel();
        _windowUsage.Cancel();_windowAccountKey=null;_windowCheckedAt=null;_historyWindow?.RefreshAccountDetails();
    }
    private void ClearPlusWindow()
    {
        if(!Confirm("清除本机 Plus 触底前 Token 记录？不可恢复，不影响账号额度或其他统计。"))return;
        CancelPlusWindow();if(!_windowUsage.Clear())Notify("未能清除本机触底前 Token 记录");
    }
    private async void ObservePlusWindow(QuotaLimits limits,DateTimeOffset now)
    {
        if(!PlusObservationAccess.Visible(PlusWindowEnabled,limits.PlanType,limits.AccountFingerprint,now,now)||
            limits.Primary is not {WindowDurationVerified:true} primary)
        {CancelPlusWindow();return;}
        var fingerprint=limits.AccountFingerprint!;
        if(_windowAccountKey!=null&&_windowAccountKey!=fingerprint)CancelPlusWindow();
        _windowAccountKey=fingerprint;_windowCheckedAt=now;
        var capture=_windowUsage.Observe(true,limits.PlanType,fingerprint,primary.WindowMinutes,primary.UsedPercent,primary.ResetsAt,now);
        if(capture is null)return;
        if(_plusWindowRead!=null){_plusWindowRead.Cancel();_plusWindowRead=null;}
        var read=new CancellationTokenSource();_plusWindowRead=read;
        try
        {
            // A range begins at the actual locally observed in-window sample,
            // never at an earlier unauthorised interval. The strict parser
            // may inspect a bounded prefix only to establish a known baseline.
            var usage=ApprovedLocalSessionRoot(_root)?
                await Task.Run(()=>TokenAccounting.Read(_root,now,read.Token).ForRange(capture.From,capture.To),read.Token):
                new AccountedUsage(null,null,null,null,null,true);
            if(_disposed||read.IsCancellationRequested||!ReferenceEquals(_plusWindowRead,read)||!PlusWindowVisible||_windowAccountKey!=fingerprint)return;
            _windowUsage.SaveCompleted(capture,usage);
            _historyWindow?.RefreshAccountDetails();
        }
        catch(OperationCanceledException){}
        catch(Exception){if(!_disposed&&ReferenceEquals(_plusWindowRead,read))_windowUsage.Cancel();}
        finally
        {
            if(ReferenceEquals(_plusWindowRead,read)){_plusWindowRead=null;if(read.IsCancellationRequested||!PlusWindowVisible)_windowUsage.Cancel();}
            read.Dispose();
        }
    }
    private TokenDetailWindow? _detailWindow;
    private CancellationTokenSource? _detailsRead;
    private DateTimeOffset _detailsReadAt;
    private bool DetailsEnabled=>_settings.EffectiveStatistics.TokenDetails;
    private void OpenTokenDetails()
    {
        if(_disposed||!DetailsEnabled)return;
        if(_detailWindow is {} existing){RaiseExistingPanel(existing);return;}
        var window=new TokenDetailWindow(_settings.Theme,_settings.Profile,()=>RefreshOpenTokenDetails(DateTimeOffset.Now,true));
        _detailWindow=window;
        window.Closed+=(_,_)=>{
            if(!ReferenceEquals(_detailWindow,window))return;
            _detailWindow=null;var read=_detailsRead;_detailsRead=null;read?.Cancel();
        };
        window.Show();RefreshOpenTokenDetails(DateTimeOffset.Now,true);
    }
    private void CloseTokenDetails()
    {
        var read=_detailsRead;_detailsRead=null;read?.Cancel();_detailsReadAt=default;
        var window=_detailWindow;_detailWindow=null;window?.Close();
    }
    private async void RefreshOpenTokenDetails(DateTimeOffset now,bool manual=false)
    {
        if(_disposed||!DetailsEnabled||_detailWindow is not {} window||_detailsRead!=null||
            !manual&&now>=_detailsReadAt&&now-_detailsReadAt<TimeSpan.FromSeconds(30))return;
        _detailsReadAt=now;var read=new CancellationTokenSource();_detailsRead=read;window.SetLoading(true);
        try
        {
            TokenAccounting? book=ApprovedLocalSessionRoot(_root)?
                await Task.Run(()=>TokenAccounting.ReadDetails(_root,now,true,read.Token),read.Token):null;
            if(!_disposed&&!read.IsCancellationRequested&&ReferenceEquals(_detailsRead,read)&&ReferenceEquals(_detailWindow,window)&&DetailsEnabled)
                window.Update(book,now);
            else book?.ClearTitles();
        }
        catch(OperationCanceledException){}
        catch(Exception){if(!_disposed&&ReferenceEquals(_detailWindow,window))window.Update(null,now);}
        finally{if(ReferenceEquals(_detailsRead,read))_detailsRead=null;read.Dispose();}
    }
}
