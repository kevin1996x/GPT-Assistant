import AppKit

func checkProfiles(_ dir:URL, _ card:Card, _ renderer:MotionPanel, _ canvas:NSRect){
    let prefs=card.preferences
    precondition(PetProfile.read(prefs) == .remielle)
    let center=PetAnchor.spriteCenter(canvas)
    var changed=0
    card.profileChanged={ pet in renderer.switchTo(pet);changed+=1 }
    for (index,pet) in PetProfile.allCases.enumerated(){
        let menu=card.appearanceMenu()
        let sub=menu.items.first{$0.title=="外观与桌宠"}!.submenu!.items.first{$0.title=="匹配桌宠"}!.submenu!
        precondition(sub.items.count==2 && sub.items[1].title=="小白")
        let variants=sub.items[1].submenu!
        precondition(variants.items.count==3)
        (index==0 ? sub:variants).performActionForItem(at:index==0 ? 0:index-1)
        precondition(PetProfile.read(prefs)==pet && renderer.profile==pet)
        let selection=card.appearanceMenu().items.first{$0.title=="外观与桌宠"}!.submenu!.items.first{$0.title=="匹配桌宠"}!.submenu!
        precondition(selection.items[index==0 ? 0:1].state == .on)
        if index>0 {precondition(selection.items[1].submenu!.items[index-1].state == .on)}
        precondition(PetSilhouette.contains(center,in:canvas,profile:pet))
        for dy:CGFloat in [-84,82] {
            precondition(!PetSilhouette.contains(NSPoint(x:center.x,y:center.y+dy),in:canvas,profile:pet))
        }
        for side:CGFloat in [-58,58]{
            precondition(!PetSilhouette.contains(NSPoint(x:center.x+side,y:center.y+56),in:canvas,profile:pet))
        }
        card.appearance=NSAppearance(named:.aqua)
        precondition(card.style == (index==0 ? .blossom:.pearl))
        card.appearance=NSAppearance(named:.darkAqua)
        precondition(card.style == (index==0 ? .lunar:.violet))
        let now=Date().timeIntervalSince1970
        let stale=WindowQuota(used_percent:97,window_minutes:300,resets_at:now-4)
        let limits=Limits(limit_id:"codex",plan_type:"plus",primary:stale,secondary:nil)
        let sample=Sample(stamp:now,quota:limits,id:"reset",finished:now)
        card.replaceQuota(sample,delayed:false)
        precondition(card.accessibilityLabel()?.contains("预计剩余 100%")==true)
        card.replaceQuota(sample,delayed:true)
        precondition(card.accessibilityLabel()?.contains("余量待确认")==true)
        precondition(!card.accessibilityLabel()!.contains("剩余 3%"))
        renderer.checkProfile(dir)
    }
    precondition(changed==3)
    card.appearanceMenu().items.first{$0.title=="外观与桌宠"}!.submenu!.items.first{$0.title=="匹配桌宠"}!.submenu!.performActionForItem(at:0)
    precondition(changed==4 && renderer.profile == .remielle)
    precondition(Atlas(.a,base:dir)==nil)
    precondition([19,20,39,40].map(QuotaTint.forRemaining)==[.red,.yellow,.yellow,.green])
    print("PASS four profiles, menu, artwork, masks, themes, thresholds, missing asset")
}
