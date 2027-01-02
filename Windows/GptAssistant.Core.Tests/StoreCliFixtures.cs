using GptAssistant.Core;

internal static class StoreCliFixtures
{
    public static async Task Run(Action<bool,string> check)
    {
        const string root=@"C:\Program Files\WindowsApps";
        const string old= root+@"\OpenAI.Codex_26.1218.14179.0_x64__2p2nqsd0c76g0\app\resources\codex.exe";
        const string next=root+@"\OpenAI.Codex_26.1218.20922.0_x64__2p2nqsd0c76g0\app\resources\codex.exe";
        var official=new CodexPackage("OpenAI.Codex","OpenAI.Codex_2p2nqsd0c76g0","2p2nqsd0c76g0",
            "OpenAI.Codex_26.1218.20922.0_x64__2p2nqsd0c76g0",next,true,true,true);
        CodexPackage[] packages=[official];
        var fresh=new QuotaLimits("plus",new(30,300,null),new(40,10080,null));
        QuotaLimits? reply=fresh;
        bool missing=true, signed=true, cancelDiscovery=false, cancelVerify=false, cancelRead=false;
        int lookups=0, opens=0;
        string? verified=null;var launches=new List<string>();
        async Task<CliQuotaResult> Query(string path=old,bool online=true)
        {
            launches.Clear();lookups=opens=0;
            using var access=new CliAccess();
            return await access.ReadAsync(online,path,root,_=>missing,
                ()=>{lookups++;if(cancelDiscovery)access.Revoke();return packages;},
                (p,store)=>{verified=p;opens++;if(cancelVerify)access.Revoke();return signed&&(!missing||p==next&&store)?new MemoryStream():null;},
                (stream,token)=>{
                    access.Start(token,()=>{launches.Add(verified!);return stream;});
                    if(cancelRead)access.Revoke();
                    return Task.FromResult(reply);
                });
        }
        var result=await Query();
        check(result.Replacement==next&&result.Limits==fresh&&launches.Single()==next,"Store update reads new version before saving");
        missing=false;
        check((await Query()).Limits==fresh&&lookups==0&&launches.Single()==old,"existing CLI stays pinned");
        signed=false;
        check((await Query()).Reselect&&lookups==0&&launches.Count==0,"invalid existing file cannot redirect");
        signed=true;missing=true;
        check((await Query(online:false)).Limits==null&&lookups+opens==0,"offline has no discovery or verification");
        foreach(var path in new[]{@"C:\tools\codex.exe",old.Replace("Program Files","Temp"),old.Replace("14179","-1"),
            old.Replace("x64","arm64"),old.Replace("2p2n","abcd"),old.Replace("app\\","app\\..\\app\\"),old+"\n"})
            check((await Query(path)).Reselect&&lookups==0&&launches.Count==0,"no manual or malformed fallback");
        foreach(var bad in new[]{official with{Name="Codex"},official with{Family="other"},official with{PublisherId="fake"},
            official with{Store=false},official with{Healthy=false},official with{X64=false},official with{FullName="fake"},
            official with{Path=next.Replace("Program Files","Temp")},official with{Path=old}})
        {
            packages=[bad];
            check((await Query()).Reselect&&opens==0,"reject mismatched package");
        }
        packages=[official,official];
        check((await Query()).Reselect&&opens==0,"ambiguous registration rejected");
        packages=[official];
        check((await Query(old.Replace("14179","30999"))).Reselect&&opens==0,"never downgrade");
        packages=[];
        check((await Query()).Reselect&&opens==0,"no current user registration");
        packages=[official];signed=false;
        check((await Query()).Reselect&&launches.Count==0,"bad signer never starts");
        signed=true;reply=null;
        check((await Query()) is {Reselect:true,Replacement:null,Limits:null},"failed read cannot migrate");
        reply=fresh with{Secondary=null};
        check((await Query()) is {Reselect:true,Replacement:null,Limits:null},"partial cannot reuse old window");
        reply=fresh;cancelDiscovery=true;
        check((await Query()).Replacement==null&&opens==0,"revoked discovery");
        cancelDiscovery=false;cancelVerify=true;
        check((await Query()).Replacement==null&&launches.Count==0,"revoked before start");
        cancelVerify=false;cancelRead=true;
        check((await Query()).Replacement==null&&launches.Count==1,"revoked read discarded");
        string? saved=null;
        bool Save(string value){saved=value;return true;}
        var now=DateTimeOffset.Now;
        using var access=new CliAccess();
        check(result.Commit(false,old,old,access.Token,now,Save)==null &&
            result.Commit(true,old,next,access.Token,now,Save)==null && saved==null,"offline or changed selection discards result");
        check(result.Commit(true,old,old,access.Token,now,_=>false) is {Reselect:true,Limits:null},"failed persistence cannot show success");
        check(result.Commit(true,old,old,access.Token,now,Save)?.Limits==fresh&&saved==next,"save only after fresh read");
        saved=null;
        var scheduler=new QuotaScheduler();
        check(scheduler.Decide(null,now,true).Action==QuotaAction.Query,"first card refresh");
        var entered=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var resume=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        bool started=false;
        var pending=access.ReadAsync(true,old,root,_=>true,()=>[official],(_,_)=>new MemoryStream(),
            async (file,token)=>{
                entered.SetResult();
                await resume.Task;
                access.Start(token,()=>{started=true;return file;});
                return fresh;
            });
        await entered.Task.WaitAsync(TimeSpan.FromSeconds(3));
        check(scheduler.Decide(null,now,true).Action==QuotaAction.Idle,"overlapping refresh coalesced");
        access.Revoke();
        resume.SetResult();
        check((await pending).Limits==null&&!started&&result.Commit(true,old,old,access.Token,now,Save)==null&&saved==null,
            "revoke between verification and launch blocks process and queued commit");
    }
}
