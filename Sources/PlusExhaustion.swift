import Foundation
import Darwin

/// Counts locally observed Plus 5-hour exhaustion windows, never account-wide usage.
/// A nil daily count means no valid live observation, not zero exhaustion.
struct PlusExhaustionDay { let date:Date; let count:Int? }
struct PlusExhaustionSummary {
    let days:[PlusExhaustionDay]
    var requestedDays:Int {days.count}
    var observedDays:Int {days.compactMap(\.count).count}
    var knownTotal:Int? { observedDays==0 ? nil:days.compactMap(\.count).reduce(0,+) }
    var observedDailyAverage:Double? {knownTotal.map{Double($0)/Double(observedDays)}}
}

/// Only a recent authorized official Plus reading for a verified local account
/// may expose its history. This value never persists the original account ID.
struct PlusAccountObservation {
    private var key:String?
    private var stamp:Double?
    static func validKey(_ key:String?)->Bool {
        guard let key else{return false}
        return key.utf8.count==64 && key.unicodeScalars.allSatisfy{"0123456789abcdef".unicodeScalars.contains($0)}
    }
    mutating func accept(plan:String?,accountKey:String?,at now:Double){
        guard plan?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()=="plus",
              Self.validKey(accountKey),now.isFinite else{clear();return}
        key=accountKey;stamp=now
    }
    mutating func clear(){key=nil;stamp=nil}
    func current(now:Double,authorized:Bool)->String? {
        guard authorized,let stamp,now.isFinite,now>=stamp,now-stamp<=300 else{return nil}
        return key
    }
}

final class PlusExhaustionStore {
    private struct Window:Codable {
        let reset:Double;let day:Int;let usage:PlusWindowSample?
        init(reset:Double,day:Int,usage:PlusWindowSample?=nil){self.reset=reset;self.day=day;self.usage=usage}
    }
    private struct State:Codable {
        var version=2
        var accountKey:String?=nil
        var lastObserved:Double?=nil
        var observedDays:[Int]=[]
        var windows:[Window]=[]
    }
    private static let period:Double=5*3600, jitter:Double=120, retainedDays=90
    private static let maximumBytes=65536, maximumWindows=512
    private let file:URL, fixedTimeZone:TimeZone?
    private let usageOnly:Bool
    private var byteLimit:Int {usageOnly ? 262144:Self.maximumBytes}
    private var calendar:Calendar {var c=Calendar(identifier:.gregorian);c.timeZone=fixedTimeZone ?? .autoupdatingCurrent;return c}
    private let lock=NSLock()
    init(fileURL:URL?=nil,calendar:Calendar?=nil,usageOnly:Bool=false) {
        self.usageOnly=usageOnly
        let path=(fileURL ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first!.appendingPathComponent("GPT Assistant",isDirectory:true).appendingPathComponent(usageOnly ? "plus-window-usage-v1.json":"plus-exhaustion-v1.json")).standardizedFileURL.path
        // macOS Foundation canonicalizes /private/var and /private/tmp to their
        // system aliases; traverse their explicit OS-owned directory instead.
        file=URL(fileURLWithPath:path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private"+path:path)
        fixedTimeZone=calendar?.timeZone
    }
    private func valid(_ epoch:Double)->Bool { epoch.isFinite && epoch>=0 && epoch<4_102_444_800 }
    private func dayKey(_ date:Date)->Int {
        let parts=calendar.dateComponents([.year,.month,.day],from:date)
        return (parts.year ?? 0)*10000+(parts.month ?? 0)*100+(parts.day ?? 0)
    }
    private func date(_ key:Int)->Date? {
        guard (19700101...20991231).contains(key),let value=calendar.date(from:DateComponents(year:key/10000,month:key/100%100,day:key%100)),dayKey(value)==key else{return nil};return value
    }
    private func cutoff(_ now:Double)->Int {
        let today=calendar.startOfDay(for:Date(timeIntervalSince1970:now))
        return dayKey(calendar.date(byAdding:.day,value:1-Self.retainedDays,to:today)!)
    }
    // Do not follow aliases or symlinks into unrelated directories. New files are
    // private, atomically replaced, and never share an inode with another file.
    private func safeDirectories(_ url:URL,create:Bool)->Bool {
        guard url.isFileURL else{return false}
        if url.path=="/" {return true}
        guard safeDirectories(url.deletingLastPathComponent(),create:create) else{return false}
        var st=stat()
        if lstat(url.path,&st)==0 {return st.st_mode&S_IFMT==S_IFDIR}
        guard errno==ENOENT else{return false}
        if !create {return true}
        do {try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);return true}catch{return false}
    }
    private func fileStatus(allowOversized:Bool=false)->Int {
        var st=stat()
        guard lstat(file.path,&st)==0 else{return errno==ENOENT ? 0:-1}
        guard st.st_mode&S_IFMT==S_IFREG,st.st_uid==geteuid(),st.st_nlink==1,(st.st_mode&0o077)==0,(allowOversized || st.st_size<=byteLimit) else{return -1}
        return 1
    }
    private func load()->State? {
        guard safeDirectories(file.deletingLastPathComponent(),create:false) else{return nil}
        let status=fileStatus();if status==0{return State()};guard status==1 else{return nil}
        let fd=Darwin.open(file.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else{return nil};defer{Darwin.close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_mode&S_IFMT==S_IFREG,info.st_uid==geteuid(),info.st_nlink==1,(info.st_mode&0o077)==0,info.st_size<=byteLimit else{return nil}
        var bytes=[UInt8](repeating:0,count:byteLimit+1)
        var length=0
        while length<bytes.count {
            let n=bytes.withUnsafeMutableBytes{Darwin.read(fd,$0.baseAddress!.advanced(by:length),$0.count-length)}
            if n<0{return nil};if n==0{break};length+=n
        }
        guard length<=byteLimit,let state=try? JSONDecoder().decode(State.self,from:Data(bytes.prefix(length))),(state.version==1 && state.accountKey==nil || state.version==2 && (PlusAccountObservation.validKey(state.accountKey) || (state.accountKey==nil && state.lastObserved==nil && state.windows.isEmpty && state.observedDays.isEmpty))),
              state.lastObserved.map(valid) ?? (state.observedDays.isEmpty && state.windows.isEmpty),state.observedDays.count<=Self.retainedDays+1,
              Set(state.observedDays).count==state.observedDays.count,state.observedDays.allSatisfy({date($0) != nil}),state.windows.count<=Self.maximumWindows else{return nil}
        var previous:Double?
        for window in state.windows {
            guard valid(window.reset),state.observedDays.contains(window.day),previous.map({window.reset-$0>=(usageOnly ? Self.jitter:Self.period-Self.jitter)}) ?? true,
                  usageOnly == (window.usage != nil) else{return nil}
            if let usage=window.usage,!(validUsage(usage) && usage.account==state.accountKey && usage.resetAt==window.reset && dayKey(Date(timeIntervalSince1970:usage.exhaustedAt))==window.day){return nil}
            previous=window.reset
        }
        return state
    }
    private func save(_ state:State)->Bool {
        let dir=file.deletingLastPathComponent()
        guard safeDirectories(dir,create:true),fileStatus()>=0,let data=try? JSONEncoder().encode(state),data.count<=byteLimit else{return false}
        let temp=dir.appendingPathComponent(".plus-"+UUID().uuidString)
        let fd=Darwin.open(temp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,mode_t(0o600))
        guard fd>=0 else{return false}
        defer{Darwin.close(fd);try? FileManager.default.removeItem(at:temp)}
        var written=0
        while written<data.count {
            let amount=data.withUnsafeBytes{Darwin.write(fd,$0.baseAddress!.advanced(by:written),$0.count-written)}
            guard amount>0 else{return false};written+=amount
        }
        guard fsync(fd)==0,fileStatus()>=0,safeDirectories(dir,create:false) else{return false}
        return Darwin.rename(temp.path,file.path)==0
    }
    /// Accept only the trusted live quota query's actual current Plus 5h sample.
    /// Without an authoritative local pseudonym, no history is recorded.
    /// v1/unbound and a changed account cannot inherit another epoch's observations.
    @discardableResult func observe(plan:String?,windowMinutes:Int?,usedPercent:Double?,resetAt:Double?,now:Double,live:Bool,authorized:Bool,accountKey:String?)->Bool {
        guard !usageOnly,authorized,live,PlusAccountObservation.validKey(accountKey),plan?.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()=="plus",windowMinutes==300,
              let used=usedPercent,used.isFinite,used>=0,let reset=resetAt,valid(now),valid(reset),reset>now,reset-now<=Self.period+Self.jitter else{return false}
        lock.lock();defer{lock.unlock()}
        guard var state=load() else{return false}
        if state.version != 2 || state.accountKey != accountKey {state=State(accountKey:accountKey)}
        guard state.lastObserved.map({now>=$0}) ?? true else{return false}
        let day=dayKey(Date(timeIntervalSince1970:now)),cut=cutoff(now)
        state.observedDays.removeAll{$0<cut};state.windows.removeAll{$0.day<cut}
        state.lastObserved=now
        if !state.observedDays.contains(day) {state.observedDays.append(day)}
        let last=state.windows.last?.reset
        let exhausted=used>=100 && (last.map{now>=$0 && reset-$0>=Self.period-Self.jitter} ?? true)
        if exhausted {state.windows.append(Window(reset:reset,day:day))}
        guard state.observedDays.count<=Self.retainedDays+1,state.windows.count<=Self.maximumWindows,save(state) else{return false}
        return exhausted
    }
    func summary(days:Int,now:Double,authorized:Bool,accountKey:String?)->PlusExhaustionSummary? {
        guard !usageOnly,authorized,valid(now),PlusAccountObservation.validKey(accountKey),(1...90).contains(days) else{return nil}
        lock.lock();defer{lock.unlock()}
        guard var state=load() else{return nil}
        // Unbound legacy and other-account histories are not shown or
        // reattributed. Reading an empty epoch does not mutate old state.
        if state.version != 2 || state.accountKey != accountKey {state=State()}
        guard state.lastObserved.map({now>=$0}) ?? true else{return nil}
        let cut=cutoff(now),previousCount=state.observedDays.count+state.windows.count
        state.observedDays.removeAll{$0<cut};state.windows.removeAll{$0.day<cut}
        if previousCount != state.observedDays.count+state.windows.count {_=save(state)}
        let today=calendar.startOfDay(for:Date(timeIntervalSince1970:now))
        let entries=(0..<days).reversed().map{offset -> PlusExhaustionDay in
            let when=calendar.date(byAdding:.day,value:-offset,to:today)!,day=dayKey(when)
            return PlusExhaustionDay(date:when,count:state.observedDays.contains(day) ? state.windows.filter{$0.day==day}.count:nil)
        }
        return PlusExhaustionSummary(days:entries)
    }
    private func validUsage(_ sample:PlusWindowSample)->Bool {
        PlusAccountObservation.validKey(sample.account) && valid(sample.resetAt) && valid(sample.windowStart) &&
        valid(sample.observedFrom) && valid(sample.exhaustedAt) && abs(sample.resetAt-sample.windowStart-Self.period)<1 &&
        sample.observedFrom>=sample.windowStart-Self.jitter && sample.exhaustedAt>=sample.observedFrom &&
        sample.exhaustedAt<sample.resetAt && (sample.knownTokens.map{$0>=0} ?? true) && sample.partial
    }
    @discardableResult func recordUsage(_ sample:PlusWindowSample,authorized:Bool,accountKey:String?)->Bool {
        guard usageOnly,authorized,accountKey==sample.account,validUsage(sample) else{return false}
        lock.lock();defer{lock.unlock()}
        guard var state=load() else{return false}
        if state.version != 2 || state.accountKey != accountKey {state=State(accountKey:accountKey)}
        guard state.lastObserved.map({sample.exhaustedAt >= $0}) ?? true,
            state.windows.last.map({sample.resetAt-$0.reset>=Self.jitter}) ?? true else{return false}
        let day=dayKey(Date(timeIntervalSince1970:sample.exhaustedAt)),cut=cutoff(sample.exhaustedAt)
        state.windows.removeAll{$0.day<cut};state.observedDays.removeAll{$0<cut}
        if !state.observedDays.contains(day){state.observedDays.append(day)}
        state.windows.append(Window(reset:sample.resetAt,day:day,usage:sample));state.lastObserved=sample.exhaustedAt
        guard state.windows.count<=Self.maximumWindows else{return false}
        return save(state)
    }
    func usageSamples(days:Int,now:Double,authorized:Bool,accountKey:String?)->[PlusWindowSample]? {
        guard usageOnly,authorized,valid(now),PlusAccountObservation.validKey(accountKey),(1...90).contains(days) else{return nil}
        lock.lock();defer{lock.unlock()}
        guard var state=load() else{return nil}
        guard state.accountKey==accountKey,state.version==2 else{return []}
        guard state.lastObserved.map({now >= $0}) ?? true else{return nil}
        let cut=cutoff(now),count=state.windows.count
        state.windows.removeAll{$0.day<cut};state.observedDays.removeAll{$0<cut}
        if state.windows.count != count {_=save(state)}
        let today=calendar.startOfDay(for:Date(timeIntervalSince1970:now))
        let from=dayKey(calendar.date(byAdding:.day,value:1-days,to:today)!)
        return state.windows.filter{$0.day>=from}.compactMap(\.usage)
    }
    /// Called only on an explicit user request (permission revocation hides data
    /// and stops observation, retaining local history until explicit clearing).
    @discardableResult func clear()->Bool {
        lock.lock();defer{lock.unlock()}
        guard safeDirectories(file.deletingLastPathComponent(),create:false) else{return false}
        let status=fileStatus(allowOversized:true);if status==0{return true};guard status==1 else{return false}
        do{try FileManager.default.removeItem(at:file);return true}catch{return false}
    }
}
