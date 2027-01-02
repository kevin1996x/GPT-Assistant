import Foundation

private final class OpenAIStatusNoRedirect:NSObject,URLSessionTaskDelegate,Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping @Sendable (URLRequest?)->Void){completionHandler(nil)}
}
struct OpenAIServiceResponse {
    let summary:OpenAIStatusSummary?
    let incidents:OpenAIStatusIncidents?
    let rateLimited:Bool
}
enum OpenAIServiceClient {
    // Only public OpenAI endpoints, no account, authorization header, cookies,
    // IP provider, device information, local logs or session state.
    private struct Result {let data:Data?;let limited:Bool}
    private static func get(_ url:URL,limit:Int) async -> Result {
        let configuration=URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies=false;configuration.httpCookieStorage=nil;configuration.urlCredentialStorage=nil
        configuration.urlCache=nil;configuration.timeoutIntervalForRequest=12;configuration.timeoutIntervalForResource=18
        let session=URLSession(configuration:configuration,delegate:OpenAIStatusNoRedirect(),delegateQueue:nil)
        defer{session.invalidateAndCancel()}
        var request=URLRequest(url:url)
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        request.setValue("RemiMate (public OpenAI service status)",forHTTPHeaderField:"User-Agent")
        do {
            let (bytes,response)=try await session.bytes(for:request)
            guard let http=response as? HTTPURLResponse,http.url==url else{return Result(data:nil,limited:false)}
            if http.statusCode==429 {return Result(data:nil,limited:true)}
            guard http.statusCode==200,http.expectedContentLength<=limit else{return Result(data:nil,limited:false)}
            var data=Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count<limit else{return Result(data:nil,limited:false)}
                data.append(byte)
            }
            return Result(data:data,limited:false)
        } catch {return Result(data:nil,limited:false)}
    }
    static func fetch() async -> OpenAIServiceResponse {
        async let summary=get(OpenAIServiceParser.summaryURL,limit:OpenAIServiceParser.summaryLimit)
        async let incidents=get(OpenAIServiceParser.incidentsURL,limit:OpenAIServiceParser.incidentLimit)
        let (s,i)=await (summary,incidents)
        let now=Date()
        return OpenAIServiceResponse(summary:s.data.flatMap{OpenAIServiceParser.summary($0,now:now)},
            incidents:i.data.flatMap{OpenAIServiceParser.incidents($0,now:now)},rateLimited:s.limited || i.limited)
    }
}
