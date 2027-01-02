using System;
using System.IO;
using System.Text.Json;
using System.Text;
using System.Linq;
using Microsoft.Win32;
using GptAssistant.Core;

namespace GptAssistant.Windows;

// Keep settings and public-cache reads strictly bounded on the same opened
// file. A concurrent size change or a reparse target is rejected.
internal static class BoundedLocalText
{
    internal static string? Read(string path,int maximum)
    {
        try
        {
            var attributes=File.GetAttributes(path);
            if((attributes&(FileAttributes.ReparsePoint|FileAttributes.Directory))!=0)return null;
            using var stream=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read);
            if(stream.Length>maximum)return null;
            var bytes=new byte[(int)stream.Length];
            stream.ReadExactly(bytes);
            if(stream.ReadByte()!=-1)return null;
            int offset=bytes.AsSpan().StartsWith(new byte[]{0xef,0xbb,0xbf})?3:0;
            return new UTF8Encoding(false,true).GetString(bytes,offset,bytes.Length-offset);
        }
        catch{return null;}
    }
}
internal static class StatisticsLabels
{
    public const string PlusCount="Plus 5 小时触底次数";
    public const string PlusUsage="Plus 5 小时触底用量";
    public const string Reference="统计基于本机可读取的记录，可能存在遗漏或估算偏差，仅供参考，不代表官方准确用量及套餐扣减。";
}
internal sealed record StatisticsOptions
{
    public bool TaskTokens { get; init; }
    public bool DailyTokens { get; init; }
    public bool PlusExhaustions { get; init; }
    public bool PlusWindowUsage { get; init; }
    public bool TokenDetails { get; init; }
    public bool ResetCredits { get; init; }
    public bool BillingDate { get; init; }
    public bool ResetNotices { get; init; }
    internal StatisticsOptions RevocationsOnly(StatisticsOptions requested)=>new()
    {
        TaskTokens=TaskTokens&&requested.TaskTokens,DailyTokens=DailyTokens&&requested.DailyTokens,
        PlusExhaustions=PlusExhaustions&&requested.PlusExhaustions,PlusWindowUsage=PlusWindowUsage&&requested.PlusWindowUsage,
        TokenDetails=TokenDetails&&requested.TokenDetails,ResetCredits=ResetCredits&&requested.ResetCredits,
        BillingDate=BillingDate&&requested.BillingDate,ResetNotices=ResetNotices&&requested.ResetNotices
    };
    // Ignore the legacy manual IP checkbox; the feature requires fresh consent each query.
}

internal sealed record AppSettings
{
    public PrivacyOptions Privacy { get; init; } = new();
    public StatisticsOptions Statistics { get; init; } = new();
    // Null means the legacy TaskTokens switch: only estimated speed migrates.
    public TokenDisplayOptions? TaskCard {get;init;}
    [System.Text.Json.Serialization.JsonIgnore]
    public TokenDisplayOptions CardDisplay=>TaskCard??new(Speed:Statistics.TaskTokens);
    [System.Text.Json.Serialization.JsonIgnore]
    public TokenDisplayOptions EffectiveCardDisplay=>Privacy.Sessions?CardDisplay:new();
    public TokenChartOptions TokenChart { get; init; } = new();
    public int PlusAverageDays {get;init;}=7;
    public string Profile { get; init; } = "remielle";
    public string Theme { get; init; } = "system";
    public CardTriggerSettings CardTriggers { get; init; } = new();
    public bool Floating { get; init; } = true;
    public string RuntimeMode { get; init; } = RunMode.Independent;
    public bool AutoCheckUpdates { get; init; }
    public bool OpenAIStatusReminders { get; init; }
    public bool ResetNoticeQueryAuthorized { get; init; }
    public int ResetNoticeQueryConsentVersion { get; init; }
    [System.Text.Json.Serialization.JsonIgnore]
    public bool EffectiveResetNoticeQuery=>ResetNoticeManualConsent.Granted(ResetNoticeQueryAuthorized,ResetNoticeQueryConsentVersion);
    public long LastUpdateCheckUnix { get; init; }
    public string? CodexCli { get; init; }
    public SubscriptionDate? BillingDate { get; init; }
    // Display-only preference: independent of the statistics module, session
    // permission, online quota and numeric Token collection.
    public bool ShowBillingDateOnCard {get;init;}=true;
    [System.Text.Json.Serialization.JsonIgnore]
    public SubscriptionDate? CardBillingDate=>ShowBillingDateOnCard&&BillingDate is {IsValid:true} date?date:null;
    [System.Text.Json.Serialization.JsonIgnore]
    public StatisticsOptions EffectiveStatistics => Statistics with
    {
        TaskTokens=Statistics.TaskTokens && Privacy.Sessions,
        DailyTokens=Statistics.DailyTokens && Privacy.Sessions,
        PlusExhaustions=Statistics.PlusExhaustions && Privacy.Online,
        PlusWindowUsage=Statistics.PlusWindowUsage && Privacy.Online && Privacy.Sessions,
        TokenDetails=Statistics.TokenDetails && Privacy.Sessions,
        ResetCredits=Statistics.ResetCredits && Privacy.Online
    };
    private static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "GPT Assistant");
    public static AppSettings Load() => LoadFrom(Folder);
    internal static AppSettings LoadFrom(string folder)
    {
        string filePath=Path.Combine(folder,"settings.json");
        try
        {
            if(BoundedLocalText.Read(filePath,32768) is not string json)return new();
            var settings = JsonSerializer.Deserialize<AppSettings>(json) ?? new();
            using var parsed=JsonDocument.Parse(json);
            var grants=parsed.RootElement.EnumerateObject().Where(p=>p.NameEquals(nameof(ResetNoticeQueryAuthorized))).ToArray();
            var versions=parsed.RootElement.EnumerateObject().Where(p=>p.NameEquals(nameof(ResetNoticeQueryConsentVersion))).ToArray();
            bool validManual=grants.Length==1&&grants[0].Value.ValueKind==JsonValueKind.True&&versions.Length==1&&
                versions[0].Value.ValueKind==JsonValueKind.Number&&versions[0].Value.TryGetInt32(out var consentVersion)&&
                consentVersion==ResetNoticeManualConsent.Version;
            return settings with
            {
                ResetNoticeQueryAuthorized=validManual,
                ResetNoticeQueryConsentVersion=validManual?ResetNoticeManualConsent.Version:0,
                Privacy = settings.Privacy ?? new(),
                Statistics = settings.Statistics ?? new(),
                TokenChart=(settings.TokenChart??new()).Normalize(),
                PlusAverageDays=settings.PlusAverageDays is 7 or 30 or 60 or 90?settings.PlusAverageDays:7,
                CardTriggers = (settings.CardTriggers ?? new()).Normalize(),
                RuntimeMode = RunMode.Normalize(settings.RuntimeMode),
                Profile = Profiles.Valid(settings.Profile) ? settings.Profile : "remielle",
                BillingDate = settings.BillingDate is {IsValid:true} ? settings.BillingDate : null,
                Theme = settings.Theme is "system" or "light" or "dark" ? settings.Theme : "system"
            };
        }
        catch (Exception) { return new(); }
    }

    public bool Save() => SaveIn(Folder);
    internal bool SaveIn(string folder)
    {
        string filePath=Path.Combine(folder,"settings.json");
        try
        {
            Directory.CreateDirectory(folder);
            var temp = Path.Combine(folder, Guid.NewGuid().ToString("N") + ".tmp");
            try
            {
                File.WriteAllText(temp, JsonSerializer.Serialize(this));
                File.Move(temp, filePath, true);
                return true;
            }
            finally { if (File.Exists(temp)) File.Delete(temp); }
        }
        catch (Exception) { return false; }
    }
}

internal static class Profiles
{
    public static readonly (string Id, string Name)[] All =
    {
        ("remielle", "小蕾米"), ("a", "小白 A · 轻盈立绘"), ("b2", "小白 B · 浅雾紫站姿"), ("seat", "小白 C · 托腮坐姿")
    };
    public static bool Valid(string id) => Array.Exists(All, p => p.Id == id);
    public static string CardLabel(string id) => id == "remielle" || !Valid(id) ? "小蕾米" : "小白";
}

internal static class StartupPreference
{
    private const string Entry = "GPT Assistant for Windows";
    private const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run";

    private static string? ExpectedCommand()
    {
        var executable = Environment.ProcessPath;
        if (executable is null || !Path.IsPathFullyQualified(executable) ||
            !string.Equals(Path.GetFileName(executable), "GptAssistant.Windows.exe", StringComparison.OrdinalIgnoreCase))
            return null;
        return "\"" + executable + "\"";
    }

    public static bool Enabled()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(Key);
            return ExpectedCommand() is string command && string.Equals(key?.GetValue(Entry) as string, command, StringComparison.OrdinalIgnoreCase);
        }
        catch { return false; }
    }

    // Only the app's own exact quoted portable executable command may be
    // migrated, and only after the user explicitly confirms the old value.
    internal static bool IsOwnOtherCommand(string? existing,string? current)
    {
        if(string.IsNullOrEmpty(existing)||string.IsNullOrEmpty(current)||string.Equals(existing,current,StringComparison.OrdinalIgnoreCase)||
            existing.Length<3||existing[0]!='"'||existing[^1]!='"')return false;
        string path=existing[1..^1];
        return !path.Contains('"')&&Path.IsPathFullyQualified(path)&&!path.StartsWith(@"\",StringComparison.Ordinal)&&!path.StartsWith("/",StringComparison.Ordinal)&&
            string.Equals(Path.GetFileName(path),"GptAssistant.Windows.exe",StringComparison.OrdinalIgnoreCase);
    }
    public static string? PreviousOwnCommand()
    {
        try
        {
            using var key=Registry.CurrentUser.OpenSubKey(Key);
            var existing=key?.GetValue(Entry) as string;
            return IsOwnOtherCommand(existing,ExpectedCommand())?existing:null;
        }
        catch{return null;}
    }
    public static bool Set(bool enabled,string? confirmedPrevious=null)
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(Key);
            var command = ExpectedCommand();
            if (key is null || command is null) return false;
            var existing = key.GetValue(Entry) as string;
            if (existing is not null && !string.Equals(existing, command, StringComparison.OrdinalIgnoreCase)&&
                !(enabled&&string.Equals(existing,confirmedPrevious,StringComparison.Ordinal)&&IsOwnOtherCommand(existing,command)))return false;
            if (enabled) key.SetValue(Entry, command, RegistryValueKind.String);
            else if (existing is not null) key.DeleteValue(Entry, false);
            return Enabled() == enabled;
        }
        catch { return false; }
    }
}
