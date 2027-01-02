using System.Text;
using System.Text.Json;
using System.Runtime.InteropServices;
using GptAssistant.Core;
internal static class SessionTitleFixtures
{
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true,ExactSpelling=true)]
    private static extern bool CreateHardLinkW(string newName,string existing,IntPtr reserved);
    private static MemoryStream Log(params string[] rows)=>new(Encoding.UTF8.GetBytes(string.Join("\n",rows)+"\n"));
    private static string Title(string id,string title,string stamp)=>JsonSerializer.Serialize(new{id,thread_name=title,updated_at=stamp});
    public static void Run(Action<bool,string> check)
    {
        using var session=Log("""{"type":"session_meta","payload":{"id":"root","source":"cli"}}""",
          """{"timestamp":"2027-01-02T12:00:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t","root_turn_id":"t"}}""",
          """{"timestamp":"2027-01-02T12:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"output_tokens":20},"last_token_usage":{"input_tokens":100,"output_tokens":20}}}}""");
        var now=DateTimeOffset.Parse("2027-01-02T12:01:30Z");
        var book=TokenAccounting.ReadStreams(new[]{session},now,default);
        string? Current()=>book.Details(TokenDetailRange.CurrentTask,now).Turns.Single().Title;
        check(Current() is null,"unnamed fallback before explicit title lookup");
        using var index=Log(Title("root","旧名称","2027-01-01T12:00:00.100Z"),
          Title("root","新名称 👋 中文\n\u0001测试","2027-01-02T12:00:00.200Z"),
          Title("root","无效日期","2027-13-99T99:00:00Z"),
          Title("root","同秒冲突","2027-01-02T12:00:00.200Z"),
          Title("other","do not retain unmatched title","2027-01-02T12:00:00Z"));
        book.ApplyTitleIndex(index,true,default);
        check(Current()=="新名称 👋 中文 测试","matched title, strict newer timestamp, stable tie, control sanitization");
        using var denied=Log(Title("root","not permitted","2027-01-02T12:00:01Z"));
        book.ApplyTitleIndex(denied,false,default);
        check(Current() is null&&denied.Position==0,"revoked title access clears cache and performs zero reads");
        using var longTitle=Log(Title("root",string.Concat(Enumerable.Repeat("字😀",300)),"2027-01-02T12:00:02.1234567Z"));
        book.ApplyTitleIndex(longTitle,true,default);
        check(Current() is string title&&Encoding.UTF8.GetByteCount(title)<=512&&title.EnumerateRunes().Count()<=256&&title.StartsWith("字😀"),"title unicode scalar and byte bound");
        using var missing=Log("""{"id":"root","thread_name":"wrong without timestamp"}""",Title("other","wrong","2027-01-02T12:00:00Z"));
        book.ApplyTitleIndex(missing,true,default);
        check(Current() is null,"missing or unmatched metadata never reuses stale title");
        using var oversized=Log(new string('x',20000),Title("root","after oversize row","2027-01-02T12:00:00.2+00:00"));
        book.ApplyTitleIndex(oversized,true,default);check(Current()=="after oversize row","oversized line skipped, valid ISO offset still accepted");
        using var tooMany=Log(Enumerable.Repeat("{}",4096).Append(Title("root","beyond bound","2027-01-02T12:00:00Z")).ToArray());
        book.ApplyTitleIndex(tooMany,true,default);check(Current() is null,"row bound enforced");
        using var tooBig=new MemoryStream(new byte[1024*1024+1]);book.ApplyTitleIndex(tooBig,true,default);check(Current() is null,"1MiB bound");
        using var cts=new CancellationTokenSource();cts.Cancel();bool cancelled=false;
        try{book.ApplyTitleIndex(index,true,cts.Token);}catch(OperationCanceledException){cancelled=true;}
        check(cancelled&&Current() is null,"cancelled lookup clears previous title");
        check(book.Details(TokenDetailRange.Today,now).Usage.Total==120,"title metadata never alters Token accounting");
        if(OperatingSystem.IsWindows())
        {
            using var dir=new TempIndex();
            string codex=Path.Combine(dir.Path,".codex"),sessions=Path.Combine(codex,"sessions");
            Directory.CreateDirectory(sessions);
            string rollout=Path.Combine(sessions,"rollout-fixture.jsonl");
            File.WriteAllBytes(rollout,session.ToArray());
            // RecentFiles uses filesystem timestamps; synthetic event date is
            // explicitly fixed independent of the real clock.
            File.SetLastWriteTimeUtc(rollout,now.UtcDateTime);
            string path=Path.Combine(codex,"session_index.jsonl");
            File.WriteAllText(path,Title("root","native fixed index","2027-01-02T12:00:00Z")+"\n");
            string? Read(bool allowed=true)=>TokenAccounting.ReadDetails(sessions,now,allowed,default).Details(TokenDetailRange.CurrentTask,now).Turns.FirstOrDefault()?.Title;
            check(Read()=="native fixed index","real Windows verified fixed sibling title handle");
            check(Read(false) is null,"native unauthorized read refuses index and sessions");
            File.Delete(path);
            check(Read() is null,"native missing index fallback");
            string outside=System.IO.Path.Combine(dir.Path,"outside.jsonl");
            File.WriteAllText(outside,Title("root","forbidden link","2027-01-02T12:00:00Z"));
            check(CreateHardLinkW(path,outside,IntPtr.Zero)&&Read() is null,"native hardlink rejected");
            File.Delete(path);
            try
            {
                File.CreateSymbolicLink(path,outside);
                check(Read() is null,"native symlink rejected");
                File.Delete(path);
            }catch(UnauthorizedAccessException){}catch(IOException){}
            File.WriteAllBytes(path,new byte[1024*1024+1]);
            check(Read() is null,"native oversized fixed index rejected");
        }

    }
    private sealed class TempIndex:IDisposable
    {
        public string Path{get;}=Directory.CreateTempSubdirectory("remimate-title-fixture-").FullName;
        public void Dispose()=>Directory.Delete(Path,true);
    }
}
