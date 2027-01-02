import Foundation

@main
enum SubscriptionDateTests {
    static func main() throws {
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            precondition(condition(), label)
        }
        let utc=TimeZone(secondsFromGMT:0)!
        let losAngeles=TimeZone(identifier:"America/Los_Angeles")!
        let tokyo=TimeZone(identifier:"Asia/Tokyo")!
        let parser=ISO8601DateFormatter()
        func instant(_ value:String)->Date {parser.date(from:value)!}
        func make(_ y:Int,_ m:Int,_ d:Int,kind:SubscriptionDateKind = .renewal)->SubscriptionDate {
            SubscriptionDate(kind:kind,year:y,month:m,day:d)!
        }
        check(SubscriptionDate(kind:.expiry,year:2027,month:2,day:29) == nil, "reject nonexistent non-leap date")
        check(SubscriptionDate(kind:.renewal,year:2028,month:2,day:29) != nil, "accept leap date")
        check(SubscriptionDate(kind:.renewal,year:2100,month:2,day:29) == nil, "Gregorian century is not leap")
        check(SubscriptionDate(kind:.renewal,year:2000,month:2,day:29) != nil, "Gregorian 400-year leap")
        check(SubscriptionDate(kind:.renewal,year:0,month:1,day:1) == nil, "reject year zero")
        check(SubscriptionDate(kind:.renewal,year:10000,month:1,day:1) == nil, "reject unsupported year")
        check(SubscriptionDate(kind:.renewal,year:2027,month:13,day:1) == nil, "reject month overflow")
        check(SubscriptionDate(kind:.expiry,year:2027,month:4,day:31) == nil, "reject day overflow")
        let expiry=make(2027,1,31,kind:.expiry)
        check(expiry.dateLabel == "2027-01-31","date label is stable ISO civil date")
        check(expiry.daysRemaining(now:instant("2027-01-30T23:59:59Z"),timeZone:utc) == 1,"midnight boundary")
        check(expiry.daysRemaining(now:instant("2027-01-31T23:59:59Z"),timeZone:utc) == 0,"same local date means today")
        check(expiry.daysRemaining(now:instant("2027-02-01T00:00:00Z"),timeZone:utc) == -1,"overdue stays past; no guessed renewal")
        let crossing=instant("2027-01-31T03:30:00Z")
        check(expiry.daysRemaining(now:crossing,timeZone:losAngeles) == 1,"local date still previous day")
        check(expiry.daysRemaining(now:crossing,timeZone:tokyo) == 0,"local date already target day")
        check(make(2027,3,15).daysRemaining(now:instant("2027-03-13T20:00:00Z"),timeZone:losAngeles) == 2,"spring DST day count uses civil dates")
        check(make(2027,11,8).daysRemaining(now:instant("2027-11-06T20:00:00Z"),timeZone:losAngeles) == 2,"fall DST day count uses civil dates")
        check(make(2028,3,1).daysRemaining(now:instant("2028-02-28T12:00:00Z"),timeZone:utc) == 2,"leap day counted")
        check(make(2028,1,1).daysRemaining(now:instant("2027-12-31T23:00:00Z"),timeZone:utc) == 1,"year boundary")
        let picker=expiry.pickerDate(timeZone:losAngeles)!
        check(SubscriptionDate(kind:.expiry,date:picker,timeZone:losAngeles) == expiry,"picker civil date roundtrip")
        let suite="SubscriptionDateTests."+UUID().uuidString
        let d=UserDefaults(suiteName:suite)!
        defer {d.removePersistentDomain(forName:suite)}
        let store=SubscriptionDateStore(defaults:d)
        check(store.load()==nil,"unset is nil")
        store.save(expiry)
        check(SubscriptionDateStore(defaults:d).load()==expiry,"persistence survives recreation")
        let edited=make(2027,2,28,kind:.renewal)
        store.save(edited)
        check(store.load()==edited,"explicit edit replaces date and kind")
        check(store.load()!.daysRemaining(now:instant("2027-03-01T12:00:00Z"),timeZone:utc) == -1,"does not roll forward monthly")
        d.set(Data(#"{"kind":"expiry","year":2027,"month":2,"day":30}"#.utf8),forKey:SubscriptionDateStore.key)
        check(store.load()==nil,"corrupt impossible date rejected")
        store.save(expiry)
        store.clear()
        check(SubscriptionDateStore(defaults:d).load()==nil,"clear persists")
        var editor=SubscriptionDateEditor(stored:nil)
        check(editor.isEditing,"empty date opens editor")
        editor.didSave(expiry)
        check(!editor.isEditing && editor.stored==expiry,"saved date collapses controls")
        editor.beginEditing()
        check(editor.isEditing && editor.stored==expiry,"editing reveals controls with existing date")
        editor.cancel()
        check(!editor.isEditing && editor.stored==expiry,"cancel restores saved summary")
        editor.didClear()
        check(editor.isEditing && editor.stored==nil,"clear returns to unsaved editor")
        print("PASS SubscriptionDate manual civil date, validation, DST, time zones, editing and clear")
    }
}
