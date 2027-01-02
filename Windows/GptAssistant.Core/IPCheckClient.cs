using System.Diagnostics;
using System.Net;
namespace GptAssistant.Core;

public enum IPCheckFailure { ConsentRequired, Busy, Throttled, ServiceUnavailable, InvalidResponse, Cancelled }
public sealed class IPCheckException(IPCheckFailure failure):Exception(failure.ToString())
{
    public IPCheckFailure Failure {get;}=failure;
}

/// Scope to the application lifetime. Invoke on confirmed click only.
public sealed class IPCheckClient
{
    readonly SemaphoreSlim guard=new(1,1);
    long nextAttempt;
    public async Task<IPCheckResult> CheckAsync(bool userConfirmed,CancellationToken cancellationToken)
    {
        if(!userConfirmed)throw new IPCheckException(IPCheckFailure.ConsentRequired);
        if(cancellationToken.IsCancellationRequested)throw new IPCheckException(IPCheckFailure.Cancelled);
        if(!guard.Wait(0))throw new IPCheckException(IPCheckFailure.Busy);
        try
        {
            long now=Stopwatch.GetTimestamp();
            if(now<nextAttempt)throw new IPCheckException(IPCheckFailure.Throttled);
            nextAttempt=now+30*Stopwatch.Frequency;
            using var timeout=CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeout.CancelAfter(TimeSpan.FromSeconds(15));
            using var handler=new HttpClientHandler {
                AllowAutoRedirect=false,UseCookies=false,UseDefaultCredentials=false,Credentials=null,
                DefaultProxyCredentials=null,AutomaticDecompression=DecompressionMethods.None
            };
            using var client=new HttpClient(handler){Timeout=TimeSpan.FromSeconds(15)};
            using var request=new HttpRequestMessage(HttpMethod.Get,IPCheckParser.Endpoint);
            request.Headers.UserAgent.ParseAdd("RemiMate/1.5 (manual IP check)");
            request.Headers.Accept.ParseAdd("application/json");
            using var response=await client.SendAsync(request,HttpCompletionOption.ResponseHeadersRead,timeout.Token);
            if(response.RequestMessage?.RequestUri!=IPCheckParser.Endpoint)throw new IPCheckException(IPCheckFailure.InvalidResponse);
            if(response.StatusCode==HttpStatusCode.TooManyRequests)
            {
                var retry=response.Headers.RetryAfter;
                var raw=retry?.Delta?.TotalSeconds ?? (retry?.Date-DateTimeOffset.UtcNow)?.TotalSeconds ?? 86400;
                var seconds=Math.Clamp(raw,60d,86400d);
                nextAttempt=Stopwatch.GetTimestamp()+(long)(seconds*Stopwatch.Frequency);
                throw new IPCheckException(IPCheckFailure.Throttled);
            }
            if(response.StatusCode!=HttpStatusCode.OK || response.Content.Headers.ContentLength>IPCheckParser.Limit)
                throw new IPCheckException(IPCheckFailure.ServiceUnavailable);
            using var stream=await response.Content.ReadAsStreamAsync(timeout.Token);
            using var buffer=new MemoryStream();
            var chunk=new byte[4096];int n;
            while((n=await stream.ReadAsync(chunk.AsMemory(),timeout.Token))>0)
            {
                if(buffer.Length+n>IPCheckParser.Limit)throw new IPCheckException(IPCheckFailure.InvalidResponse);
                buffer.Write(chunk,0,n);
            }
            cancellationToken.ThrowIfCancellationRequested();
            var result=IPCheckParser.Parse(buffer.ToArray());
            if(result==null || !IPPublicAddress.IsPublic(result.Address))throw new IPCheckException(IPCheckFailure.InvalidResponse);
            return result;
        }
        catch(IPCheckException){throw;}
        catch(OperationCanceledException){throw new IPCheckException(cancellationToken.IsCancellationRequested?IPCheckFailure.Cancelled:IPCheckFailure.ServiceUnavailable);}
        catch(HttpRequestException){throw new IPCheckException(IPCheckFailure.ServiceUnavailable);}
        catch(IOException){throw new IPCheckException(IPCheckFailure.ServiceUnavailable);}
        finally{guard.Release();}
    }
}
