import Foundation
import CryptoKit

struct ReleaseVersion: Comparable, CustomStringConvertible {
    let major:Int, minor:Int, patch:Int
    init?(_ raw:String) {
        let parts=raw.split(separator:".",omittingEmptySubsequences:false)
        guard parts.count==3 else{return nil}
        var values=[Int]()
        for part in parts {
            guard (1...6).contains(part.count),part.utf8.allSatisfy({(48...57).contains($0)}),
                  !(part.count>1 && part.first=="0"),let n=Int(part) else{return nil}
            values.append(n)
        }
        (major,minor,patch)=(values[0],values[1],values[2])
    }
    var description:String {"\(major).\(minor).\(patch)"}
    static func <(a:Self,b:Self)->Bool {(a.major,a.minor,a.patch)<(b.major,b.minor,b.patch)}
}

enum UpdateRelease {
    static let repository="kevin1996x/GPT-Assistant"
    static let endpoint=URL(string:"https://api.github.com/repos/\(repository)/releases/latest")!
    static let web=URL(string:"https://github.com/\(repository)/releases/latest")!
    static let maxMetadataBytes=256*1024
    private struct Response:Decodable {let tag_name:String;let draft:Bool;let prerelease:Bool}
    static func stable(_ data:Data)->ReleaseVersion? {
        guard data.count<=maxMetadataBytes,let response=try? JSONDecoder().decode(Response.self,from:data),
              !response.draft,!response.prerelease,response.tag_name.hasPrefix("v") else{return nil}
        return ReleaseVersion(String(response.tag_name.dropFirst()))
    }
    static func latest(_ data:Data,after current:ReleaseVersion)->ReleaseVersion? {
        guard let version=stable(data),version>current else{return nil}
        return version
    }
}

enum UpdatePlatform:String {
    case mac="macos-arm64",windowsX64="win-x64",windowsArm64="win-arm64"
    func filename(_ version:ReleaseVersion)->String {
        let suffix=self == .mac ? "macOS-arm64":rawValue
        return "GPT-Assistant-\(version)-\(suffix).zip"
    }
}

struct VerifiedUpdateAsset {
    let version:ReleaseVersion
    let build:Int
    let filename:String
    let bytes:Int
    let sha256:String
    var url:URL {URL(string:"https://github.com/\(UpdateRelease.repository)/releases/download/v\(version)/\(filename)")!}
    private func hex<D:Sequence>(_ digest:D)->String where D.Element==UInt8 {digest.map{String(format:"%02x",$0)}.joined()}
    func matches(_ data:Data)->Bool {
        data.count==bytes && hex(SHA256.hash(data:data))==sha256
    }
    // Copy to a caller-owned fresh staging directory; verify the actual copied
    // bytes, not the source pathname. Never expose a mismatching archive.
    func verifiedCopy(from source:URL,into stage:URL) throws -> URL {
        let fm=FileManager.default
        let sa=try source.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        let da=try stage.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard sa.isRegularFile==true,sa.isSymbolicLink != true,sa.fileSize==bytes,
              da.isDirectory==true,da.isSymbolicLink != true,
              stage.standardizedFileURL.path==stage.resolvingSymlinksInPath().standardizedFileURL.path,
              let entries=try? fm.contentsOfDirectory(atPath:stage.path),entries.isEmpty else{throw UpdateError.invalidAsset}
        let target=stage.appendingPathComponent(filename)
        try fm.copyItem(at:source,to:target)
        do {
            let info=try target.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard info.isRegularFile==true,info.isSymbolicLink != true,info.fileSize==bytes else{throw UpdateError.invalidAsset}
            let file=try FileHandle(forReadingFrom:target);defer{try? file.close()}
            var hash=SHA256(),total=0
            while let chunk=try file.read(upToCount:1024*1024),!chunk.isEmpty {
                total+=chunk.count
                guard total<=bytes else{throw UpdateError.invalidAsset}
                hash.update(data:chunk)
            }
            guard total==bytes,hex(hash.finalize())==sha256 else{throw UpdateError.invalidAsset}
            return target
        } catch {try? fm.removeItem(at:target);throw error}
    }
}
enum UpdateError:Error {case invalidAsset,invalidResponse}

enum UpdateManifest {
    // Maintainer-approved RemiMate P-256 public point only. A key received
    // from a release or runtime override is NEVER a trust anchor.
    // SPKI DER SHA-256: 8788fe98dc4a709c91bc705a6895cd3ffc1aee6f0a266e4fdd46dc40b77dd1c5
    static let pinnedKey=Data([0x04,0xd7,0xd2,0x10,0x37,0x9f,0x2b,0xcc,0x98,0xda,0x6e,0xd5,0xfe,0x84,0x95,0x58,0xfa,0x32,0x78,0x1d,0x2a,0x01,0x2d,0x9a,0x0a,0x33,0x24,0x8f,0xc0,0x69,0xce,0xe0,0x03,0x71,0x7f,0x1a,0xa7,0x2f,0x2f,0xa1,0x3a,0xc2,0x57,0x61,0x58,0x19,0xb4,0xf7,0x1a,0xf5,0x4c,0xaf,0x35,0x96,0xf1,0xc8,0x67,0x49,0x1e,0xef,0x4a,0x51,0xfc,0xac,0xcc])
    private struct Entry:Decodable {let platform:String;let filename:String;let bytes:Int;let sha256:String}
    private struct Document:Decodable {
        let schema:Int;let repository:String;let version:String;let build:Int;let assets:[Entry]
    }
    static func verify(_ manifest:Data,signature:Data,key:Data,release:ReleaseVersion,current:ReleaseVersion,
                       currentBuild:Int,platform:UpdatePlatform)->VerifiedUpdateAsset? {
        guard (1...65536).contains(manifest.count),(8...144).contains(signature.count),key.count==65,
              let publicKey=try? P256.Signing.PublicKey(x963Representation:key),
              let proof=try? P256.Signing.ECDSASignature(derRepresentation:signature),
              publicKey.isValidSignature(proof,for:manifest),
              let doc=try? JSONDecoder().decode(Document.self,from:manifest),doc.schema==1,
              doc.repository==UpdateRelease.repository,let version=ReleaseVersion(doc.version),
              version==release,version>current,(1...999_999_999).contains(doc.build),
              platform != .mac || doc.build>currentBuild,
              (1...3).contains(doc.assets.count),Set(doc.assets.map{$0.platform}).count==doc.assets.count else{return nil}
        // Validate every entry, including other platforms, not just our own.
        for a in doc.assets {
            guard let p=UpdatePlatform(rawValue:a.platform),a.filename==p.filename(version),
                  (1...500*1024*1024).contains(a.bytes),a.sha256.utf8.count==64,
                  a.sha256.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}) else{return nil}
        }
        guard let a=doc.assets.first(where:{$0.platform==platform.rawValue}) else{return nil}
        return VerifiedUpdateAsset(version:version,build:doc.build,filename:a.filename,bytes:a.bytes,sha256:a.sha256)
    }
}

enum UpdateCheckPolicy {
    static let enabledKey="update.autoCheck.v1",lastKey="update.lastCheck.v1",installKey="update.autoInstall.v1"
    static func shouldCheck(enabled:Bool,last:TimeInterval,now:TimeInterval)->Bool {
        enabled && now.isFinite && last.isFinite && (last<=0 || now<last || now-last>=86400)
    }
}

// Both manual and opted-in scheduled checks use the fixed endpoint, an
// ephemeral no-cookie session, a 256 KiB cap and no URL redirects. No app data
// or account credentials enter the request.
final class UpdateCheckRequest:NSObject,URLSessionDataDelegate {
    private var body=Data()
    private var validResponse=false
    private var result:((Result<Data,Error>)->Void)?
    private var session:URLSession?
    private var task:URLSessionDataTask?
    func start(_ completion:@escaping(Result<Data,Error>)->Void) {
        result=completion
        let config=URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies=false;config.httpCookieStorage=nil
        config.urlCredentialStorage=nil;config.urlCache=nil
        config.timeoutIntervalForRequest=20;config.timeoutIntervalForResource=30
        let session=URLSession(configuration:config,delegate:self,delegateQueue:.main)
        self.session=session
        var request=URLRequest(url:UpdateRelease.endpoint,cachePolicy:.reloadIgnoringLocalCacheData)
        request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
        request.setValue("GPT-Assistant-Update",forHTTPHeaderField:"User-Agent")
        let t=session.dataTask(with:request);task=t;t.resume()
    }
    func cancel(){task?.cancel()}
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void){completionHandler(nil)}
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping(URLSession.ResponseDisposition)->Void) {
        validResponse=(response as? HTTPURLResponse)?.statusCode==200 && response.url==UpdateRelease.endpoint &&
            response.expectedContentLength<=UpdateRelease.maxMetadataBytes
        completionHandler(validResponse ? .allow:.cancel)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        guard validResponse,body.count+data.count<=UpdateRelease.maxMetadataBytes else{validResponse=false;dataTask.cancel();return}
        body.append(data)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        let done=result;result=nil;self.task=nil;self.session=nil
        session.finishTasksAndInvalidate()
        if let error=error {done?(.failure(error))}
        else if validResponse {done?(.success(body))}
        else {done?(.failure(UpdateError.invalidResponse))}
    }
}

// Authenticated preparation: no release asset request before verification of
// the exact manifest using a preinstalled key. This returns an archive, not a
// running program. The installer worker remains a separate feature boundary.
enum UpdatePreparation {
    typealias Fetch=(URL,Int) async throws -> Data
    typealias Download=(URL,Int,URL) async throws -> URL
    static func prepareOfficial(release:ReleaseVersion,current:ReleaseVersion,currentBuild:Int,
                                platform:UpdatePlatform,stage:URL) async throws -> URL {
        try await prepare(release:release,current:current,currentBuild:currentBuild,platform:platform,key:UpdateManifest.pinnedKey,
                          stage:stage,fetch:SignedUpdateTransport.fetch,download:SignedUpdateTransport.download)
    }
    static func prepare(release:ReleaseVersion,current:ReleaseVersion,currentBuild:Int,
                        platform:UpdatePlatform,key:Data,stage:URL,
                        fetch:Fetch,download:Download) async throws -> URL {
        let fm=FileManager.default
        guard release>current,key.count==65,(try? P256.Signing.PublicKey(x963Representation:key)) != nil,
              stage.standardizedFileURL.path==stage.resolvingSymlinksInPath().standardizedFileURL.path,
              let info=try? stage.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
              info.isDirectory==true,info.isSymbolicLink != true,
              let names=try? fm.contentsOfDirectory(atPath:stage.path),names.isEmpty else{throw UpdateError.invalidAsset}
        try Task.checkCancellation()
        let base=URL(string:"https://github.com/\(UpdateRelease.repository)/releases/download/v\(release)/")!
        let manifest=try await fetch(base.appendingPathComponent("update-manifest.json"),65536)
        try Task.checkCancellation()
        guard (1...65536).contains(manifest.count) else{throw UpdateError.invalidAsset}
        let signature=try await fetch(base.appendingPathComponent("update-manifest.sig"),144)
        try Task.checkCancellation()
        guard let verified=UpdateManifest.verify(manifest,signature:signature,key:key,release:release,current:current,
                                                currentBuild:currentBuild,platform:platform) else{throw UpdateError.invalidAsset}
        let incoming=stage.appendingPathComponent("incoming",isDirectory:true),output=stage.appendingPathComponent("verified",isDirectory:true)
        var success=false,createdInput=false,createdOutput=false
        defer {
            if createdInput {try? fm.removeItem(at:incoming)}
            if createdOutput && !success {try? fm.removeItem(at:output)}
        }
        try fm.createDirectory(at:incoming,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        createdInput=true
        try fm.createDirectory(at:output,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        createdOutput=true
        let raw=try await download(verified.url,verified.bytes,incoming)
        try Task.checkCancellation()
        guard raw.deletingLastPathComponent().standardizedFileURL.path==incoming.standardizedFileURL.path,
              raw.standardizedFileURL.path==raw.resolvingSymlinksInPath().standardizedFileURL.path else{throw UpdateError.invalidAsset}
        let ready=try verified.verifiedCopy(from:raw,into:output)
        try manifest.write(to:output.appendingPathComponent("update-manifest.json"),options:.atomic)
        try signature.write(to:output.appendingPathComponent("update-manifest.sig"),options:.atomic)
        success=true
        return ready
    }
}

// Only the official repository's exact release assets and GitHub's own
// short-lived storage redirects can reach the network; the server does not
// get to supply a new repository, arbitrary host or filename.
enum UpdateAssetURL {
    private static func https(_ url:URL)->Bool {
        url.scheme=="https" && (url.port==nil || url.port==443) &&
        url.user==nil && url.password==nil && url.fragment==nil
    }
    static func allowed(_ url:URL)->Bool {
        let path=url.pathComponents
        guard https(url),url.host=="github.com",url.query==nil,path.count==7,
              path[1]=="kevin1996x",path[2]=="GPT-Assistant",path[3]=="releases",path[4]=="download",
              path[5].hasPrefix("v"),let v=ReleaseVersion(String(path[5].dropFirst())) else{return false}
        let filenames=["update-manifest.json","update-manifest.sig"] +
          [UpdatePlatform.mac,.windowsX64,.windowsArm64].map{$0.filename(v)}
        return filenames.contains(path[6]) &&
            url.absoluteString=="https://github.com/\(UpdateRelease.repository)/releases/download/v\(v)/\(path[6])"
    }
    static func redirect(from original:URL,to target:URL)->Bool {
        allowed(original) && https(target) &&
          ["release-assets.githubusercontent.com","objects.githubusercontent.com","github-releases.githubusercontent.com"].contains(target.host ?? "") &&
          target.path.hasPrefix("/github-production-release-asset")
    }
}

// Bounded streaming transport. No application data is sent; redirects are
// limited to GitHub release storage and all package bytes remain quarantined
// in the incoming directory until independent signed hash verification.
enum SignedUpdateTransport {
    static func fetch(_ url:URL,_ cap:Int) async throws -> Data {
        guard (1...65536).contains(cap) else{throw UpdateError.invalidAsset}
        return try await SignedAssetTransfer(url:url,limit:cap,file:nil).run()
    }
    static func download(_ url:URL,_ bytes:Int,_ incoming:URL) async throws -> URL {
        guard (1...500*1024*1024).contains(bytes) else{throw UpdateError.invalidAsset}
        let output=incoming.appendingPathComponent("payload.tmp")
        let fm=FileManager.default
        guard !fm.fileExists(atPath:output.path),
              fm.createFile(atPath:output.path,contents:nil,attributes:[.posixPermissions:0o600]) else{throw UpdateError.invalidAsset}
        do {
            let file=try FileHandle(forWritingTo:output)
            _=try await SignedAssetTransfer(url:url,limit:bytes,file:file).run()
            return output
        } catch {try? fm.removeItem(at:output);throw error}
    }
}

private final class SignedAssetTransfer:NSObject,URLSessionDataDelegate {
    private let url:URL
    private let limit:Int
    private let file:FileHandle?
    private var body=Data(),count=0
    private var valid=false,failed=false
    private let lock=NSLock()
    private var cancelled=false
    private var task:URLSessionDataTask?
    private var session:URLSession?
    private var continuation:CheckedContinuation<Data,Error>?
    init(url:URL,limit:Int,file:FileHandle?){self.url=url;self.limit=limit;self.file=file}
    func run() async throws -> Data {
        guard UpdateAssetURL.allowed(url) else{try? file?.close();throw UpdateError.invalidAsset}
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation{ continuation in
                self.begin(continuation)
            }
        },onCancel:{self.cancel()})
    }
    private func begin(_ result:CheckedContinuation<Data,Error>) {
        lock.lock()
        guard !cancelled else{lock.unlock();try? file?.close();result.resume(throwing:CancellationError());return}
        continuation=result
        let config=URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies=false;config.httpCookieStorage=nil;config.urlCredentialStorage=nil;config.urlCache=nil
        config.timeoutIntervalForRequest=30;config.timeoutIntervalForResource=file==nil ? 60:600
        let session=URLSession(configuration:config,delegate:self,delegateQueue:nil)
        self.session=session
        var request=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
        request.setValue("GPT-Assistant-Update",forHTTPHeaderField:"User-Agent")
        let task=session.dataTask(with:request);self.task=task
        lock.unlock();task.resume()
    }
    private func cancel() {
        lock.lock();cancelled=true;let task=task
        lock.unlock();task?.cancel()
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping(URLRequest?)->Void) {
        // Only a single redirect from the original asset URL. No redirects
        // from storage onward to another location.
        if response.url==url,let destination=request.url,UpdateAssetURL.redirect(from:url,to:destination) {
            completionHandler(request)
        } else {completionHandler(nil)}
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping(URLSession.ResponseDisposition)->Void) {
        let length=response.expectedContentLength
        valid=(response as? HTTPURLResponse)?.statusCode==200 &&
            response.url.map{$0==url || UpdateAssetURL.redirect(from:url,to:$0)}==true &&
            length<=limit && (file==nil || length<0 || length==limit)
        completionHandler(valid ? .allow:.cancel)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        guard valid,!failed,data.count<=limit-count else{failed=true;dataTask.cancel();return}
        do {
            if let file=file {try file.write(contentsOf:data)} else {body.append(data)}
            count+=data.count
        } catch {failed=true;dataTask.cancel()}
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        var closingError:Error?
        do {try file?.close()}catch {closingError=error}
        lock.lock();let done=continuation,wasCancelled=cancelled
        continuation=nil;self.task=nil;self.session=nil
        lock.unlock();session.finishTasksAndInvalidate()
        guard let done=done else{return}
        if let error=error ?? closingError {done.resume(throwing:error)}
        else if wasCancelled {done.resume(throwing:CancellationError())}
        else if valid && !failed && count>0 && (file==nil || count==limit) {done.resume(returning:body)}
        else {done.resume(throwing:UpdateError.invalidResponse)}
    }
}
