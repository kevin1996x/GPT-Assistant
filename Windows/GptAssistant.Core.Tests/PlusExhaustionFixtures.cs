using GptAssistant.Core;

internal static class PlusExhaustionFixtures
{
    internal static void Run(Action<bool,string> check)
    {
        var path=Path.Combine(Path.GetTempPath(),"remimate-plus-fixture-"+Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(path);
        try
        {
            var day=new DateOnly(2027,1,1);
            check(new PlusExhaustionSummary([new(day,2),new(day.AddDays(1),0)]).ObservedDailyAverageLabel=="1","2/2 observed average");
            check(new PlusExhaustionSummary([new(day,2),new(day.AddDays(1),null)]).ObservedDailyAverageLabel=="2","unknown excluded from average");
            check(new PlusExhaustionSummary([new(day,0)]).ObservedDailyAverageLabel=="0","verified zero average");
            check(new PlusExhaustionSummary([new(day,null)]).ObservedDailyAverageLabel=="—","unknown average");
            check(new PlusExhaustionSummary([new(day,2),new(day.AddDays(1),0),new(day.AddDays(2),0)]).ObservedDailyAverageLabel=="0.7","one decimal rounded");
            var file=Path.Combine(path,"plus-exhaustion.json");
            var zone=TimeZoneInfo.CreateCustomTimeZone("Fixture +08",TimeSpan.FromHours(8),"Fixture +08","Fixture +08");
            DateTimeOffset At(int day,int hour,int minute=0)=>new(2027,1,day,hour,minute,0,TimeSpan.FromHours(8));
            var start=At(1,23,30);var reset=start.AddHours(1);
            var store=new PlusExhaustionStore(file,zone);
            string account=new string('A',64),other=new string('B',64);
            check(!PlusObservationAccess.Visible(true,"pro",account,start,start)&&!PlusObservationAccess.Visible(true,null,account,start,start)&&
                !PlusObservationAccess.Visible(true,"plus",null,start,start)&&PlusObservationAccess.Visible(true,"plus",account,start,start)&&
                !PlusObservationAccess.Visible(true,"plus",account,start,start.AddSeconds(61)),"only current verified Plus visible");
            bool Sample(PlusExhaustionStore s,double? pct,DateTimeOffset now,DateTimeOffset? end,string? plan="plus",int? minutes=300,bool live=true,bool auth=true)=>s.Observe(plan,minutes,pct,end,now,live,auth,account);
            check(store.Summary(7,start,true,account)?.KnownTotal is null,"unobserved days are unknown");
            check(!Sample(store,100,start,reset,"pro")&&!Sample(store,100,start,reset,minutes:10080)&&!Sample(store,100,start,reset,live:false)&&!Sample(store,100,start,reset,auth:false)&&!Sample(store,100,start,start)&&!Sample(store,100,start,null)&&!Sample(store,null,start,reset)&&!Sample(store,double.NaN,start,reset)&&!Sample(store,100,start,start.AddHours(10)),"only valid live authorized Plus 5h");
            check(!File.Exists(file),"untrusted samples write nothing");
            check(!Sample(store,99.5,start,reset)&&store.Summary(1,start,true,account)?.KnownTotal==0,"raw 99.5 not exhausted");
            check(Sample(store,100,start.AddSeconds(1),reset),"first actual exhaustion");
            check(!Sample(store,100,start.AddSeconds(2),reset)&&!Sample(store,99,start.AddSeconds(3),reset)&&!Sample(store,100,start.AddSeconds(4),reset.AddSeconds(90))&&!Sample(store,100,start.AddSeconds(5),reset.AddMinutes(5)),"repeated current window and correction dedup");
            check(store.Summary(7,start.AddSeconds(5),true,account)?.KnownTotal==1&&store.Summary(7,start.AddSeconds(5),true,account)?.ObservedDays==1,"one known observed day");
            var reopened=new PlusExhaustionStore(file,zone);
            check(!Sample(reopened,100,start.AddSeconds(6),reset),"restart dedup");
            check(!Sample(reopened,100,start.AddSeconds(-10),reset.AddHours(5)),"clock rollback rejected");
            check(reopened.Summary(1,start.AddSeconds(-10),true,account) is null,"rolled-back clock hides uncertain dates");
            check(!Sample(reopened,100,At(2,0,10),reset)&&reopened.Summary(1,At(2,0,10),true,account)?.KnownTotal==0,"midnight same-window dedup and first observation day attribution");
            check(!Sample(reopened,100,reset.AddSeconds(10),reset.AddMinutes(6)),"late correction is not new window");
            var next=reset.AddHours(5);var nextReset=next.AddHours(5);
            check(Sample(reopened,100,next,nextReset),"new genuine window counted");
            check(reopened.Summary(1,next,true,account)?.KnownTotal==1&&reopened.Summary(7,next,true,account)?.KnownTotal==2&&reopened.Summary(7,next,true,account)?.ObservedDays==2,"cross-midnight belongs to first observation date");
            check(reopened.Summary(7,next,false,account) is null&&!Sample(reopened,100,nextReset.AddHours(5),nextReset.AddHours(10),auth:false),"revocation hides and stops writes");
            check(reopened.Summary(7,start.AddDays(6),true,account)?.KnownTotal==2&&reopened.Summary(7,start.AddDays(7),true,account)?.KnownTotal==1&&reopened.Summary(30,start.AddDays(30),true,account)?.KnownTotal==1,"rolling calendar dates");
            check(reopened.Clear()&&reopened.Summary(30,next,true,account)?.KnownTotal is null&&!File.Exists(file),"clear local history");
            var morning=At(2,8);
            check(Sample(reopened,100,morning,At(2,10))&&!Sample(reopened,100,morning.AddSeconds(1),At(2,10)),"morning window once");
            var afternoon=At(2,13);
            check(Sample(reopened,100,afternoon,At(2,15))&&reopened.Summary(1,afternoon,true,account)?.KnownTotal==2&&reopened.Summary(7,afternoon,true,account)?.KnownTotal==2&&reopened.Summary(30,afternoon,true,account)?.KnownTotal==2,"same day second genuine 5h window");
            check(reopened.Clear(),"clear again");
            check(Sample(reopened,100,morning,At(2,10)),"fresh independent retention fixture");
            check(reopened.Summary(30,morning.AddDays(90),true,account)?.KnownTotal is null,"old dates excluded");
            using(var persisted=System.Text.Json.JsonDocument.Parse(File.ReadAllText(file)))
                check(persisted.RootElement.GetProperty("Windows").GetArrayLength()==0&&persisted.RootElement.GetProperty("ObservedDays").GetArrayLength()==0,"authorized read prunes retention");
            check(reopened.Clear(),"clear pruned state");
            check(Sample(reopened,100,morning,At(2,10)),"long-range observation");
            check(reopened.Summary(60,morning.AddDays(59),true,account)?.KnownTotal==1&&
                reopened.Summary(60,morning.AddDays(60),true,account)?.KnownTotal is null&&
                reopened.Summary(90,morning.AddDays(89),true,account)?.KnownTotal==1,"60/90 inclusive bounds");
            check(reopened.Summary(90,morning.AddDays(59),true,other) is null&&reopened.Summary(90,morning.AddDays(59),true,null) is null,"unbound account never reads other history");
            check(reopened.PrepareAccount(other,true)&&reopened.Summary(90,morning.AddDays(59),true,account) is null&&
                reopened.Summary(90,morning.AddDays(59),true,other)?.KnownTotal is null,"verified account switch clears preceding epoch");
            check(reopened.Clear(),"clear switched epoch");
            File.WriteAllText(file,System.Text.Json.JsonSerializer.Serialize(new{Version=1,LastObserved=morning.ToUnixTimeMilliseconds(),ObservedDays=new[]{20270102},
                Windows=new[]{new{Reset=At(2,10).ToUnixTimeMilliseconds(),Day=20270102}}}));
            check(reopened.Summary(7,morning,true,other) is null,"legacy account-unbound history never exposed");
            check(reopened.PrepareAccount(other,true)&&reopened.Summary(7,morning,true,other)?.KnownTotal is null,"legacy count not reattributed");
            check(reopened.Clear(),"clear legacy migration");
            File.WriteAllBytes(file,new byte[70000]);
            check(reopened.Summary(1,morning,true,account) is null&&!Sample(reopened,100,morning,At(2,10)),"oversized data fails closed");
            check(reopened.Clear()&&!File.Exists(file),"clear can recover oversized regular store");
            TimeZoneInfo pacific;
            try{pacific=TimeZoneInfo.FindSystemTimeZoneById("America/Los_Angeles");}
            catch(TimeZoneNotFoundException){pacific=TimeZoneInfo.FindSystemTimeZoneById("Pacific Standard Time");}
            var dst=new PlusExhaustionStore(Path.Combine(path,"dst.json"),pacific);
            var before=new DateTimeOffset(2027,3,13,23,30,0,TimeSpan.FromHours(-8));var end=before.AddHours(1);
            check(Sample(dst,100,before,end)&&!Sample(dst,100,before.AddMinutes(40),end),"DST test same window crosses midnight");
            var dstNext=end.AddHours(5);
            check(Sample(dst,100,dstNext,dstNext.AddHours(5))&&dst.Summary(2,dstNext,true,account)?.Days.Select(d=>d.Count).SequenceEqual(new int?[]{1,1})==true,"calendar dates across spring DST transition");
            check(dst.Clear(),"clear DST test");
            if(!OperatingSystem.IsWindows())
            {
                string target=Path.Combine(path,"target.json"),link=Path.Combine(path,"link.json");
                File.WriteAllText(target,"untouched");File.CreateSymbolicLink(link,target);
                var linked=new PlusExhaustionStore(link,zone);
                check(!Sample(linked,100,morning,At(2,10))&&linked.Summary(1,morning,true,account) is null&&!linked.Clear()&&File.ReadAllText(target)=="untouched","never follow linked target");
            }
        }
        finally{Directory.Delete(path,true);}
    }
}
