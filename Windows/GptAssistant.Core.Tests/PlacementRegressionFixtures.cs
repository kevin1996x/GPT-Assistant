using System;
using System.Collections.Generic;
using GptAssistant.Windows;

internal static class PlacementRegressionFixtures
{
    public static void Run(Action<bool,string> check)
    {
        var work=new PixelRect(0,0,1920,1040);
        var pet=new PixelRect(1600,780,1740,930);
        var probe=PlacementPolicy.HeadProbe(pet);
        var head=PlacementPolicy.PlaceAvoidingProbe(work,pet,326,218,false,10);
        check(head is PixelRect h&&h.Bottom<=probe.Top&&!h.Intersects(pet),"initial clear head");
        var side=PlacementPolicy.PlaceAvoidingProbe(work,pet,326,218,true,10);
        check(side is PixelRect s&&!s.Intersects(probe)&&s!=head,"occupied side");
        var nonOverlappingWindows=new Dictionary<string,PixelRect>{
            ["update success"]=new(600,300,1300,620),["update failed"]=new(650,400,1320,700),
            ["settings"]=new(10,20,500,600),["statistics"]=new(100,230,850,950),
            ["date"]=new(400,500,740,850),["menu"]=new(1500,940,1800,1020),
            ["system"]=new(0,0,1000,400),["pet overlay"]=pet,["own card"]=head!.Value};
        foreach(var pair in nonOverlappingWindows)
        {
            int count=0;
            var occupied=PlacementPolicy.SampleHeadOccupied(pet,p=>{count++;return pair.Value.Contains(p)?null:0x222222u;});
            check(!occupied&&count==21&&PlacementPolicy.PlaceAvoidingProbe(work,pet,326,218,occupied,10)==head,"nonoverlap "+pair.Key);
        }
        int reads=0;
        check(PlacementPolicy.SampleHeadOccupied(pet,p=>{reads++;return null;})&&reads==1,"unknown or foreign root immediately conservative");
        check(PlacementPolicy.SampleHeadOccupied(pet,p=>uint.MaxValue),"GDI failure conservative");
        int ix=0;
        check(PlacementPolicy.SampleHeadOccupied(pet,p=>ix++%2==0?0x222222u:0xf0f0f0u),"actual textured Codex message");
        int attempts=0;
        check(PlacementPolicy.HeadOccupied(false,()=>{attempts++;return false;})&&attempts==0,"permission off zero pixel reads");
        check(PlacementPolicy.HeadOccupied(true,()=>null),"unavailable verified target");
        for(int i=0;i<16;i++)
        {
            var observed=PlacementPolicy.SampleHeadOccupied(pet,p=>head.Value.Contains(p)?null:0x222222u);
            check(PlacementPolicy.PlaceAvoidingProbe(work,pet,326,218,observed,10)==head,"stable clear tick "+i);
        }

        var modal=new ModalInteraction();int extend=0,positions=0;
        void Tick(){if(!modal.Active)positions++;}
        foreach(var reason in new[]{"update check success","update check failed","download consent","verified download done","archive open failed","archive unsafe","privacy","settings","system picker"})
        {
            modal.Run(()=>{
                check(modal.Active,"modal "+reason);
                Tick();modal.Run(()=>{Tick();return true;},()=>extend++);Tick();
                return true;
            },()=>extend++);
            check(!modal.Active,"resume "+reason);
            Tick();
        }
        check(positions==9&&extend==18,"modal nested ticks pause and resume once closed");
        try{modal.Run<int>(()=>throw new InvalidOperationException("fixture"),()=>extend++);}
        catch(InvalidOperationException){}
        check(!modal.Active&&extend==19,"exception-safe modal close");
    }
}
