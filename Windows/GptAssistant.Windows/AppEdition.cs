using System;
using GptAssistant.Core;
namespace GptAssistant.Windows;

internal static class AppEdition
{
#if REMIMATE_LITE
    internal static bool Lite=>true;
#else
    internal static bool Lite=>false;
#endif
    internal static string Label=>Lite?"轻量版（需 .NET 10 Desktop Runtime x64）":"完整版（自带运行时）";
    internal static UpdatePlatform Platform
    {
        get
        {
            var architecture=WindowsUpdateTrust.Platform;
            if(!Lite)return architecture;
            return architecture==UpdatePlatform.WindowsX64?UpdatePlatform.WindowsX64Lite:throw new PlatformNotSupportedException("Lite supports x64 only");
        }
    }
}
