import Foundation

/// Bounded, opt-in local *index metadata* reader. It never reads transcript
/// bodies, SQLite, credentials, or the network. Only requested verified IDs
/// are decoded for titles; all correlation remains in memory.
enum SessionTitleIndex {
    static let maxBytes=1_048_576,maxRows=4096,maxLineBytes=16_384,maxRequested=1024
    private struct Identity:Decodable {let id:String}
    private struct Metadata:Decodable {
        let id,thread_name,updated_at:String
    }
    private static func validID(_ id:String)->Bool {
        !id.isEmpty && id.utf8.count<=256 && !id.contains(where:{$0.isWhitespace}) &&
            id.rangeOfCharacter(from:.controlCharacters)==nil
    }
    static func sanitized(_ raw:String)->String? {
        guard raw.utf8.count<=maxLineBytes else{return nil}
        var clean=""
        let spaces=CharacterSet.whitespacesAndNewlines
        for scalar in raw.unicodeScalars {
            let code=scalar.value
            if spaces.contains(scalar){clean.append(" ");continue}
            // Remove actual control and bidi overrides; preserve ZWJ/variation
            // selectors so CJK and composed emoji are not split or corrupted.
            if code<=0x1f || (0x7f...0x9f).contains(code) || (0x202a...0x202e).contains(code) ||
                (0x2066...0x2069).contains(code) || [UInt32(0x200e),0x200f,0x061c].contains(code) {continue}
            clean.unicodeScalars.append(scalar)
        }
        clean=clean.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
        guard !clean.isEmpty else{return nil}
        if clean.count<=256 && clean.utf8.count<=512 {return clean}
        var capped="",bytes=0,count=0
        for char in clean {
            let size=String(char).utf8.count
            guard count<255,bytes+size<=509 else{break}
            capped.append(char);bytes+=size;count+=1
        }
        return capped.isEmpty ? nil:capped+"…"
    }
    static func parse(_ data:Data,requested:Set<String>,cancelled:()->Bool)->[String:String] {
        guard !cancelled(),!requested.isEmpty,requested.count<=maxRequested,data.count<=maxBytes else{return [:]}
        let eligible=Set(requested.filter(validID))
        let lines=data.split(separator:10,maxSplits:maxRows,omittingEmptySubsequences:true)
        guard lines.count<=maxRows else{return [:]}
        let decoder=JSONDecoder(),fractional=ISO8601DateFormatter(),plain=ISO8601DateFormatter()
        fractional.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        var chosen=[String:(String,Date)]()
        for line in lines {
            if cancelled(){return [:]}
            guard line.count<=maxLineBytes,let header=try? decoder.decode(Identity.self,from:line),eligible.contains(header.id),
                  let item=try? decoder.decode(Metadata.self,from:line),item.id==header.id,
                  item.updated_at.utf8.count<=64,
                  let stamp=fractional.date(from:item.updated_at) ?? plain.date(from:item.updated_at),
                  stamp.timeIntervalSince1970.isFinite,
                  let title=sanitized(item.thread_name) else{continue}
            if let old=chosen[item.id],old.1>=stamp {continue}
            chosen[item.id]=(title,stamp)
        }
        return cancelled() ? [:]:chosen.mapValues{$0.0}
    }
    static func read(sessionsRoot:URL,requested:Set<String>,authorized:Bool,cancelled:()->Bool)->[String:String] {
        guard authorized,!cancelled(),!requested.isEmpty,requested.count<=maxRequested,
              let handle=SessionFile.openIndex(sessionsRoot:sessionsRoot) else{return [:]}
        defer{try? handle.close()}
        guard let length=try? handle.seekToEnd(),length<=UInt64(maxBytes),length>0,
              (try? handle.seek(toOffset:0)) != nil,!cancelled(),
              let data=try? handle.read(upToCount:Int(length)+1),data.count==Int(length),
              let after=try? handle.seekToEnd(),after==length,!cancelled() else{return [:]}
        return parse(data,requested:requested,cancelled:cancelled)
    }
}
