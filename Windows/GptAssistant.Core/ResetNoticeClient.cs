using System.Net;
namespace GptAssistant.Core;

public static class ResetNoticeClient
{
    // Caller must enforce opt-in, scheduler, cancellation, and rate limits.
    public static async Task<ResetNoticeFeed?> FetchAsync(CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeout.CancelAfter(TimeSpan.FromSeconds(20));
        using var handler = new HttpClientHandler { AllowAutoRedirect=false, UseCookies=false, UseDefaultCredentials=false,
            Credentials=null, DefaultProxyCredentials=null, AutomaticDecompression=DecompressionMethods.None };
        using var client = new HttpClient(handler){Timeout=TimeSpan.FromSeconds(20)};
        using var request = new HttpRequestMessage(HttpMethod.Get,ResetNoticeFeed.Endpoint);
        request.Headers.UserAgent.ParseAdd("RemiMate/1.5 (public reset notice)");
        request.Headers.Accept.ParseAdd("application/json");
        cancellationToken.ThrowIfCancellationRequested();
        using var response=await client.SendAsync(request,HttpCompletionOption.ResponseHeadersRead,timeout.Token);
        if(response.StatusCode==HttpStatusCode.TooManyRequests)throw new HttpRequestException(null,null,response.StatusCode);
        if(response.StatusCode!=HttpStatusCode.OK || response.RequestMessage?.RequestUri!=ResetNoticeFeed.Endpoint ||
            response.Content.Headers.ContentLength>ResetNoticeFeed.MaxBytes) return null;
        using var stream=await response.Content.ReadAsStreamAsync(timeout.Token);
        using var data=new MemoryStream();
        var buffer=new byte[8192];
        int n;
        while((n=await stream.ReadAsync(buffer.AsMemory(),timeout.Token))>0){
            if(data.Length+n>ResetNoticeFeed.MaxBytes)return null;
            data.Write(buffer,0,n);
        }
        cancellationToken.ThrowIfCancellationRequested();
        return ResetNoticeFeed.Parse(data.ToArray(),DateTimeOffset.UtcNow);
    }
}
