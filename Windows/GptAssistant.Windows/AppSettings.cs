using System;
using System.IO;
using System.Text.Json;
using Microsoft.Win32;
using GptAssistant.Core;

namespace GptAssistant.Windows;

internal sealed record StatisticsOptions
{
    public bool TaskTokens { get; init; }
    public bool DailyTokens { get; init; }
    public bool PlusExhaustions { get; init; }
    public bool ResetCredits { get; init; }
    public bool BillingDate { get; init; }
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
    public long LastUpdateCheckUnix { get; init; }
    public string? CodexCli { get; init; }
    public SubscriptionDate? BillingDate { get; init; }
    [System.Text.Json.Serialization.JsonIgnore]
    public StatisticsOptions EffectiveStatistics => Statistics with
    {
        TaskTokens=Statistics.TaskTokens && Privacy.Sessions,
        DailyTokens=Statistics.DailyTokens && Privacy.Sessions,
        PlusExhaustions=Statistics.PlusExhaustions && Privacy.Online,
        ResetCredits=Statistics.ResetCredits && Privacy.Online
    };
    private static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "GPT Assistant");
    public static AppSettings Load() => LoadFrom(Folder);
    internal static AppSettings LoadFrom(string folder)
    {
        string filePath=Path.Combine(folder,"settings.json");
        try
        {
            if (!File.Exists(filePath) || new FileInfo(filePath).Length > 32768) return new();
            var settings = JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(filePath)) ?? new();
            return settings with
            {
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
