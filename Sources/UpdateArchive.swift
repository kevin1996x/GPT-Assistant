import Foundation

/// Only the constrained, canonical ZIP dialect emitted by our release packager.
enum MacUpdateArchive {
    enum Invalid: Error { case archive }
    private static func require(_ condition: @autoclosure () -> Bool) throws {
        guard condition() else { throw Invalid.archive }
    }
    private static func read(_ file:FileHandle,_ offset:UInt64,_ count:Int)throws->Data {
        try file.seek(toOffset:offset)
        let data=try file.read(upToCount:count) ?? Data()
        try require(data.count==count)
        return data
    }
    private static func extras(_ data:Data)throws {
        var p=0
        while p<data.count {
            try require(data.count-p>=4)
            let tag=data.u16(p),n=Int(data.u16(p+2))
            try require([0x5855,0x5455,0x7875,0x000a].contains(tag) && n<=data.count-p-4)
            p+=4+n
        }
    }
    static func preflight(_ url:URL,version:ReleaseVersion)throws {
        let values=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        try require(values.isRegularFile==true && values.isSymbolicLink != true)
        let size=UInt64(values.fileSize ?? 0)
        try require(size>=22 && size<=500*1024*1024)
        let f=try FileHandle(forReadingFrom:url);defer{try? f.close()}
        let end=try read(f,size-22,22)
        try require(end.u32(0)==0x06054b50 && end.u16(4)==0 && end.u16(6)==0 && end.u16(20)==0)
        let count=Int(end.u16(10)),cs=Int(end.u32(12)),co=UInt64(end.u32(16))
        try require(count>0 && count<=10000 && count==Int(end.u16(8)) && cs<=32*1024*1024 && co+UInt64(cs)==size-22)
        let central=try read(f,co,cs)
        let root="GPT-Assistant-\(version)"
        var names=[String:Bool](),rawNames=Set<String>(),intervals=[(UInt64,UInt64)](),expanded:UInt64=0,p=0
        for _ in 0..<count {
            try require(cs-p>=46 && central.u32(p)==0x02014b50)
            let flags=central.u16(p+8),method=central.u16(p+10),crc=central.u32(p+16)
            let compressed=central.u32(p+20),uncompressed=central.u32(p+24)
            let nl=Int(central.u16(p+28)),el=Int(central.u16(p+30)),cl=Int(central.u16(p+32))
            let mode=UInt16(central.u32(p+38)>>16)&0xf000,lo=UInt64(central.u32(p+42))
            try require(flags & ~0x080e==0 && [0,8].contains(method) && central.u16(p+34)==0 && nl>0 && nl<=1024 && cl==0 && nl+el<=cs-p-46)
            let nameData=central.subdata(in:p+46..<p+46+nl)
            guard let name=String(data:nameData,encoding:.utf8) else {throw Invalid.archive}
            try extras(central.subdata(in:p+46+nl..<p+46+nl+el))
            p+=46+nl+el
            let dir=name.hasSuffix("/"),trimmed=dir ? String(name.dropLast()):name
            let parts=trimmed.split(separator:"/",omittingEmptySubsequences:false)
            try require(!parts.isEmpty && !name.contains("\\") && !name.contains(":") && name.unicodeScalars.allSatisfy{!CharacterSet.controlCharacters.contains($0)} && parts.allSatisfy{!$0.isEmpty && $0 != "." && $0 != ".."})
            try require(parts[0]==root || (parts[0]=="__MACOSX" && (parts.count==1 ? dir : parts[1]==root) && (dir || parts.last!.hasPrefix("._"))))
            try require(mode==0 || (dir ? mode==0x4000:mode==0x8000))
            try require(!dir || uncompressed==0)
            expanded+=UInt64(uncompressed);try require(expanded<=2*1024*1024*1024)
            let canonical=trimmed.precomposedStringWithCanonicalMapping.lowercased()
            try require(names[canonical]==nil);names[canonical]=dir;rawNames.insert(name)
            try require(lo+30<=co)
            let l=try read(f,lo,30)
            try require(l.u32(0)==0x04034b50 && l.u16(6)==flags && l.u16(8)==method && Int(l.u16(26))==nl)
            let le=Int(l.u16(28)),start=lo+30+UInt64(nl+le)
            try require(start<=co && start+UInt64(compressed)<=co)
            let localName=try read(f,lo+30,nl);try require(localName==nameData)
            try extras(read(f,lo+30+UInt64(nl),le))
            var finish=start+UInt64(compressed)
            if flags & 8 == 0 {
                try require(l.u32(14)==crc && l.u32(18)==compressed && l.u32(22)==uncompressed)
            } else {
                try require([0,crc].contains(l.u32(14)) && [0,compressed].contains(l.u32(18)) && [0,uncompressed].contains(l.u32(22)))
                try require(finish+12<=co)
                var d=try read(f,finish,12)
                if d.u32(0)==0x08074b50 {finish+=4;try require(finish+12<=co);d=try read(f,finish,12)}
                try require(d.u32(0)==crc && d.u32(4)==compressed && d.u32(8)==uncompressed);finish+=12
            }
            intervals.append((lo,finish))
        }
        try require(p==cs)
        for name in names.keys {
            var parts=name.split(separator:"/")
            while parts.count>1 {parts.removeLast();try require(names[parts.joined(separator:"/")] != false)}
        }
        var last:UInt64=0
        for (lo,hi) in intervals.sorted(by:{$0.0<$1.0}) {try require(lo==last && hi>lo);last=hi}
        try require(last==co)
        for suffix in ["RemielleUsage.app/Contents/Info.plist","RemielleUsage.app/Contents/MacOS/RemielleUsage","RemielleUsage.app/Contents/Helpers/GPTAssistantUpdateWorker","scripts/install.sh"] {
            let name=root+"/"+suffix
            try require(rawNames.contains(name) && names[name.lowercased()]==false)
        }
    }
}
private extension Data {
    func u16(_ i:Int)->UInt16 {UInt16(self[i]) | UInt16(self[i+1])<<8}
    func u32(_ i:Int)->UInt32 {UInt32(u16(i)) | UInt32(u16(i+2))<<16}
}
