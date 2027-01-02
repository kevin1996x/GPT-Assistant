using GptAssistant.Core;
internal static class PlusWindowUsageFixtures
{
    public static void Run(Action<bool,string> check)
    {
        var file=Path.Combine(Path.GetTempPath(),"plus-window-"+Guid.NewGuid().ToString("N")+".json");
        try
        {
            var now=DateTimeOffset.Parse("2027-01-01T00:00:00Z");string tag=new('a',64),other=new('b',64);
            var store=new PlusWindowUsageStore(file,TimeZoneInfo.Utc);
            var reset=now.AddHours(5);var first=store.Observe(true,"plus",tag,300,100,reset,now);
            check(first is null,"first sample full cannot count as transition");
            store.Observe(false,"plus",tag,300,10,reset,now);
            check(store.Observe(true,"plus",tag,300,100,reset,now.AddMinutes(1)) is null,"revoked candidate cannot count");
            store.Observe(true,"plus",tag,300,10,reset,now.AddMinutes(2));
            var a=store.Observe(true,"plus",tag,300,100,reset.AddSeconds(30),now.AddMinutes(3));
            check(a is not null&&a.From==now.AddMinutes(2)&&a.To==now.AddMinutes(3),"same verified window transition and opt-in start");
            check(a is not null&&store.SaveCompleted(a,new(0,0,0,0,0,true)),"explicit zero sample stored");
            check(store.Observe(true,"plus",tag,300,100,reset,now.AddMinutes(4)) is null,"same window repeat suppressed");
            var restarted=new PlusWindowUsageStore(file,TimeZoneInfo.Utc);
            check(restarted.Summary(7,now.AddMinutes(4),true,tag) is { Samples:1,Average:0},"persisted zero counts as valid number");
            check(restarted.Summary(7,now.AddMinutes(4),true,other) is null,"different account must not read store");
            restarted.Observe(true,"plus",tag,300,15,now.AddHours(10),now.AddHours(5));
            var second=restarted.Observe(true,"plus",tag,300,100,now.AddHours(10),now.AddHours(6));
            check(second is not null&&restarted.SaveCompleted(second,new(10,20,30,3,5,true)),"two windows same local day");
            check(restarted.Summary(7,now.AddHours(6),true,tag) is { Samples:2,Average:15},"mean includes observed zero");
            restarted.Observe(true,"plus",tag,300,10,now.AddHours(15),now.AddHours(10));
            check(restarted.Observe(true,"plus",tag,300,100,now.AddHours(12),now.AddHours(11)) is null,"early reset invalidates candidate");
            restarted.Observe(true,"plus",tag,300,10,now.AddHours(16),now.AddHours(11));
            check(restarted.Observe(true,"pro",tag,300,100,now.AddHours(16),now.AddHours(12)) is null,"Pro is not Plus");
            restarted.Observe(true,"plus",tag,300,10,now.AddHours(20),now.AddHours(15));
            var late=restarted.Observe(true,"plus",tag,300,100,now.AddHours(20),now.AddHours(16));
            restarted.Cancel();
            check(late is not null&&!restarted.SaveCompleted(late,new(99,1,100,0,0,true)),"revocation during asynchronous scan prevents late persistence");
            check(restarted.Clear()&&!File.Exists(file),"explicit clearing deletes bounded history");
        }
        finally {if(File.Exists(file))File.Delete(file);}
    }
}
