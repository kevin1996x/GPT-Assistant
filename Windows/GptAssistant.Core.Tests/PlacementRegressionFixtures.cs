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

        // Date raises the card from 218 to 236 DIPs (290 with three metrics).
        // Simulate physical desktop work area excluding a 48px bottom taskbar.
        var dateWork=new PixelRect(0,0,1024,552);
        var datePet=new PixelRect(850,390,990,540);
        var dateProbe=PlacementPolicy.HeadProbe(datePet);
        bool dateSafe(PixelRect? candidate,int height)=>candidate is PixelRect bounds&&bounds.Width==326&&bounds.Height==height&&
            dateWork.Contains(bounds)&&!bounds.Intersects(datePet)&&!bounds.Intersects(dateProbe);
        check(dateSafe(PlacementPolicy.PlaceFullCard(dateWork,datePet,326,236,true,false,10),236),"date clear-probe fits full native card");
        foreach(bool probeOccupied in new[]{PlacementPolicy.HeadOccupied(true,()=>true),PlacementPolicy.HeadOccupied(true,()=>null),
            PlacementPolicy.HeadOccupied(false,()=>throw new Exception("probe read while denied"))})
        foreach(int newHeight in new[]{236,290})
        {
            var placed=PlacementPolicy.PlaceFullCard(dateWork,datePet,326,newHeight,true,probeOccupied,10);
            check(dateSafe(placed,newHeight)&&placed is PixelRect bounds&&bounds.Right<=datePet.Left,"date occupied/unknown native side full height");
        }
        var crampedWork=new PixelRect(0,0,700,255);
        var crampedPet=new PixelRect(550,110,690,250);
        check(PlacementPolicy.PlaceFullCard(crampedWork,crampedPet,326,218,true,true,10) is {Height:218},"base-height native side fits");
        check(PlacementPolicy.PlaceFullCard(crampedWork,crampedPet,326,236,true,true,10)==null,"date-height impossible native side hides whole card");
        // Entry point must reject the legacy independent fallback's clipped rectangle.
        PixelRect? independent=PlacementPolicy.PlaceFullCard(crampedWork,crampedPet,326,236,false,false,10);
        check(independent is null,"date height impossible independent side hides whole card rather than 235px clamp");
        check(PlacementPolicy.PlaceFullCard(crampedWork,crampedPet,326,218,false,false,10)==PlacementPolicy.Place(crampedWork,crampedPet,326,218,false,10),"old height independent placement remains unchanged");
        check(PlacementPolicy.PlaceFullCard(dateWork,datePet,326,236,false,false,10)==PlacementPolicy.Place(dateWork,datePet,326,236,false,10),"normal date independent placement remains unchanged");
        check(PlacementPolicy.PlaceFullCard(crampedWork,null,326,236,false,false,10)==null,"manual no-pet date card won't shrink");
        var congested=new PixelRect(0,0,400,280);var centerPet=new PixelRect(80,60,320,260);
        check(PlacementPolicy.PlaceFullCard(congested,centerPet,326,236,false,false,10)==null,"do not overlap pet when full sized independent card has no safe position");
        check(PlacementPolicy.PlaceFullCard(new PixelRect(-800,0,0,255),null,326,236,false,false,10)==null,"offset monitor taskbar constraint");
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
