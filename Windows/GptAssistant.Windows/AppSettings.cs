using System;
using System.IO;
using System.Text.Json;
using Microsoft.Win32;
using GptAssistant.Core;

namespace GptAssistant.Windows;

internal sealed record AppSettings
{
    public PrivacyOptions Privacy { get; init; } = new();
    public string Profile { get; init; } = "remielle";
    public string Theme { get; init; } = "system";
    public bool Motion { get; init; } = true;
    public CardTriggerSettings CardTriggers { get; init; } = new();
    public bool Floating { get; init; } = true;
    public string? CodexCli { get; init; }
    private static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "GPT Assistant");
    private static readonly string FilePath = Path.Combine(Folder, "settings.json");

    public static AppSettings Load()
    {
        try
        {
            if (!File.Exists(FilePath) || new FileInfo(FilePath).Length > 32768) return new();
            var settings = JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(FilePath)) ?? new();
            return settings with
            {
                Privacy = settings.Privacy ?? new(),
                CardTriggers = (settings.CardTriggers ?? new()).Normalize(),
                Profile = Profiles.Valid(settings.Profile) ? settings.Profile : "remielle",
                Theme = settings.Theme is "system" or "light" or "dark" ? settings.Theme : "system"
            };
        }
        catch (Exception) { return new(); }
    }

    public bool Save()
    {
        try
        {
            Directory.CreateDirectory(Folder);
            var temp = Path.Combine(Folder, Guid.NewGuid().ToString("N") + ".tmp");
            try
            {
                File.WriteAllText(temp, JsonSerializer.Serialize(this));
                File.Move(temp, FilePath, true);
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
    public static string Label(string id) => Array.Find(All, p => p.Id == id).Name ?? "小蕾米";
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

    public static bool Set(bool enabled)
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey(Key);
            var command = ExpectedCommand();
            if (key is null || command is null) return false;
            var existing = key.GetValue(Entry) as string;
            if (existing is not null && !string.Equals(existing, command, StringComparison.OrdinalIgnoreCase)) return false;
            if (enabled) key.SetValue(Entry, command, RegistryValueKind.String);
            else if (existing is not null) key.DeleteValue(Entry, false);
            return Enabled() == enabled;
        }
        catch { return false; }
    }
}
