using System.Globalization;
using System.Text.Json;

namespace GptAssistant.Core;

public sealed record TokenHistoryDay(DateOnly Day, long? Tokens);

/// <summary>An in-memory, intentionally partial view of recent local root-session usage.
/// No files are written, no conversation contents retained, no network access.</summary>
public sealed class TokenHistory
{
    private const int MaxFiles = 48, MaxDirectories = 512, MaxDepth = 8, MaxEntries = 20000;
    private const int MaxTailBytes = 1024 * 1024, MaxLineBytes = 65536, MaxTotalBytes = 24 * 1024 * 1024;
    public IReadOnlyList<TokenHistoryDay> Days { get; }
    private TokenHistory(TokenHistoryDay[] days) => Days = Array.AsReadOnly(days);

    /// <summary>Use only the already-authorized sessions directory and verified Windows handles.</summary>
    public static TokenHistory Read(string root, DateTimeOffset now, CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        if (!Path.IsPathFullyQualified(root)) return ReadStreams(Array.Empty<Stream>(), now, cancellation);
        root = Path.TrimEndingDirectorySeparator(Path.GetFullPath(root));
        if (!WindowsSessionFile.SafeAncestors(root, true)) return ReadStreams(Array.Empty<Stream>(), now, cancellation);
        return ReadStreams(RecentFiles(root, now, cancellation), now, cancellation);
    }

    internal static IEnumerable<Stream> RecentFiles(string root, DateTimeOffset now, CancellationToken cancellation)
    {
        // A small extra margin tolerates local-day boundaries; event timestamps, not mtimes,
        // decide which bucket receives a delta.
        var cutoff = now.AddDays(-92);
        var candidates = new List<(string Path, DateTimeOffset Stamp)>();
        var directories = new Queue<(string Path, int Depth)>();
        directories.Enqueue((root, 0));
        int visited = 0, dirCount = 0;
        while (directories.TryDequeue(out var item) && dirCount++ < MaxDirectories && visited < MaxEntries)
        {
            cancellation.ThrowIfCancellationRequested();
            if (!WindowsSessionFile.SafeAncestors(item.Path, true)) continue;
            try
            {
                foreach (var path in Directory.EnumerateFileSystemEntries(item.Path))
                {
                    cancellation.ThrowIfCancellationRequested();
                    if (++visited > MaxEntries) break;
                    try
                    {
                        var attrs = File.GetAttributes(path);
                        if ((attrs & FileAttributes.ReparsePoint) != 0) continue;
                        if ((attrs & FileAttributes.Directory) != 0)
                        {
                            if (item.Depth < MaxDepth && directories.Count < MaxDirectories) directories.Enqueue((path, item.Depth + 1));
                            continue;
                        }
                        if (!WindowsSessionFile.TryNormalize(root, path, out var actual)) continue;
                        DateTimeOffset stamp = File.GetLastWriteTimeUtc(actual);
                        if (stamp < cutoff) continue;
                        candidates.Add((actual, stamp));
                        candidates.Sort((a,b) => b.Stamp.CompareTo(a.Stamp));
                        if (candidates.Count > MaxFiles) candidates.RemoveAt(candidates.Count - 1);
                    }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }

        var seen = new HashSet<WindowsSessionFile.Identity>();
        foreach (var candidate in candidates)
        {
            cancellation.ThrowIfCancellationRequested();
            FileStream? stream;
            WindowsSessionFile.Identity id;
            try { stream = WindowsSessionFile.Open(root, candidate.Path, out id); }
            catch (IOException) { continue; }
            catch (UnauthorizedAccessException) { continue; }
            using (stream)
            {
                if (stream is not null && seen.Add(id)) yield return stream;
            }
        }
    }

    /// <summary>Pure bounded parser for already-verified, seekable streams; callers own the streams.</summary>
    public static TokenHistory ReadStreams(IEnumerable<Stream> streams, DateTimeOffset now,
        CancellationToken cancellation, TimeZoneInfo? zone = null)
    {
        zone ??= TimeZoneInfo.Local;
        var lastDay = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(now, zone).DateTime);
        var firstDay = lastDay.AddDays(-89);
        var totals = new Dictionary<DateOnly, long?>();
        var sessions = new HashSet<string>(StringComparer.Ordinal);
        cancellation.ThrowIfCancellationRequested();
        int budget=MaxTotalBytes;
        foreach (var stream in streams.Take(MaxFiles))
        {
            cancellation.ThrowIfCancellationRequested();
            try {
                if(!stream.CanRead||!stream.CanSeek)continue;
                long length=stream.Length;
                long estimate=Math.Min(length,MaxLineBytes)+Math.Min(length,MaxTailBytes)+1;
                if(estimate>budget)break;
                budget-=(int)estimate;
                ParseFile(stream, now, zone, firstDay, lastDay, totals, sessions, cancellation);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
        cancellation.ThrowIfCancellationRequested();
        return new(Enumerable.Range(0, 90).Select(n => firstDay.AddDays(n))
            .Select(day => new TokenHistoryDay(day, totals.TryGetValue(day, out var value) ? value : null))
            .ToArray());
    }

    internal static byte[] ReadAt(Stream stream, long start, int count, CancellationToken cancellation)
    {
        stream.Position = start;
        var bytes = new byte[count];
        int read = 0;
        while (read < count)
        {
            cancellation.ThrowIfCancellationRequested();
            int n = stream.Read(bytes, read, count - read);
            if (n == 0) break;
            read += n;
        }
        return read == count ? bytes : bytes[..read];
    }

    private static JsonElement Get(JsonElement obj, string field) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(field, out var value) ? value : default;
    private static bool Is(JsonElement obj, string key, string expected) =>
        Get(obj, key).ValueKind == JsonValueKind.String && Get(obj, key).GetString() == expected;

    private static bool TryRootHeader(ReadOnlyMemory<byte> line, DesktopTurnScope scope, out string id, out bool potentiallyFresh)
    {
        id = ""; potentiallyFresh = false;
        try
        {
            using var doc = JsonDocument.Parse(line, new JsonDocumentOptions { MaxDepth = 48 });
            var root = doc.RootElement;
            if (!Is(root, "type", "session_meta")) return false;
            var payload = Get(root, "payload");
            scope.Classify(payload);
            if(scope.Excluded)return false;
            var session = Get(payload, "id");
            var source = Get(payload, "source");
            // A source object can represent a subagent; do not count it again as a root.
            if (source.ValueKind != JsonValueKind.String || session.ValueKind != JsonValueKind.String) return false;
            var sourceName = source.GetString();
            var sessionName = session.GetString();
            if (string.IsNullOrWhiteSpace(sourceName) || sourceName.Contains("subagent", StringComparison.OrdinalIgnoreCase) ||
                string.IsNullOrWhiteSpace(sessionName) || sessionName.Length > 256) return false;
            id = sessionName;
            potentiallyFresh = Get(payload, "forked_from_id").ValueKind is JsonValueKind.Undefined or JsonValueKind.Null
                && Get(payload, "parent_thread_id").ValueKind is JsonValueKind.Undefined or JsonValueKind.Null;
            return true;
        }
        catch (JsonException) { return false; }
    }

    private static void Add(Dictionary<DateOnly,long?> totals, DateOnly day, long value)
    {
        if (value < 0) return;
        if (!totals.TryGetValue(day, out var old)) totals[day] = value;
        else if (old is long known)
        {
            try { totals[day] = checked(known + value); }
            catch (OverflowException) { totals[day] = null; }
        }
    }

    private static void ParseFile(Stream stream, DateTimeOffset now, TimeZoneInfo zone, DateOnly firstDay, DateOnly lastDay,
        Dictionary<DateOnly,long?> totals, HashSet<string> sessions, CancellationToken cancellation)
    {
        if (!stream.CanRead || !stream.CanSeek) return;
        long end = stream.Length;
        if (end <= 0) return;
        var header = ReadAt(stream, 0, (int)Math.Min(end, MaxLineBytes), cancellation);
        int headerEnd = Array.IndexOf(header, (byte)10);
        var scope=new DesktopTurnScope();
        if (headerEnd <= 0 || !TryRootHeader(header.AsMemory(0, headerEnd), scope, out var id, out bool fresh) || !sessions.Add(id)) return;

        long start = Math.Max(0, end - MaxTailBytes);
        if (start != 0) fresh = false;
        bool partialLine = start > 0 && ReadAt(stream, start - 1, 1, cancellation) is [not 10];
        var tail = ReadAt(stream, start, (int)(end - start), cancellation);
        int pos = partialLine ? Array.IndexOf(tail, (byte)10) + 1 : 0;
        if (partialLine && pos == 0) return;
        TokenUsage? previous = null;
        DateTimeOffset? previousStamp = null;
        bool childScope = false, sawRootStart = false, gap = false;
        while (pos < tail.Length)
        {
            cancellation.ThrowIfCancellationRequested();
            int length = tail.AsSpan(pos).IndexOf((byte)10);
            if (length < 0) break; // incomplete last record
            var line = tail.AsMemory(pos, length);
            pos += length + 1;
            if (length == 0) continue;
            if (length >= MaxLineBytes)
            {
                gap = true; fresh = false;
                continue;
            }
            try
            {
                using var doc = JsonDocument.Parse(line, new JsonDocumentOptions { MaxDepth = 48 });
                var root = doc.RootElement;
                var p = Get(root,"payload");
                var type=QuotaJson.Text(root,"type");
                if(type is not ("event_msg" or "turn_context"))continue;
                if(!scope.Accepts(type,p)){childScope=true;fresh=false;previous=null;continue;}
                if(type!="event_msg")continue;
                if (Is(p,"type","task_started"))
                {
                    var turn = Get(p,"turn_id"); var rootTurn = Get(p,"root_turn_id");
                    if (turn.ValueKind == JsonValueKind.String && rootTurn.ValueKind == JsonValueKind.String)
                    {
                        sawRootStart = true;
                        if(childScope)previous=null;
                        childScope=false;
                    }
                    else
                    {
                        fresh=false;
                        if(rootTurn.ValueKind==JsonValueKind.String){childScope=true;previous=null;}
                    }
                    continue;
                }
                if (!Is(p,"type","token_count")||childScope) continue;
                var info = Get(p,"info");
                var total = Get(info,"total_token_usage");
                // Rate-limit-only events do not invalidate a known cumulative baseline.
                if (total.ValueKind is JsonValueKind.Undefined or JsonValueKind.Null) continue;
                var ts = Get(root,"timestamp");
                if (ts.ValueKind != JsonValueKind.String ||
                    !DateTimeOffset.TryParse(ts.GetString(),CultureInfo.InvariantCulture,DateTimeStyles.AssumeUniversal,out var stamp) ||
                    stamp > now || (previousStamp is DateTimeOffset lastStamp && stamp < lastStamp) ||
                    !TokenUsage.TryRead(total,out var current))
                {
                    previous = null; fresh = false;
                    continue;
                }

                var last = Get(info,"last_token_usage");
                var old = previous;
                bool requireLast = gap; gap = false;
                previous = current;
                previousStamp = stamp;
                bool initial = fresh && sawRootStart && old is null;
                fresh = false;
                TokenUsage delta;
                if (old is TokenUsage baseline)
                {
                    if (!current.TryDelta(baseline,out delta) || delta.Total == 0) continue;
                    // If the last usage is supplied, it must correspond to the increase.
                    // A mismatch can be a missing intervening record, so date assignment
                    // would not be justified (notably across midnight).
                    if ((requireLast || last.ValueKind is not (JsonValueKind.Undefined or JsonValueKind.Null)) &&
                        (!TokenUsage.TryRead(last,out var l) || l != delta)) continue;
                }
                else
                {
                    if (!initial || !TokenUsage.TryRead(last,out var l) || l != current) continue;
                    delta = current;
                }

                var day = DateOnly.FromDateTime(TimeZoneInfo.ConvertTime(stamp,zone).DateTime);
                if (day >= firstDay && day <= lastDay) Add(totals, day, delta.Total);
            }
            catch (JsonException) { gap = true; fresh = false; }
        }
    }
}


public sealed record TokenChartOptions(int Days=7,bool Weekly=false,string Style="bar")
{
    public TokenChartOptions Normalize()=>new(Days is 7 or 30 or 90?Days:7,Weekly,Style is "bar" or "line" or "combined"?Style:"bar");
}
public sealed record TokenChartBucket(DateOnly Start,DateOnly End,decimal? Total,int KnownDays,int Days);
public static class TokenChartModel
{
    public static IReadOnlyList<TokenChartBucket> Buckets(IReadOnlyList<TokenHistoryDay> days,int range,bool weekly)
    {
        int count=range is 7 or 30 or 90?range:7;
        var slice=days.TakeLast(count);
        DateOnly Key(TokenHistoryDay day)=>weekly?day.Day.AddDays(-(((int)day.Day.DayOfWeek+6)%7)):day.Day;
        return slice.GroupBy(Key).Select(g=>{
            var known=g.Where(d=>d.Tokens.HasValue).ToArray();
            return new TokenChartBucket(g.First().Day,g.Last().Day,known.Length==0?null:known.Sum(d=>(decimal)d.Tokens!.Value),
                known.Length,g.Count());
        }).ToArray();
    }
    public static IEnumerable<(int Start,int End)> Segments(IReadOnlyList<TokenChartBucket> buckets)
    {
        for(int i=1;i<buckets.Count;i++)
            if(buckets[i-1].Total.HasValue&&buckets[i].Total.HasValue)yield return (i-1,i);
    }
}
