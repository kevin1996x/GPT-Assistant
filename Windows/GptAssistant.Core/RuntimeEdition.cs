using System.Text.Json;

namespace GptAssistant.Core;

/// <summary>Distribution preflight in addition to signed archive and PE checks.
/// The runtime configuration must agree with the compile-time selected download.</summary>
public static class RuntimeEdition
{
    public static readonly string[] AppFiles=["GptAssistant.Windows.dll","GptAssistant.Core.dll","GptAssistant.Windows.deps.json","GptAssistant.Windows.runtimeconfig.json"];
    public static readonly string[] BundledFiles=["coreclr.dll","hostfxr.dll","hostpolicy.dll","System.Private.CoreLib.dll","PresentationFramework.dll","WindowsBase.dll"];
    public static void Validate(UpdatePlatform platform,byte[] configuration,IEnumerable<string> nonEmptyFiles)
    {
        bool lite=platform==UpdatePlatform.WindowsX64Lite;
        if(platform is not (UpdatePlatform.WindowsX64 or UpdatePlatform.WindowsArm64 or UpdatePlatform.WindowsX64Lite)||
            configuration.Length is <1 or >65536)throw new InvalidDataException("Invalid distribution runtime configuration");
        var files=nonEmptyFiles.ToHashSet(StringComparer.OrdinalIgnoreCase);
        if(!AppFiles.All(files.Contains)||(lite?BundledFiles.Any(files.Contains):!BundledFiles.All(files.Contains)))
            throw new InvalidDataException("Archive runtime edition mismatch");
        try
        {
            using var document=JsonDocument.Parse(configuration,new JsonDocumentOptions{MaxDepth=16});
            var options=document.RootElement.GetProperty("runtimeOptions");
            if(options.GetProperty("tfm").GetString()!="net10.0"||
                options.TryGetProperty(lite?"includedFrameworks":"frameworks",out _)||
                options.TryGetProperty("framework",out _))
                throw new InvalidDataException("Runtime edition metadata mismatch");
            var frameworks=options.GetProperty(lite?"frameworks":"includedFrameworks");
            if(frameworks.ValueKind!=JsonValueKind.Array||frameworks.GetArrayLength()!=2)throw new InvalidDataException("Runtime frameworks");
            var names=new HashSet<string>(StringComparer.Ordinal);
            foreach(var framework in frameworks.EnumerateArray())
            {
                string? name=framework.GetProperty("name").GetString();
                if(name is not ("Microsoft.NETCore.App" or "Microsoft.WindowsDesktop.App")||!names.Add(name)||
                   !Version.TryParse(framework.GetProperty("version").GetString(),out var version)||version.Major!=10)
                    throw new InvalidDataException("Required .NET 10 Desktop Runtime configuration");
            }
        }
        catch(Exception error) when(error is JsonException or KeyNotFoundException or InvalidOperationException or FormatException)
        {throw new InvalidDataException("Invalid runtime configuration",error);}
    }
}
