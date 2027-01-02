using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
namespace GptAssistant.Core;

// Numeric accounting has already proven each session; this tiny optional
// index adds only matching user-visible metadata, never log or prompt content.
internal static class SessionTitleIndex
{
    internal const int MaxBytes=1024*1024,MaxLines=4096,MaxLine=16*1024;
    private static readonly Regex Iso=new(@"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]{1,7})?(?:Z|[+-][0-9]{2}:[0-9]{2})$",RegexOptions.CultureInvariant);
    private static bool Stamp(string? value,out DateTimeOffset time)
    {
        time=default;return value is not null&&value.Length<=40&&Iso.IsMatch(value)&&DateTimeOffset.TryParse(value,CultureInfo.InvariantCulture,DateTimeStyles.None,out time);
    }
    internal static string? Clean(string? raw)
    {
        if(string.IsNullOrEmpty(raw))return null;
        var buffer=new StringBuilder();int bytes=0,scalars=0;
        foreach(var rune in raw.EnumerateRunes())
        {
            // Fold line breaks/control runs into one space, preserving CJK,
            // non-BMP emoji and all non-control Unicode scalars.
            Rune value=Rune.IsControl(rune)?new Rune(' '):rune;
            if(value.Value==' '&&(buffer.Length==0||buffer[^1]==' '))continue;
            if(scalars>=256||bytes+value.Utf8SequenceLength>512)break;
            buffer.Append(value.ToString());bytes+=value.Utf8SequenceLength;scalars++;
        }
        string title=buffer.ToString().Trim();return title.Length==0?null:title;
    }
    internal static Dictionary<Guid,string> Parse(Stream input,IReadOnlySet<Guid> allowed,Func<string,Guid> key,CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();var result=new Dictionary<Guid,(DateTimeOffset Time,string Title)>();
        if(allowed.Count==0||!input.CanSeek||!input.CanRead||input.Length>MaxBytes)return new();
        try
        {
            int length=(int)input.Length;var bytes=TokenHistory.ReadAt(input,0,length,ct);
            if(bytes.Length!=length||input.Length!=length)return new();
            int pos=0,lines=0;
            while(pos<bytes.Length&&lines++<MaxLines)
            {
                ct.ThrowIfCancellationRequested();int n=bytes.AsSpan(pos).IndexOf((byte)10);
                if(n<0)n=bytes.Length-pos; // the bounded, stable file may lack final LF
                var line=bytes.AsMemory(pos,n);pos+=n+1;
                if(n==0||n>MaxLine)continue;
                try {
                    using var doc=JsonDocument.Parse(line,new JsonDocumentOptions{MaxDepth=12});var row=doc.RootElement;
                    string? id=QuotaJson.Text(row,"id",256);
                    if(string.IsNullOrWhiteSpace(id)||Encoding.UTF8.GetByteCount(id)>256||id.Any(char.IsControl))continue;
                    Guid session=key(id);if(!allowed.Contains(session))continue;
                    string? when=QuotaJson.Text(row,"updated_at",40);
                    if(!Stamp(when,out var stamp))continue;
                    if(result.TryGetValue(session,out var old)&&stamp<=old.Time)continue; // equal-time conflicts keep first valid
                    var title=QuotaJson.Get(row,"thread_name");
                    if(title.ValueKind!=JsonValueKind.String||Clean(title.GetString()) is not string text)continue;
                    result[session]=(stamp,text);
                }catch(JsonException){}
            }
            ct.ThrowIfCancellationRequested();
            return result.ToDictionary(x=>x.Key,x=>x.Value.Title);
        }catch(IOException){return new();}catch(UnauthorizedAccessException){return new();}
    }
}
