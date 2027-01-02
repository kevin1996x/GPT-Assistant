using System.Text;
using GptAssistant.Core;
internal static class SessionSelectionFixtures
{
    private static MemoryStream Log(params string[] rows)=>new(Encoding.UTF8.GetBytes(string.Join("\n",rows)+"\n"));
    private static string Meta(string id)=>$$$$$"""{"type":"session_meta","payload":{"id":"{{{{{id}}}}}","source":"cli"}}""";
    private static string Start(string time,string id)=>$$$$$"""{"timestamp":"{{{{{time}}}}}","type":"event_msg","payload":{"type":"task_started","turn_id":"{{{{{id}}}}}","root_turn_id":"{{{{{id}}}}}"}}""";
    private static string End(string time,string id)=>$$$$$"""{"timestamp":"{{{{{time}}}}}","type":"event_msg","payload":{"type":"task_complete","turn_id":"{{{{{id}}}}}","root_turn_id":"{{{{{id}}}}}"}}""";
    private static string Count(string time,long total,long last)=>$$$$$"""{"timestamp":"{{{{{time}}}}}","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":{{{{{total}}}}},"output_tokens":0},"last_token_usage":{"input_tokens":{{{{{last}}}}},"output_tokens":0}}}}""";
    public static void Run(Action<bool,string> check)
    {
        var now=DateTimeOffset.Parse("2027-01-02T12:06:00Z");
        using var a=Log(Meta("a"),Start("2027-01-02T12:00:00Z","1"),Count("2027-01-02T12:01:00Z",10,10),End("2027-01-02T12:02:00Z","1"),
            Start("2027-01-02T12:04:00Z","2"),Count("2027-01-02T12:05:00Z",30,20),End("2027-01-02T12:05:30Z","2"));
        using var b=Log(Meta("b"),Start("2027-01-01T12:00:00Z","1"),Count("2027-01-01T12:01:00Z",40,40),End("2027-01-01T12:02:00Z","1"));
        using var old=Log(Meta("past"),Start("2026-11-01T12:00:00Z","0"),Count("2026-11-01T12:01:00Z",100,100),End("2026-11-01T12:02:00Z","0"));
        var book=TokenAccounting.ReadStreams(new[]{a,b,old},now,default);
        using var titles=Log("""{"id":"a","thread_name":"同名会话","updated_at":"2027-01-02T12:00:00Z"}""","""{"id":"b","thread_name":"同名会话","updated_at":"2027-01-01T12:00:00Z"}""");
        book.ApplyTitleIndex(titles,true,default);
        var options=book.SelectionOptions(now,TimeZoneInfo.Utc);
        check(options.Count==2&&options.All(o=>o.Title=="同名会话")&&options.Select(o=>o.Id).Distinct().Count()==2,"same title sessions remain distinct; 30 local days bound");
        var selection=new TokenDetailSelection();
        selection.Reconcile(options);
        check(selection.Session==options[0].Id&&selection.Turn==options[0].Tasks[0].Id&&book.SelectedDetails(selection.Session,selection.Turn,now,TimeZoneInfo.Utc).Usage.Total==20,"default newest real task rather than aggregate");
        selection.SelectTask(null,options);
        check(book.SelectedDetails(selection.Session,selection.Turn,now,TimeZoneInfo.Utc).Usage.Total==30,"all tasks means exactly one session cumulative");
        selection.SelectTask(options[0].Tasks[1].Id,options);
        check(book.SelectedDetails(selection.Session,selection.Turn,now,TimeZoneInfo.Utc).Usage.Total==10,"select older task only");
        var previous=selection.Turn;
        selection.Reconcile(options.Reverse().ToArray());check(selection.Turn==previous&&selection.Session==options[0].Id,"refresh does not jump when options reorder");
        selection.Reconcile(new[]{options[1]});check(selection.Turn==previous&&selection.Session==options[0].Id,"temporarily unseen selection retained");
        using var onlyB=Log(Meta("b"),Start("2027-01-01T12:00:00Z","1"),Count("2027-01-01T12:01:00Z",40,40),End("2027-01-01T12:02:00Z","1"));
        var next=TokenAccounting.ReadStreams(new[]{onlyB},now,default);
        check(next.SelectedDetails(selection.Session,selection.Turn,now,TimeZoneInfo.Utc).Usage.Total is null,"missing chosen task unknown not zero or previous data");
        selection.SelectSession(options[1].Id,options);check(selection.Turn==options[1].Tasks[0].Id&&book.SelectedDetails(selection.Session,selection.Turn,now,TimeZoneInfo.Utc).Usage.Total==40,"explicit other session picks its recent task");
        check(book.SelectedDetails(options[1].Id,options[0].Tasks[0].Id,now,TimeZoneInfo.Utc).Usage.Total is null,"wrong session/task pair cannot cross aggregate");
        selection.Clear();check(selection.Session is null&&selection.Turn is null,"close/revoke clears stable selection");
        check(book.Details(TokenDetailRange.Today,now,TimeZoneInfo.Utc).Usage.Total==30&&book.Details(TokenDetailRange.Last7,now,TimeZoneInfo.Utc).Usage.Total==70,"historical ranges unaffected by selection");
        var sizing=new TokenColumnSizing();
        var narrow=sizing.Widths(290);var wide=sizing.Widths(600);
        check(narrow.Length==6&&narrow.Sum()>290&&Math.Abs(wide.Sum()-600)<.01,"six columns keep readable minima and overflow only the narrow viewport");
        sizing.Resize(0,250,290);var resized=sizing.Widths(290);
        check(resized[0]>narrow[0]&&resized[1]==narrow[1]&&resized.Sum()>290,"drag column independently, enforces horizontal overflow rather than overlap");
        check(sizing.Widths(600).SequenceEqual(resized),"manual width persists on refresh and window resize");
        sizing.Resize(0,-99999,290);sizing.Resize(1,99999,290);
        var clamped=sizing.Widths(290);
        check(clamped[0]==TokenColumnSizing.Minima[0]&&clamped[1]==TokenColumnSizing.Maxima[1],"drag min and max enforced");
        sizing.Clear();check(sizing.Widths(600).SequenceEqual(wide),"new window resets widths");

    }
}
