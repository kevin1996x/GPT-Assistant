using System.Text.Json;

namespace GptAssistant.Core;

// Bind only at task_started. An outer id alone never establishes ownership.
internal sealed class DesktopTurnScope
{
    private bool desktop;
    private string? local,outer;
    public bool Excluded {get;private set;}
    private static bool Present(JsonElement p,string key)=>QuotaJson.Get(p,key).ValueKind is not (JsonValueKind.Null or JsonValueKind.Undefined);
    private static bool Valid(string? id)=>!string.IsNullOrEmpty(id)&&System.Text.Encoding.UTF8.GetByteCount(id)<=256&&!id.Any(char.IsWhiteSpace);
    private static bool Child(string? value)=>value?.Contains("subagent",StringComparison.OrdinalIgnoreCase)==true||
        value?.Contains("guardian",StringComparison.OrdinalIgnoreCase)==true;
    public void Classify(JsonElement p)
    {
        var source=QuotaJson.Text(p,"source");
        var thread=QuotaJson.Text(p,"thread_source");
        var id=QuotaJson.Text(p,"id",256);
        bool agent=thread=="agent_created_thread";
        desktop=agent&&(source is "vscode" or "root")&&QuotaJson.Text(p,"originator")=="Codex Desktop"&&
            Valid(id)&&id==QuotaJson.Text(p,"session_id",256);
        Excluded|=(agent&&!desktop)||QuotaJson.Get(p,"source").ValueKind==JsonValueKind.Object||
            Child(source)||Child(thread)||Present(p,"parent_thread_id")||Present(p,"parent_session_id")||
            Present(p,"forked_from_id")||Present(p,"subagent")||Present(p,"guardian_review");
    }
    public bool Accepts(string? type,JsonElement p)
    {
        if(Excluded)return false;
        var id=QuotaJson.Text(p,"turn_id",256);
        var root=QuotaJson.Text(p,"root_turn_id",256);
        if(!desktop)return !Present(p,"root_turn_id")||root!=null&&root==id;
        var kind=QuotaJson.Text(p,"type");
        if(type=="event_msg"&&kind=="task_started")
        {
            if(local!=null||!Valid(id)||!Valid(root)){Excluded=true;return false;}
            local=id;outer=root;return true;
        }
        if(local==null)return false;
        bool ending=type=="event_msg"&&(kind is "task_complete" or "turn_aborted");
        if((Present(p,"turn_id")&&id!=local)||(Present(p,"root_turn_id")&&root!=outer)||
           ((ending||type=="turn_context")&&id!=local)){Excluded=true;return false;}
        if(ending){local=null;outer=null;}
        return true;
    }
}
