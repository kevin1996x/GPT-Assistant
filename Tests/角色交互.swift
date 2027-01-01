
// Only linked into the temporary test build, in the same file as MotionPanel.
extension MotionPanel {
    func checkInteractions(_ out:URL,canvas:NSRect){
        precondition(panel.alphaValue==0 && panel.ignoresMouseEvents)
        let center=PetAnchor.spriteCenter(canvas)
        let name=profile.rawValue
        guard let atlas=atlas else{fatalError("Missing \(name)")}
        let poses=[(3,0),(3,2),(3,5),(4,3),(6,4),(6,5),(7,3),(8,4)]
        var probe=MotionClock(atlas.sheet,greet:false)
        func expect(_ t:Double,_ r:Int?){
            let frame=probe.frame(t,visible:true)
            precondition(frame?.row==r,"\(name) expected \(String(describing:r)) at \(t)")
            if let frame=frame {precondition(atlas.cell(frame)?.isValid==true)}
        }
        probe.receive(.start("one"),at:0)
        expect(0,7);expect(8.34,8);expect(10.22,7)
        probe.receive(.ask("one"),at:11);expect(11,6)
        precondition(probe.frame(18,visible:true)==Pose(row:6,column:4))
        probe.receive(.reply("one"),at:20);expect(20,7)
        probe.receive(.end("one",false),at:22);expect(22,4);expect(28,nil)
        probe.receive(.start("two"),at:30);probe.receive(.end("two",true),at:31)
        expect(31,5);expect(37,nil)
        probe.receive(.start("three"),at:38);probe.receive(.cancel("three"),at:39);expect(39,nil)
        // Exercise the live, invisible panel and its per-pose hit masks.
        panel.setFrameOrigin(NSPoint(x:400,y:320))
        panel.orderFrontRegardless()
        var checked=0,changed=0
        var hitTime=0.0,staticTime=0.0
        for (r,j) in poses {
            stage.image=atlas.cell(Pose(row:r,column:j))
            for dy:CGFloat in [-86,-74,0,75] {
                let pt=NSPoint(x:panel.frame.midX,y:panel.frame.midY+dy)
                precondition(contains(pt)==(dy==0),"\(name) frame \(r),\(j) dy=\(dy)")
            }
            for x in stride(from:-60,through:60,by:6) {
                for y in stride(from:-60,through:60,by:6){
                    let p=NSPoint(x:panel.frame.midX+CGFloat(x),y:panel.frame.midY+CGFloat(y))
                    let u=NSPoint(x:center.x+CGFloat(x),y:center.y+CGFloat(y))
                    let t=ProcessInfo.processInfo.systemUptime
                    let dynamic=contains(p)!
                    let mid=ProcessInfo.processInfo.systemUptime
                    hitTime+=mid-t
                    let still=PetSilhouette.contains(u,in:canvas,profile:profile)
                    staticTime+=ProcessInfo.processInfo.systemUptime-mid
                    if dynamic != still {
                        var gesture=PetClick()
                        precondition(!gesture.handle(.leftMouseDown,point:p,time:0,control:false,hit:dynamic))
                        precondition(gesture.pressedOnPet==dynamic)
                        precondition(!gesture.handle(.leftMouseDragged,point:u,time:0.2,control:false,hit:still))
                        precondition(gesture.pressedOnPet==dynamic)
                        precondition(!gesture.handle(.leftMouseUp,point:p,time:1,control:false,hit:dynamic))
                        precondition(!gesture.pressedOnPet)
                        changed+=1
                    }
                    checked+=1
                }
            }
        }
        panel.orderOut(nil)
        precondition(contains(.zero)==nil && changed>0)
        var click=PetClick()
        func event(_ e:NSEvent.EventType,_ x:CGFloat,_ y:CGFloat,_ t:Double,_ ctrl:Bool=false)->Bool{
            let pt=NSPoint(x:center.x+x,y:center.y+y)
            return click.handle(e,point:pt,time:t,control:ctrl,hit:PetSilhouette.contains(pt,in:canvas,profile:profile))
        }
        for (x,y,ctrl,seconds,hit):(CGFloat,CGFloat,Bool,Double,Bool) in [
            (0,0,false,0.2,true),(0,0,true,0.1,false),(0,0,false,1,false),
            (-85,-85,false,0.1,false),(20,-85,false,0.15,false),(-57,58,false,0.1,false)] {
            precondition(!event(.leftMouseDown,x,y,0,ctrl))
            precondition(event(.leftMouseUp,x,y,seconds,ctrl)==hit)
        }
        precondition(!event(.leftMouseDown,0,0,0))
        precondition(!event(.leftMouseDragged,12,0,0.1))
        precondition(!event(.leftMouseUp,0,0,0.2))
        precondition(!event(.leftMouseDown,0,0,0))
        precondition(!event(.leftMouseUp,0,0,0.2,true))
        precondition(!PetSilhouette.contains(center,in:.zero,profile:profile))
        print("PASS \(name) task phases, hold, click/drag, \(checked) mask probes, \(changed) differ from idle")
        print("SAMPLE",name,checked,"dynamic ms",hitTime*1000,"idle ms",staticTime*1000)
        checkCompact(out)
    }

    private func checkCompact(_ dir:URL){
        let when=Date().timeIntervalSince1970
        let plan=Limits(limit_id:"codex",plan_type:"plus",
           primary:WindowQuota(used_percent:60,window_minutes:300,resets_at:when+7380),
           secondary:WindowQuota(used_percent:81,window_minutes:10080,resets_at:when+96200))
        let sample=Sample(stamp:when,quota:plan,id:"compact-test",finished:when)
        let strip=NSView(frame:NSRect(x:0,y:0,width:600,height:100))
        let window=NSPanel(contentRect:strip.bounds,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.isOpaque=false;window.backgroundColor = .clear;window.contentView=strip
        let key=AppearanceMode.key,previous=prefs.string(forKey:key)
        defer{prefs.set(previous,forKey:key)}
        for i in 0...1 {
            let center=NSPoint(x:i==0 ? 306:1430,y:118.5)
            let p=Placement.nextTo(center,visible:NSRect(x:0,y:95,width:1736,height:993))
            precondition(p.frame.height==compactHeight && p.side==(i==0 ? 1 : -1))
            let card=Card(frame:NSRect(origin:NSPoint(x:10+i*299,y:12),size:p.frame.size))
            prefs.set(i==0 ? "light":"dark",forKey:key)
            card.preferences=prefs
            card.configure(sample,placement:p)
            strip.addSubview(card)
            precondition(card.profile==profile && strip.bounds.contains(card.frame))
            let label=card.accessibilityLabel() ?? ""
            precondition(label.contains("剩余 40%") && label.contains("剩余 19%"))
            let menu=card.appearanceMenu()
            precondition(menu.items[1].title=="珍珠白" && menu.items[2].title=="雾紫夜")
            precondition(card.style==(i==0 ? .pearl:.violet))
        }
        let bitmap=strip.bitmapImageRepForCachingDisplay(in:strip.bounds)!
        strip.cacheDisplay(in:strip.bounds,to:bitmap)
        try! bitmap.representation(using:.png,properties:[:])!.write(to:dir.appendingPathComponent(profile.rawValue+"-双栏.png"))
        print("PASS \(profile.rawValue) restored profile, compact cards, light/dark and accessibility")
    }
}
