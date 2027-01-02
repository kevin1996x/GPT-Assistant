import Foundation
@main struct IndependentPlacementTests {
    static func main() {
        let screen=CGRect(x:0,y:40,width:1512,height:900)
        let pet=CGRect(x:1364,y:48,width:132,height:143)
        func place(_ pet:CGRect,_ screen:CGRect,_ obstacles:[CGRect]=[])->Placement? {
            Placement.independent(pet:pet,visible:screen,auxiliary:obstacles)
        }
        let result=place(pet,screen)!
        precondition(result.side==0 && !result.below && result.frame.minY>=pet.maxY,
                     "independent pet must prefer above when there is ample space")
        precondition(screen.insetBy(dx:7,dy:7).contains(result.frame) && !result.frame.intersects(pet))
        let elsewhere=CGRect(x:10,y:450,width:450,height:300)
        precondition(place(pet,screen,[elsewhere])==result,"unrelated modal must not side-jump")
        let overlapping=result.frame.insetBy(dx:10,dy:10)
        let fallback=place(pet,screen,[overlapping])!
        precondition(fallback.side != 0 && !fallback.frame.intersects(pet) && !fallback.frame.intersects(overlapping),
                     "only actual overlap triggers safe fallback")
        precondition(place(pet,screen,[])==result,"closing actual overlap returns above")
        let poseNearTop=CGRect(x:700,y:780,width:132,height:143)
        let nearTop=place(poseNearTop,screen)!
        precondition(nearTop.side != 0 && screen.contains(nearTop.frame) && !nearTop.frame.intersects(poseNearTop))
        let narrow=CGRect(x:0,y:0,width:320,height:630),narrowPet=CGRect(x:94,y:467,width:132,height:143)
        let below=place(narrowPet,narrow)!
        precondition(below.below && below.side==0 && below.frame.maxY<=narrowPet.minY,"below if top and both sides are unavailable")
        let tiny=CGRect(x:0,y:0,width:220,height:270)
        precondition(place(CGRect(x:40,y:60,width:132,height:143),tiny)==nil,"do not display offscreen or overlap pet")
        let other=screen.offsetBy(dx:-1512,dy:200),otherPet=pet.offsetBy(dx:-1512,dy:200)
        let otherResult=place(otherPet,other)!
        precondition(otherResult.frame==result.frame.offsetBy(dx:-1512,dy:200),"offset secondary screen")
        let expanded=result.addingSubscriptionDate(visible:screen,auxiliary:[],pet:pet,wanted:true)
        precondition(expanded.showsSubscriptionDate && expanded.frame.height==height+Placement.subscriptionDateRowHeight &&
                     expanded.frame.minY==result.frame.minY && expanded.pointer==result.pointer && !expanded.frame.intersects(pet),"above expands away from pet")
        precondition(result.addingSubscriptionDate(visible:screen,auxiliary:[],pet:pet,wanted:false)==result,"hidden date preserves exact old frame")
        let justAbove=CGRect(x:expanded.frame.minX,y:result.frame.maxY,width:expanded.frame.width,height:Placement.subscriptionDateRowHeight)
        precondition(result.addingSubscriptionDate(visible:screen,auxiliary:[justAbove],pet:pet,wanted:true)==result,"date-only overlap suppresses date not quota")
        let bottom=below.addingSubscriptionDate(visible:narrow,auxiliary:[],pet:narrowPet,wanted:true)
        precondition(bottom.showsSubscriptionDate && bottom.frame.maxY==below.frame.maxY && bottom.pointer==below.pointer,"below expands away from pet")
        let side=fallback.addingSubscriptionDate(visible:screen,auxiliary:[overlapping],pet:pet,wanted:true)
        precondition(side.showsSubscriptionDate && side.side==fallback.side && side.frame.midX==fallback.frame.midX &&
                     abs(side.frame.maxY-side.pointer!-(fallback.frame.maxY-fallback.pointer!))<0.1,"side date preserves absolute pointer")
        let compact=Placement(frame:CGRect(x:20,y:80,width:width+tip,height:compactHeight),below:false,pointer:38,side:-1)
        let compactWithDate=compact.addingSubscriptionDate(visible:screen,auxiliary:[],wanted:true)
        precondition(compactWithDate.showsSubscriptionDate && compactWithDate.baseHeight==compactHeight &&
                     compactWithDate.frame.height==compactHeight+Placement.subscriptionDateRowHeight,"compact date row uses compact base")
        let tight=CGRect(x:0,y:compact.frame.minY-7,width:320,height:compact.frame.height+14)
        precondition(compact.addingSubscriptionDate(visible:tight,auxiliary:[],wanted:true)==compact,"tiny screen suppresses row without moving quota")
        let center=CGPoint(x:1364,y:168.5)
        if let safeBase=Placement.safeNextTo(center,visible:screen) {
            let date=safeBase.addingSubscriptionDate(visible:screen,auxiliary:[],nativeMessageCenter:center,wanted:true)
            precondition(Placement.clearOfNativeMessage(date.frame,center:center) && screen.insetBy(dx:7,dy:7).contains(date.frame),"native avoidance preserved with date")
        }
        // Exact build44 user-reported Dock-side layout: original quota
        // rectangle is legal on a verified empty bottom strip, not visibleFrame.
        let physical=CGRect(x:0,y:0,width:1736,height:1133),reserved=CGRect(x:0,y:95,width:1736,height:993)
        let recordedCenter=CGPoint(x:1675,y:97.5)
        let recordedBase=Placement.safeNextTo(recordedCenter,visible:reserved,display:physical,dockStripClear:{_ in true})!
        precondition(recordedBase.frame==CGRect(x:1321,y:31,width:281,height:126) && !reserved.insetBy(dx:7,dy:7).contains(recordedBase.frame))
        let unchanged=recordedBase.addingSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:recordedCenter,wanted:true)
        precondition(unchanged==recordedBase,"unknown Dock geometry never expands")
        var examined:[CGRect]=[]
        let date=recordedBase.addingSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:recordedCenter,wanted:true,physical:physical,dockStripClear:{rect in
            examined.append(rect)
            let grid=Placement.dateDockProbePoints(expanded:rect,visible:reserved,physical:physical,dockSurfaces:[physical])!
            precondition(grid.count>100 && grid.count<=512 && grid.contains{$0.x>1500 && $0.y>30 && $0.y<80})
            return true
        })
        precondition(date.showsSubscriptionDate && date.frame==CGRect(x:1321,y:9,width:281,height:148) && date.side==recordedBase.side && examined==[date.frame])
        precondition(abs(date.frame.maxY-date.pointer!-(recordedBase.frame.maxY-recordedBase.pointer!))<0.1)
        precondition(Placement.clearOfNativeMessage(date.frame,center:recordedCenter))
        // Actual smaller Dock rectangle in the expanded span is rejected.
        let dockNow=CGRect(x:1480,y:0,width:160,height:88)
        precondition(Placement.dateDockProbePoints(expanded:date.frame,visible:reserved,physical:physical,dockSurfaces:[physical,dockNow])==nil)
        precondition(Placement.dateDockProbePoints(expanded:date.frame,visible:reserved,physical:physical,dockSurfaces:[])==nil)
        // A whole-screen surface does not mean its pixels are filled or free.
        // Require all bounded point hits. An interior Dock obstruction missed
        // by the original single point must suppress the optional date row.
        let blocked=recordedBase.addingSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:recordedCenter,wanted:true,physical:physical,dockStripClear:{rect in
            guard let grid=Placement.dateDockProbePoints(expanded:rect,visible:reserved,physical:physical,dockSurfaces:[physical]) else{return false}
            return grid.allSatisfy{!CGRect(x:1490,y:40,width:28,height:32).contains($0)}
        })
        precondition(blocked==recordedBase)
        let overlay=CGRect(x:1321,y:9,width:281,height:22)
        let protectedOverlay=recordedBase.addingSubscriptionDate(visible:reserved,auxiliary:[overlay],nativeMessageCenter:recordedCenter,wanted:true,physical:physical,dockStripClear:{_ in true})
        precondition(protectedOverlay==recordedBase,"date may not cover a real tool window or native message region")
        precondition(Placement.dateDockHitIsClear(number:0,layer:nil,dockLevel:20))
        precondition(Placement.dateDockHitIsClear(number:10,layer:3,dockLevel:20))
        precondition(Placement.dateDockHitIsClear(number:40,layer:-2147483603,dockLevel:20),"actual Finder desktop layer is verified below Dock")
        precondition(!Placement.dateDockHitIsClear(number:40,layer:nil,dockLevel:20),"same hit without layer evidence remains unknown")
        precondition(!Placement.dateDockHitIsClear(number:10,layer:20,dockLevel:20))
        precondition(!Placement.dateDockHitIsClear(number:10,layer:25,dockLevel:20))
        precondition(!Placement.dateDockHitIsClear(number:10,layer:nil,dockLevel:20))
        precondition(!Placement.dateDockHitIsClear(number:-1,layer:nil,dockLevel:20))
        // Build46's date fallback moved a card to a remote screen corner.
        // Unknown Dock proof must not authorize a detached or horizontal
        // card. Maintain the original safe anchor, revalidate fresh proof.
        let hoverUnknown=recordedBase.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:recordedCenter,wanted:true,physical:physical,dockStripClear:{_ in false})
        precondition(hoverUnknown==recordedBase && hoverUnknown.pointer != nil && !hoverUnknown.showsSubscriptionDate)
        let beforeHover=recordedBase.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:recordedCenter,wanted:true,physical:physical,dockStripClear:{_ in true})
        precondition(beforeHover==date)
        for i in 0..<30 {
            let next=recordedBase.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:recordedCenter,wanted:true,physical:physical,dockStripClear:{_ in true},previous:beforeHover)
            precondition(next==beforeHover && next.side==recordedBase.side && next.pointer != nil && next.baseHeight==sideHeight,"same clear Dock evidence/hover never moves anchored date")
            if i%5==0 {
                let unknown=recordedBase.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:recordedCenter,wanted:true,physical:physical,dockStripClear:{_ in false},previous:beforeHover)
                precondition(unknown==recordedBase,"invalidate unsafe growth, not the actual anchor")
            }
        }
        let realOverlap=recordedBase.preferredSubscriptionDate(visible:reserved,auxiliary:[overlay],nativeMessageCenter:recordedCenter,wanted:true,physical:physical,dockStripClear:{_ in true},previous:beforeHover)
        precondition(realOverlap==recordedBase,"actual date-only overlap invalidates sticky candidate, never moves remotely")
        let compactOnly=recordedBase.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:recordedCenter,wanted:true,physical:physical,dockStripClear:{rect in rect.height==compactHeight+Placement.subscriptionDateRowHeight})
        precondition(compactOnly==recordedBase && compactOnly.baseHeight==sideHeight,"no horizontal quota fallback")
        // Actual build46 user screenshot geometry copied read-only from native
        // WindowServer: center=(1698,93.5), physical lower limit=7. The old
        // pure downward/upward growth hits bottom or head, although 2pt shift
        // into the exact same side slot keeps the complete vertical card legal.
        let latestCenter=CGPoint(x:1698,y:93.5)
        let latestBase=Placement.safeNextTo(latestCenter,visible:reserved,display:physical,dockStripClear:{_ in true})!
        precondition(latestBase.frame==CGRect(x:1344,y:27,width:281,height:126))
        let latestDate=latestBase.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:latestCenter,wanted:true,physical:physical,dockStripClear:{_ in true})
        precondition(latestDate.frame==CGRect(x:1344,y:7,width:281,height:148) && latestDate.showsSubscriptionDate && latestDate.side == -1 && latestDate.baseHeight==sideHeight)
        precondition(abs(latestDate.frame.maxY-latestDate.pointer!-latestCenter.y)<0.1 && Placement.clearOfNativeMessage(latestDate.frame,center:latestCenter))
        precondition(Placement.safeNextTo(latestCenter,visible:reserved,display:physical,dockStripClear:{_ in false})==nil,"real/unknown Dock may hide; never detach or show horizontal layout")
        let actualDock=CGRect(x:1340,y:0,width:300,height:95)
        precondition(Placement.dateDockProbePoints(expanded:latestDate.frame,visible:reserved,physical:physical,dockSurfaces:[physical,actualDock])==nil)
        let latestUnknown=latestBase.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:latestCenter,wanted:true,physical:physical,dockStripClear:{_ in false},previous:latestDate)
        precondition(latestUnknown==latestBase && !latestUnknown.showsSubscriptionDate)
        let oppositeCenter=CGPoint(x:38,y:93.5)
        let oppositeBase=Placement.safeNextTo(oppositeCenter,visible:reserved,display:physical,dockStripClear:{_ in true})!
        let oppositeDate=oppositeBase.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:oppositeCenter,wanted:true,physical:physical,dockStripClear:{_ in true})
        precondition(oppositeDate.showsSubscriptionDate && oppositeDate.side==1 && oppositeDate.frame.minX-oppositeCenter.x==73 && abs(oppositeDate.frame.maxY-oppositeDate.pointer!-oppositeCenter.y)<0.1)
        // Actual build47 user report: center (1407,93.5), full left
        // overlaps real Dock and standard right exceeds physical margin.
        // The right adjacent 249pt vertical card is a genuinely legal slot.
        let newCenter=CGPoint(x:1407,y:93.5)
        let exactDock=CGRect(x:0,y:0,width:1230,height:95)
        func clearDock(_ r:CGRect)->Bool {
            !r.insetBy(dx:-7,dy:-7).intersects(exactDock)
        }
        let narrowBase=Placement.safeNextTo(newCenter,visible:reserved,display:physical,dockStripClear:clearDock)!
        precondition(narrowBase.frame==CGRect(x:1480,y:27,width:249,height:126) && narrowBase.side==1 && narrowBase.pointer != nil)
        let narrowDate=narrowBase.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:newCenter,wanted:true,physical:physical,dockStripClear:clearDock)
        precondition(narrowDate.frame==CGRect(x:1480,y:7,width:249,height:148) && narrowDate.showsSubscriptionDate && narrowDate.baseHeight==sideHeight)
        precondition(abs(narrowDate.frame.maxY-narrowDate.pointer!-newCenter.y)<0.1)
        for x in stride(from:1240,through:1698,by:1) {
            let c=CGPoint(x:CGFloat(x),y:93.5)
            if let p=Placement.safeNextTo(c,visible:reserved,display:physical,dockStripClear:clearDock) {
                precondition([width+tip,249,241].contains(p.frame.width) && p.baseHeight==sideHeight && p.side != 0)
                precondition(p.side<0 ? c.x-p.frame.maxX==73:p.frame.minX-c.x==73)
                precondition(abs(p.frame.maxY-p.pointer!-c.y)<0.1 && physical.insetBy(dx:7,dy:7).contains(p.frame) && clearDock(p.frame) && Placement.clearOfNativeMessage(p.frame,center:c))
                let date=p.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:c,wanted:true,physical:physical,dockStripClear:clearDock)
                precondition(date.side==p.side && date.frame.width==p.frame.width && date.baseHeight==sideHeight && clearDock(date.frame) && Placement.clearOfNativeMessage(date.frame,center:c))
                for _ in 0..<3 {
                    precondition(p.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:c,wanted:true,physical:physical,dockStripClear:clearDock,previous:date)==date)
                }
            }
        }
        // Fixed width threshold changes only with genuine available space.
        for x in [1375.0,1376,1407,1408,1415,1408,1407,1376,1375] {
            let c=CGPoint(x:x,y:93.5),p=Placement.safeNextTo(c,visible:reserved,display:physical,dockStripClear:clearDock)!
            let expected:CGFloat=x<=1375 ? 281:x<=1407 ? 249:241
            precondition(p.frame.width==expected && p.frame.minX-c.x==73)
            let d=p.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:c,wanted:true,physical:physical,dockStripClear:clearDock)
            precondition(d.showsSubscriptionDate && d.frame.width==expected)
        }
        precondition(Placement.safeNextTo(newCenter,visible:reserved,display:physical,dockStripClear:{_ in false})==nil)
        let realWindow=CGRect(x:1480,y:7,width:249,height:148)
        let obstructedDate=narrowBase.preferredSubscriptionDate(visible:reserved,auxiliary:[realWindow],nativeMessageCenter:newCenter,wanted:true,physical:physical,dockStripClear:clearDock,previous:narrowDate)
        precondition(obstructedDate==narrowBase,"actual obstruction cannot be hidden by width fallback")
        print("PASS exact Dock-middle narrow 249 vertical date, 459 consecutive anchors and fixed-width threshold round trip")
        var calls:[Int]=[]
        precondition(Placement.hitExcludingCard(41){calls.append($0);return $0==0 ? 41:0}==0 && calls==[0,41],"shown own card excluded exactly")
        calls=[]
        precondition(Placement.hitExcludingCard(41){calls.append($0);return 77}==77 && calls==[0],"foreign high window never skipped")
        precondition(Placement.hitExcludingCard(41){_ in 41} == -1,"non-progress is unknown, never safe")
        precondition(!recordedBase.preferredSubscriptionDate(visible:reserved,auxiliary:[],nativeMessageCenter:recordedCenter,wanted:false,physical:physical,dockStripClear:{_ in true},previous:date).showsSubscriptionDate)
        print("PASS exact latest low anchor 2pt vertical shift, no remote/parallel quota; stable hover, real Dock/overlap, date off")
        print("PASS exact reported Mac Dock-side date, whole-screen surface with bounded samples, unknown/real Dock, native message and auxiliary overlap")
        for x in stride(from:0,through:1380,by:30) {
            for y in stride(from:48,through:792,by:24) {
                let p=CGRect(x:x,y:y,width:132,height:143)
                if let layout=place(p,screen) {
                    precondition(!layout.frame.intersects(p) && screen.insetBy(dx:7,dy:7).contains(layout.frame))
                    if p.maxY+4+height<=screen.maxY-7 {
                        precondition(!layout.below && layout.side==0 && layout.frame.minY>p.maxY)
                    }
                }
            }
        }
        print("PASS independent head-first, unrelated vs intersecting modal, top/side/below, tiny and secondary screens (1504 positions)")
    }
}
