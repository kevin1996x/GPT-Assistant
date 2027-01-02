import Foundation
import Darwin
import Security
import CryptoKit

extension Limits {
    func nextBoundary(after now:Double)->Double? {
        [primary?.resets_at,secondary?.resets_at].compactMap{$0}.filter{$0.isFinite && $0>now}.min()
    }
    func needsUpdate(at now:Double)->Bool {
        [primary,secondary].contains{$0?.valid(at:now) != true}
    }
    func preservingValid(from old:Limits?,at now:Double)->Limits {
        guard let old=old,plan_type==old.plan_type else{return self}
        func choose(_ new:WindowQuota?,_ previous:WindowQuota?)->WindowQuota? {
            if let new=new,new.valid(at:now){return new}
            if let previous=previous,previous.valid(at:now) {return previous}
            return new ?? previous
        }
        return Limits(limit_id:limit_id,plan_type:plan_type,
                      primary:choose(primary,old.primary),secondary:choose(secondary,old.secondary))
    }
}

// Thread-safe revocation checked before starting and during the bounded RPC.
final class QuotaCancellation: @unchecked Sendable {
    private let lock=NSLock()
    private var stopped=false
    func cancel(){lock.lock();stopped=true;lock.unlock()}
    var cancelled:Bool {lock.lock();defer{lock.unlock()};return stopped}
}

// One bounded, read-only JSON-RPC request through the installed Codex CLI.
// No shell, account file access, task creation, prompts or consumption of reset credits.
enum CodexQuota {
    struct LiveReading {
        let limits:Limits
        let primaryWindowMinutes:Int?
        let resetCredits:Int?
        var plusAccountKey:String?=nil
    }
    private struct Reply:Decodable {
        let id:Int
        let result:Result
        struct Result:Decodable {
            let rateLimits:Bucket?
            let rateLimitsByLimitId:[String:Bucket]?
            let accountId:String?
            let rateLimitResetCredits:Credits?
            struct Credits:Decodable {let availableCount:Int?}
            enum CodingKeys:String,CodingKey {case rateLimits,rateLimitsByLimitId,accountId,rateLimitResetCredits}
            init(from decoder:Decoder)throws {
                let c=try decoder.container(keyedBy:CodingKeys.self)
                rateLimits=try c.decodeIfPresent(Bucket.self,forKey:.rateLimits)
                rateLimitsByLimitId=try c.decodeIfPresent([String:Bucket].self,forKey:.rateLimitsByLimitId)
                accountId=try? c.decode(String.self,forKey:.accountId)
                rateLimitResetCredits=try? c.decode(Credits.self,forKey:.rateLimitResetCredits)
            }
        }
        struct Bucket:Decodable {
            let limitId,planType:String?
            let primary,secondary:Window?
        }
        struct Window:Decodable {
            let usedPercent:Double?
            let windowDurationMins:Int?
            let resetsAt:Double?
            func model(minutes:Int,now:Double)->WindowQuota? {
                guard let value=usedPercent,value.isFinite,value>=0,
                      windowDurationMins==nil || windowDurationMins==minutes else{return nil}
                // Unused windows can have no next deadline until the first use.
                var deadline=resetsAt
                if let t=deadline,t<=now,value==0 {deadline=nil}
                return WindowQuota(used_percent:value,window_minutes:minutes,resets_at:deadline)
            }
        }
    }
    static func parse(_ data:Data,now:Double)->Limits? {parseLive(data,now:now)?.limits}
    static func parseLive(_ data:Data,now:Double,plusAccountSalt:Data?=nil)->LiveReading? {
        guard let reply=try? JSONDecoder().decode(Reply.self,from:data),reply.id==2,
              let b=reply.result.rateLimitsByLimitId?["codex"] ?? reply.result.rateLimits,
              b.limitId==nil || b.limitId=="codex" else{return nil}
        let a=b.primary?.model(minutes:300,now:now),w=b.secondary?.model(minutes:10080,now:now)
        guard a?.valid(at:now)==true || w?.valid(at:now)==true else{return nil}
        let limits=Limits(limit_id:"codex",plan_type:b.planType,primary:a,secondary:w)
        // Only the official availableCount is authoritative; credit detail
        // arrays may be absent or capped. Never store/return the account ID.
        let account=reply.result.accountId?.trimmingCharacters(in:.whitespacesAndNewlines)
        let recognized=["free","go","plus","pro","team","business","enterprise","edu"].contains(b.planType?.lowercased() ?? "")
        let identified=account.map{!$0.isEmpty && $0.utf8.count<=256}==true
        let credits=reply.result.rateLimitResetCredits?.availableCount.flatMap{(0...1_000_000).contains($0) ? $0:nil}
        return LiveReading(limits:limits,primaryWindowMinutes:b.primary?.windowDurationMins,
                           resetCredits:identified && recognized ? credits:nil,
                           plusAccountKey: b.planType?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()=="plus" ? PlusAccountIdentity.key(account:account,salt:plusAccountSalt):nil)
    }
    // Pin the signing team observed on the installed OpenAI-signed host and
    // embedded CLI, not a mutable Info.plist or arbitrary executable on PATH.
    // Apple anchor validation fails closed if the signer changes.
    private static func signed(_ url:URL,identifier:String)->Bool {
        var code:SecStaticCode?,requirement:SecRequirement?
        let rule="anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\" and identifier \""+identifier+"\""
        guard SecStaticCodeCreateWithPath(url as CFURL,SecCSFlags(),&code)==errSecSuccess,
              SecRequirementCreateWithString(rule as CFString,SecCSFlags(),&requirement)==errSecSuccess,
              let code=code,let requirement=requirement else{return false}
        return SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate),requirement)==errSecSuccess
    }
    private static func trustedExecutable()->URL? {
        let host=URL(fileURLWithPath:"/Applications/ChatGPT.app",isDirectory:true)
        let bundle=host.appendingPathComponent("Contents/Resources/codex-cli/CodexCLI.app",isDirectory:true)
        let binary=bundle.appendingPathComponent("Contents/MacOS/codex")
        guard [host,bundle,binary].allSatisfy({$0.resolvingSymlinksInPath().path==$0.path}),
              FileManager.default.isExecutableFile(atPath:binary.path),
              signed(host,identifier:"com.openai.codex"),signed(bundle,identifier:"codex"),
              signed(binary,identifier:"codex") else{return nil}
        return binary
    }
    static func read(cancellation:QuotaCancellation=QuotaCancellation(),plusAccountSalt:Data?=nil)->LiveReading? {
        guard !cancellation.cancelled,let executable=trustedExecutable(),!cancellation.cancelled else{return nil}
        let process=Process(),input=Pipe(),output=Pipe()
        process.executableURL=executable
        process.currentDirectoryURL=URL(fileURLWithPath:"/")
        process.arguments=["app-server","--listen","stdio://"]
        process.standardInput=input;process.standardOutput=output;process.standardError=FileHandle.nullDevice
        let writer=input.fileHandleForWriting,reader=output.fileHandleForReading
        let exited=DispatchSemaphore(value:0)
        process.terminationHandler={_ in exited.signal()}
        guard !cancellation.cancelled else{return nil}
        do {try process.run()} catch {return nil}
        defer {
            try? writer.close()
            if exited.wait(timeout:.now()+0.4) == .timedOut && process.isRunning {
                process.terminate()
                if exited.wait(timeout:.now()+0.6) == .timedOut && process.isRunning {
                    kill(process.processIdentifier,SIGKILL)
                }
            }
            try? reader.close()
        }
        _=fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
        func send(_ text:String)throws {try writer.write(contentsOf:Data((text+"\n").utf8))}
        do {
            try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"remielle_usage","title":"RemielleUsage","version":"1.1.0"}}}"#)
            var data=Data(),initialized=false,total=0
            var fd=pollfd(fd:reader.fileDescriptor,events:Int16(POLLIN),revents:0)
            let deadline=ProcessInfo.processInfo.systemUptime+8
            while !cancellation.cancelled && ProcessInfo.processInfo.systemUptime<deadline && total<1048576 {
                let ready=poll(&fd,1,150)
                if ready==0 {continue}
                guard ready>0,fd.revents & Int16(POLLIN) != 0 else{return nil}
                let block=reader.availableData
                guard !block.isEmpty,block.count<=1048576-total,!cancellation.cancelled else{return nil}
                data.append(block);total+=block.count
                while let newline=data.firstIndex(of:10){
                    let line=data[..<newline];data.removeSubrange(...newline)
                    guard let object=try? JSONSerialization.jsonObject(with:line) as? [String:Any],
                          let id=object["id"] as? Int,object["method"]==nil else{continue}
                    if object["error"] != nil {return nil}
                    if id==1 && !initialized {
                        initialized=true
                        try send(#"{"method":"initialized"}"#)
                        try send(#"{"id":2,"method":"account/rateLimits/read","params":{}}"#)
                    } else if id==2 && initialized {
                        return parseLive(line,now:Date().timeIntervalSince1970,plusAccountSalt:plusAccountSalt)
                    }
                }
            }
        } catch {return nil}
        return nil
    }
}

/// Derive a per-installation secret-keyed account pseudonym from the already
/// authorized official response. Never return or persist the raw account ID.
enum PlusAccountIdentity {
    static func salt(_ preferences:UserDefaults)->Data? {
        let name="stats.plus.identitySalt.v2"
        if let stored=preferences.object(forKey:name) {
            guard let data=stored as? Data,data.count==32 else{return nil}
            return data
        }
        var bytes=[UInt8](repeating:0,count:32)
        let result=bytes.withUnsafeMutableBytes {SecRandomCopyBytes(kSecRandomDefault,$0.count,$0.baseAddress!)}
        guard result==errSecSuccess else{return nil}
        let salt=Data(bytes);preferences.set(salt,forKey:name)
        return salt
    }
    static func key(account:String?,salt:Data?)->String? {
        guard let account=account?.trimmingCharacters(in:.whitespacesAndNewlines),!account.isEmpty,
            account.utf8.count<=256,let salt,salt.count==32 else{return nil}
        let code=HMAC<SHA256>.authenticationCode(for:Data(("RemiMate.plus.v2|"+account).utf8),using:SymmetricKey(data:salt))
        return code.map{String(format:"%02x",$0)}.joined()
    }
}

// Reset credits are transient current-query observations, never persisted.
// A new request, failure, revoke or expiry makes the value unknown.
struct ResetCreditObservation {
    private var count:Int?
    private var observedAt:Double?
    mutating func clear(){count=nil;observedAt=nil}
    mutating func accept(_ value:Int?,at now:Double){
        guard let value=value,(0...1_000_000).contains(value),now.isFinite else{clear();return}
        count=value;observedAt=now
    }
    func current(now:Double,authorized:Bool)->Int? {
        guard authorized,let time=observedAt,now.isFinite,now>=time,now-time<=60 else{return nil}
        return count
    }
}

// There is a single alarm for both windows, independent of the 5-second UI timer.
struct QuotaSchedule {
    enum Action:Equatable { case query, wake(Double), idle }
    private(set) var busy=false
    private(set) var failures=0
    private var retryAt=0.0
    private var started = -Double.infinity
    private var pendingRefresh=false
    private var activeRefresh=false
    private static let eventInterval:Double=60
    // Requests from task completions / periodic display are independent of
    // quota window validity. An in-flight query may have already sampled;
    // coalesce concurrent events into one throttled follow-up, never overlap.
    mutating func requestRefresh(){pendingRefresh=true}
    mutating func decide(_ sample:Sample?,at now:Double,manual:Bool=false)->Action {
        if busy {return .idle}
        let q=sample?.quota
        var wake=q?.nextBoundary(after:now)
        let missing=q?.needsUpdate(at:now) ?? true
        let aged=manual && now-(sample?.stamp ?? 0)>=60
        let newBoundary=[q?.primary?.resets_at,q?.secondary?.resets_at].compactMap{$0}.contains{$0>started && $0<=now}
        let eventDeadline=max(retryAt,started+Self.eventInterval)
        let ordinaryDue=missing || aged
        let ordinaryReady=ordinaryDue && (newBoundary || now>=retryAt || (manual && now-started>=15))
        if ordinaryReady || (pendingRefresh && now>=eventDeadline) {
            started=now;busy=true;activeRefresh=pendingRefresh;pendingRefresh=false
            return .query
        }
        if ordinaryDue || pendingRefresh {
            if missing {wake=min(wake ?? .infinity,retryAt)}
            if pendingRefresh {wake=min(wake ?? .infinity,eventDeadline)}
        } else {failures=0;retryAt=0}
        if let t=wake {return .wake(t)}
        return .idle
    }
    mutating func finish(success:Bool,at now:Double) {
        guard busy else{return}
        busy=false
        let retryEvent=activeRefresh && !success
        activeRefresh=false
        if success {failures=0;retryAt=0;return}
        if retryEvent {pendingRefresh=true}
        let delays:[Double]=[3,15,60,300,900]
        retryAt=now+delays[min(failures,delays.count-1)]
        failures=min(failures+1,delays.count)
    }
}
