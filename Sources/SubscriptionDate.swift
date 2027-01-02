import Foundation
import CoreFoundation

/// A billing date entered by the user, never inferred from quota window resets.
enum SubscriptionDateKind:String,Codable {
    case renewal,expiry
    var title:String {
        switch self {
        case .renewal:return "续费日"
        case .expiry:return "到期日"
        }
    }
}

/// A Gregorian civil date, not a timestamp. It is unchanged when the system
/// time zone changes. Only the local current date used for comparison changes.
struct SubscriptionDate:Equatable,Codable {
    let kind:SubscriptionDateKind
    let year:Int
    let month:Int
    let day:Int

    init?(kind:SubscriptionDateKind,year:Int,month:Int,day:Int) {
        guard Self.valid(year:year,month:month,day:day) else{return nil}
        self.kind=kind;self.year=year;self.month=month;self.day=day
    }

    init?(kind:SubscriptionDateKind,date:Date,timeZone:TimeZone = .current) {
        guard let fields=Self.fields(date,timeZone:timeZone) else{return nil}
        self.init(kind:kind,year:fields.year,month:fields.month,day:fields.day)
    }

    private enum CodingKeys:String,CodingKey {case kind,year,month,day}

    init(from decoder:Decoder)throws {
        let values=try decoder.container(keyedBy:CodingKeys.self)
        let kind=try values.decode(SubscriptionDateKind.self,forKey:.kind)
        let year=try values.decode(Int.self,forKey:.year)
        let month=try values.decode(Int.self,forKey:.month)
        let day=try values.decode(Int.self,forKey:.day)
        guard let value=Self(kind:kind,year:year,month:month,day:day) else {
            throw DecodingError.dataCorruptedError(forKey:.day,in:values,debugDescription:"Invalid civil billing date")
        }
        self=value
    }

    var dateLabel:String {String(format:"%04d-%02d-%02d",year,month,day)}

    func daysRemaining(now:Date = Date(),timeZone:TimeZone = .current)->Int {
        // Convert now to the user's local civil date, then subtract Gregorian
        // day numbers. An elapsed-duration / 86400 would be wrong around DST.
        guard let current=Self.fields(now,timeZone:timeZone) else {
            // Only impossible/non-finite injected instants reach this branch.
            // Treat them as a local date outside the supported civil range.
            return now.timeIntervalSince1970.sign == .minus ? Int.max : Int.min
        }
        return Self.dayNumber(year,month,day)-Self.dayNumber(current.year,current.month,current.day)
    }

    /// Compact manually-entered date, independent of the quota/account and task log.
    func cardPresentation(now:Date=Date(),timeZone:TimeZone = .current)->SubscriptionDateCardPresentation? {
        guard let current=Self.fields(now,timeZone:timeZone) else{return nil}
        let delta=Self.dayNumber(year,month,day)-Self.dayNumber(current.year,current.month,current.day)
        let civil=(year==current.year ? "":"\(year)年")+"\(month)月\(day)日"
        let date=(kind == .expiry ? "到期 ":"续费 ")+civil
        let remaining=delta==0 ? "今天":delta>0 ? "剩余\(delta)天":"已过\(-delta)天"
        return SubscriptionDateCardPresentation(date:date,remaining:remaining)
    }

    /// Date picker bridge only; noon avoids most non-existent local midnights.
    /// The persisted value itself never uses this instant.
    func pickerDate(timeZone:TimeZone = .current)->Date? {
        let calendar=Self.calendar(in:timeZone)
        var components=DateComponents()
        components.calendar=calendar;components.timeZone=timeZone;components.era=1
        components.year=year;components.month=month;components.day=day;components.hour=12
        guard let date=calendar.date(from:components),
              let fields=Self.fields(date,timeZone:timeZone),
              fields.year==year,fields.month==month,fields.day==day else{return nil}
        return date
    }

    private static func calendar(in timeZone:TimeZone)->Calendar {
        var result=Calendar(identifier:.gregorian)
        result.timeZone=timeZone
        return result
    }
    private static func fields(_ date:Date,timeZone:TimeZone)->(year:Int,month:Int,day:Int)? {
        guard date.timeIntervalSinceReferenceDate.isFinite else{return nil}
        let c=calendar(in:timeZone).dateComponents([.era,.year,.month,.day],from:date)
        guard c.era==1,let y=c.year,let m=c.month,let d=c.day,valid(year:y,month:m,day:d) else{return nil}
        return (y,m,d)
    }
    private static func leap(_ y:Int)->Bool {y%4==0 && (y%100 != 0 || y%400==0)}
    private static func monthDays(_ y:Int,_ m:Int)->Int {
        switch m {case 2:return leap(y) ? 29:28
        case 4,6,9,11:return 30
        default:return 31}
    }
    private static func valid(year:Int,month:Int,day:Int)->Bool {
        (1...9999).contains(year) && (1...12).contains(month) && (1...monthDays(year,month)).contains(day)
    }
    private static func dayNumber(_ y:Int,_ m:Int,_ d:Int)->Int {
        let previous=y-1
        let monthDays=(1..<m).reduce(0){$0+Self.monthDays(y,$1)}
        return previous*365+previous/4-previous/100+previous/400+monthDays+d
    }
}

struct SubscriptionDateCardPresentation:Equatable {
    let date:String,remaining:String
    var text:String {date+" · "+remaining}
}

/// Independent display preference; absence migrates to ON, but malformed
/// values never silently enable a row. Hiding leaves the manual date intact.
enum SubscriptionDateCardPreference {
    static let key="SubscriptionDate.cardDisplay.v1"
    static func enabled(_ defaults:UserDefaults)->Bool {
        guard let raw=defaults.object(forKey:key) else{return true}
        guard let number=raw as? NSNumber,CFGetTypeID(number)==CFBooleanGetTypeID() else{return false}
        return number.boolValue
    }
    static func toggle(_ defaults:UserDefaults) {
        let next = !enabled(defaults)
        defaults.removeObject(forKey:key)
        defaults.set(next,forKey:key)
    }
}

final class SubscriptionDateStore {
    static let key="SubscriptionDate.manual.v1"
    private let defaults:UserDefaults
    init(defaults:UserDefaults = .standard){self.defaults=defaults}

    func load()->SubscriptionDate? {
        guard let data=defaults.data(forKey:Self.key),data.count<=256 else{return nil}
        return try? JSONDecoder().decode(SubscriptionDate.self,from:data)
    }
    func cardDate()->SubscriptionDate? {
        SubscriptionDateCardPreference.enabled(defaults) ? load():nil
    }
    func save(_ value:SubscriptionDate) {
        if let data=try? JSONEncoder().encode(value) {
            defaults.set(data,forKey:Self.key)
        }
    }
    func clear(){defaults.removeObject(forKey:Self.key)}
}

/// Editor visibility is separate from the persisted manual civil date.
struct SubscriptionDateEditor {
    private(set) var stored:SubscriptionDate?
    private(set) var isEditing:Bool
    init(stored:SubscriptionDate?){
        self.stored=stored;isEditing=stored==nil
    }
    mutating func beginEditing(){isEditing=true}
    mutating func didSave(_ value:SubscriptionDate){stored=value;isEditing=false}
    mutating func cancel(){isEditing=stored==nil}
    mutating func didClear(){stored=nil;isEditing=true}
}
