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
        check(SubscriptionDateCardPreference.enabled(d),"existing installs display card dates by default")
        check(store.cardDate()==nil,"default ON with unset date does not expand the card")
        store.save(expiry)
        check(SubscriptionDateStore(defaults:d).load()==expiry,"persistence survives recreation")
        check(store.cardDate()==expiry,"saved civil date migrates without a new opt-in or read of task logs")
        check(expiry.cardPresentation(now:instant("2027-01-05T12:00:00Z"),timeZone:utc)?.text == "到期 1月31日 · 剩余26天","clear compact future label")
        check(expiry.cardPresentation(now:instant("2027-01-31T23:59:59Z"),timeZone:utc)?.text == "到期 1月31日 · 今天","today by civil date")
        check(expiry.cardPresentation(now:instant("2027-02-01T00:00:00Z"),timeZone:utc)?.text == "到期 1月31日 · 已过1天","past date has no negative countdown")
        check(make(2028,1,1).cardPresentation(now:instant("2027-12-31T23:00:00Z"),timeZone:utc)?.text == "续费 2028年1月1日 · 剩余1天","different-year date is explicit")
        check(expiry.cardPresentation(now:crossing,timeZone:losAngeles)?.remaining=="剩余1天" && expiry.cardPresentation(now:crossing,timeZone:tokyo)?.remaining=="今天","timezone changes only local comparison")
        SubscriptionDateCardPreference.toggle(d)
        check(!SubscriptionDateCardPreference.enabled(d) && store.cardDate()==nil && store.load()==expiry,"hide row only, preserve saved date")
        d.set("true",forKey:SubscriptionDateCardPreference.key)
        check(!SubscriptionDateCardPreference.enabled(d) && store.cardDate()==nil,"malformed string does not silently enable")
        d.set(1,forKey:SubscriptionDateCardPreference.key)
        check(!SubscriptionDateCardPreference.enabled(d) && store.cardDate()==nil,"integer alias does not silently enable")
        SubscriptionDateCardPreference.toggle(d)
        check(SubscriptionDateCardPreference.enabled(d) && store.cardDate()==expiry,"explicit re-enable repairs malformed value")
        let edited=make(2027,2,28,kind:.renewal)
        store.save(edited)
        check(store.load()==edited,"explicit edit replaces date and kind")
        check(store.load()!.daysRemaining(now:instant("2027-03-01T12:00:00Z"),timeZone:utc) == -1,"does not roll forward monthly")
        d.set(Data(#"{"kind":"expiry","year":2027,"month":2,"day":30}"#.utf8),forKey:SubscriptionDateStore.key)
        check(store.load()==nil && store.cardDate()==nil,"corrupt impossible date rejected")
        store.save(expiry)
        store.clear()
        check(SubscriptionDateStore(defaults:d).load()==nil && store.cardDate()==nil,"clear persists and suppresses row")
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
