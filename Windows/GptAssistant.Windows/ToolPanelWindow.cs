using System;
using System.Linq;
using System.Windows;

namespace GptAssistant.Windows;

// Only independent utility panels opt into topmost. Passive pet/card layers
// retain their previous policies. Existing modal guard suspends this layer
// while app-native confirmations and file pickers run.
internal class ToolPanelWindow:Window
{
    private static int modalDepth;
    internal static bool ModalActive=>modalDepth>0;
    internal ToolPanelWindow()=>Topmost=!ModalActive;
    private static void Apply(bool topmost)
    {
        if(Application.Current is not {} app)return;
        foreach(var window in app.Windows.OfType<ToolPanelWindow>().ToArray())
            window.Topmost=topmost;
    }
    internal static IDisposable SuspendForModal()
    {
        modalDepth++;
        if(modalDepth==1)Apply(false);
        return new Scope();
    }
    private sealed class Scope:IDisposable
    {
        private bool disposed;
        public void Dispose()
        {
            if(disposed)return;
            disposed=true;
            if(--modalDepth==0)Apply(true);
        }
    }
}
