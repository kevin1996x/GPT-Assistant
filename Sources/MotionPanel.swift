import AppKit
import ImageIO

private let area=NSRect(x:0,y:0,width:146,height:144)
private let sprite=NSRect(x:7,y:0.5,width:132,height:143)

final class Atlas {
    let sheet:Rhythm
    private let image:CGImage
    private struct Timing:Decodable {
        struct Track:Decodable {let smooth:[Int]?}
        let states:[Track]
    }
    private var wave:CGImage?
    private var delays=[Int]()
    var smoothWave:Bool {wave != nil}
    private var cache=[Int:NSImage]()
    // A cropped WebP can still decode its entire parent on the first hit test
    // of each frame. Keep a single bitmap backing all crops for this pet.
    private static func bitmap(_ source:CGImage)->CGImage {
        guard let context=CGContext(data:nil,width:source.width,height:source.height,
                bitsPerComponent:8,bytesPerRow:0,space:source.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return source}
        context.draw(source,in:CGRect(x:0,y:0,width:source.width,height:source.height))
        return context.makeImage() ?? source
    }
    init?(_ profile:PetProfile = .remielle,base:URL?=Bundle.main.resourceURL){
        guard let url=profile.asset("atlas.webp",base:base).flatMap({FileManager.default.fileExists(atPath:$0.path) ? $0:nil}) ?? profile.asset("atlas.png",base:base),
              let source=CGImageSourceCreateWithURL(url as CFURL,nil),
              let cg=CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary),
              cg.width==3072,cg.height==4576,
              let spec=profile.asset("timing.json",base:base),
              let rhythm=try? Rhythm(spec) else{return nil}
        image=Self.bitmap(cg);sheet=rhythm
        if profile != .remielle,let url=profile.asset("wave.webp",base:base).flatMap({FileManager.default.fileExists(atPath:$0.path) ? $0:nil}) ?? profile.asset("wave.png",base:base),
           let source=CGImageSourceCreateWithURL(url as CFURL,nil),
           let art=CGImageSourceCreateImageAtIndex(source,0,nil),
           art.width==3072,art.height==1248,
           let timing=try? JSONDecoder().decode(Timing.self,from:Data(contentsOf:spec)),
           timing.states.count>3,let frames=timing.states[3].smooth,frames.count==24,frames.allSatisfy({$0>0}) {
            wave=Self.bitmap(art);delays=frames
        }
    }
    // The shared task clock owns the keyframe. Extra samples never extend
    // a greeting or restart a task when switching characters.
    func subframe(_ pose:Pose,elapsed:Double)->Int {
        guard pose.row==3,smoothWave else{return 0}
        let i=pose.column*3,ms=Int(elapsed*1000)
        return ms<delays[i] ? 0 : ms<delays[i]+delays[i+1] ? 1 : 2
    }
    func cell(_ pose:Pose,sub:Int=0)->NSImage? {
        let detail=pose.row==3 && smoothWave
        let slot=detail ? pose.column*3+sub : pose.row*8+pose.column
        let index=detail ? slot+88 : slot
        let texture=detail ? (wave ?? image) : image
        if let hit=cache[index]{return hit}
        guard let part=texture.cropping(to:CGRect(x:(slot%8)*384,y:(slot/8)*416,width:384,height:416)) else{return nil}
        let result=NSImage(cgImage:part,size:sprite.size)
        cache[index]=result
        return result
    }
}

private final class Stage:NSView {
    override var isFlipped:Bool {true}
    var image:NSImage?
    override var isOpaque:Bool {false}
    override func draw(_ dirtyRect:NSRect){
        NSColor.clear.setFill()
        bounds.fill(using:.copy)
        image?.draw(in:sprite,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high.rawValue])
    }
}

final class MotionPanel {
    static let legacyDisabledKey="disableMotion"
    static let launchKey="remielleGreetedHost"
    private var atlas:Atlas?
    private(set) var profile:PetProfile
    private let stage=Stage(frame:area)
    private let panel=NSPanel(contentRect:area,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    private var anchor=PetAnchor()
    var allowedOwners:[pid_t]?
    private var clock:MotionClock
    private var timer:Timer?
    private var current:Pose?
    private var poseBegan:Double=0
    private var detailFrame=0
    private var launch:String
    private var paused=false
    private var lastCenter:NSPoint?
    private var redrawing=false
    private let prefs:UserDefaults
    private var now:Double {ProcessInfo.processInfo.systemUptime}
    static func hostKey(owners:[pid_t]?=nil)->String? {
        guard let hostApp=NSRunningApplication.runningApplications(withBundleIdentifier:host).first(where:{!$0.isTerminated && (owners?.contains($0.processIdentifier) ?? true)}) else{return nil}
        return "\(hostApp.processIdentifier)-\(Int(hostApp.launchDate?.timeIntervalSince1970 ?? 0))"
    }
    init?(_ launch:String,preferences:UserDefaults = .standard,allowGreeting:Bool=true) {
        let pet=PetProfile.read(preferences)
        profile=pet
        // The event clock survives a missing or unreadable image. All four
        // timing tables are verified against the same source on export.
        guard let rhythm=PetProfile.allCases.lazy.compactMap({ entry -> Rhythm? in
            guard let file=entry.asset("timing.json") else{return nil}
            return try? Rhythm(file)
        }).first else{return nil}
        atlas=Atlas(pet);self.launch=launch;prefs=preferences
        clock=MotionClock(rhythm,greet:allowGreeting && atlas != nil &&
                         preferences.string(forKey:Self.launchKey) != launch)
        panel.isReleasedWhenClosed=false;panel.isOpaque=false;panel.hasShadow=false
        panel.hidesOnDeactivate=false;panel.backgroundColor = .clear
        panel.level=NSWindow.Level(rawValue:NSWindow.Level.floating.rawValue+1)
        panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        panel.ignoresMouseEvents=true;panel.contentView=stage
    }
    func switchTo(_ next:PetProfile){
        guard next != profile || atlas == nil else{return}
        timer?.invalidate();timer=nil
        panel.orderOut(nil)
        stage.image=nil;current=nil;atlas=nil
        profile=next
        // Every profile is built from one timing table. Keep the current
        // clock (including outstanding requests) across a costume change.
        guard let replacement=Atlas(next) else{return}
        atlas=replacement
        refresh()
    }
    func restartIfNeeded(){
        if let key=Self.hostKey(owners:allowedOwners),key != launch {
            launch=key;clock=MotionClock(clock.sheet,greet:atlas != nil);refresh()
        } else if timer==nil && clock.busy {refresh()}
    }
    func receive(_ event:Signal){
        let pending=clock.greeting
        clock.receive(event,at:now)
        if pending && !clock.greeting {prefs.set(launch,forKey:Self.launchKey)}
        refresh()
    }
    func stop(){timer?.invalidate();timer=nil;panel.orderOut(nil)}
    func refresh(){
        // An unavailable character remains hidden without losing in-flight jobs.
        if atlas == nil {_=clock.frame(now,visible:false)}
        timer?.invalidate();timer=nil
        tick()
    }
    func drag(_ moving:Bool) {
        guard paused != moving else{return}
        paused=moving;refresh()
    }
    // Keep input filtering aligned with the displayed frame, including the low
    // failure pose. This is only consulted after validating the host window.
    func contains(_ point:NSPoint)->Bool? {
        guard panel.isVisible,let image=stage.image else{return nil}
        let x=point.x-panel.frame.minX-sprite.minX,y=point.y-panel.frame.minY-sprite.minY
        guard y>7,y<136,x>=0,x<132 else{return false}
        return image.hitTest(NSRect(x:x,y:y,width:1,height:1),withDestinationRect:NSRect(origin:.zero,size:sprite.size),context:nil,hints:nil,flipped:false)
    }
    private func tick(){
        guard !redrawing else{return}
        redrawing=true;defer{redrawing=false}
        timer=nil
        guard let atlas=atlas,clock.busy else{panel.orderOut(nil);return}
        if paused && NSEvent.pressedMouseButtons & 1 == 0 {paused=false}
        var center:NSPoint?
        if !paused,anchor.placement(owners:allowedOwners) != nil {center=anchor.motionCenter}
        let t=now
        if let c=center,let previous=lastCenter,hypot(c.x-previous.x,c.y-previous.y)>2 {
            _=clock.frame(t,visible:false)
        }
        lastCenter=center
        let wasGreeting=clock.greeting
        let pose=clock.frame(t,visible:center != nil)
        if wasGreeting && !clock.greeting {prefs.set(launch,forKey:Self.launchKey)}
        // The native prone pose is shorter than the seated silhouette.
        // Leave it entirely to the client so a second head can never appear.
        if pose != current {poseBegan=t}
        let part=pose.map{atlas.subframe($0,elapsed:t-poseBegan)} ?? 0
        if let center=center,let pose=pose,pose.row != 5,let image=atlas.cell(pose,sub:part) {
            let origin=NSPoint(x:center.x-area.midX,y:center.y-area.midY)
            if panel.frame.origin != origin {panel.setFrameOrigin(origin)}
            if current != pose || detailFrame != part {
                detailFrame=part
                current=pose;stage.image=image;stage.needsDisplay=true
            }
            if !panel.isVisible {panel.orderFrontRegardless()}
        } else {panel.orderOut(nil);current=nil}
        if clock.busy {
            let waving=pose?.row==3 && atlas.smoothWave
            let delay:Double = center==nil ? 0.4 : (waving ? 0.02 : (pose == Pose(row:6,column:4) ? 0.1:0.05))
            let next=Timer(timeInterval:delay,repeats:false){[weak self] _ in self?.tick()}
            RunLoop.main.add(next,forMode:.common);timer=next
        }
    }
    static func checkContinuity(_ prefs:UserDefaults)->Bool {
        defer {
            prefs.removeObject(forKey:PetProfile.key)
            prefs.removeObject(forKey:legacyDisabledKey)
        }
        prefs.set("removed-profile",forKey:PetProfile.key)
        let unknown=PetProfile.read(prefs)
        let noFallback=unknown != .remielle && unknown.asset("mask.png")==nil
        prefs.set(true,forKey:legacyDisabledKey)
        guard let item=MotionPanel("simulation",preferences:prefs,allowGreeting:false) else{return false}
        item.panel.alphaValue=0
        let missing=item.atlas==nil
        item.receive(.start("job"))
        item.receive(.ask("job"))
        item.switchTo(.seat)
        item.refresh()
        let waiting=item.timer?.isValid == true && item.clock.frame(item.now,visible:true)?.row==6
        prefs.set(true,forKey:legacyDisabledKey)
        item.refresh()
        item.receive(.reply("job"))
        item.switchTo(.b2)
        item.refresh()
        let working=item.timer?.isValid == true && item.clock.frame(item.now,visible:true)?.row==7
        item.receive(.cancel("job"))
        let ok=noFallback && missing && waiting && working && !item.clock.busy
        print("Unknown, missing, waiting, work, cancel (legacy disable ignored)",noFallback,missing,waiting,working,!item.clock.busy)
        return ok
    }
    func checkProfile(_ directory:URL){
        guard let atlas=atlas else{fatalError("missing profile")}
        for n in 0..<88 {
            precondition(atlas.cell(Pose(row:n/8,column:n%8))?.isValid==true)
        }
        precondition(atlas.smoothWave == (profile != .remielle))
        if atlas.smoothWave {
            for index in 0..<24 {
                let key=Pose(row:3,column:index/3)
                precondition(atlas.cell(key,sub:index%3)?.isValid==true)
                precondition(atlas.subframe(key,elapsed:0)==0 && atlas.subframe(key,elapsed:0.2)==2)
            }
        }
        precondition(atlas.sheet.length(7)==1.04 && atlas.sheet.length(8)==1.89)
        checkCards(directory)
    }
    func check(_ directory:URL){
        guard let atlas=atlas else{fatalError("missing atlas")}
        precondition(panel.ignoresMouseEvents && !panel.canBecomeKey && panel.level.rawValue<NSWindow.Level.statusBar.rawValue)
        precondition(sprite.midX==area.midX && sprite.midY==area.midY && area.height/2<75)
        for n in 0..<88 {
            let image=atlas.cell(Pose(row:n/8,column:n%8))!
            precondition(image.isValid && image.size==sprite.size)
        }
        panel.alphaValue=0
        panel.setFrameOrigin(.zero)
        stage.image=atlas.cell(Pose(row:5,column:5))
        panel.orderFrontRegardless()
        let center=NSPoint(x:panel.frame.midX,y:panel.frame.midY)
        func hit(_ y:CGFloat)->Bool {contains(NSPoint(x:center.x,y:center.y+y)) == true}
        precondition(hit(-40) && !hit(40) && !hit(-83),"failure hit mask")
        stage.image=atlas.cell(Pose(row:7,column:2))
        precondition(hit(0) && hit(40) && !hit(-83),"drawing hit mask")
        panel.orderOut(nil)
        print("PASS per-pose body mask")
        let examples=NSView(frame:NSRect(x:0,y:0,width:6*154,height:152))
        for (j,pair) in [(3,3),(7,2),(8,4),(6,4),(4,4),(5,5)].enumerated() {
            let sample=Stage(frame:area.offsetBy(dx:CGFloat(j*154+4),dy:4))
            sample.image=atlas.cell(Pose(row:pair.0,column:pair.1))
            examples.addSubview(sample)
        }
        let container=NSPanel(contentRect:examples.bounds,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        container.isOpaque=false;container.backgroundColor = .clear;container.contentView=examples
        let bitmap=examples.bitmapImageRepForCachingDisplay(in:examples.bounds)!
        examples.cacheDisplay(in:examples.bounds,to:bitmap)
        try! bitmap.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent("动作联动.png"))
        let scale=CGFloat(bitmap.pixelsWide)/examples.bounds.width
        for column in 0...5 {
            let x=Int(CGFloat(column*154+77)*scale)
            precondition(bitmap.colorAt(x:x,y:Int(10*scale))!.alphaComponent<0.01)
        }
        print("PASS atlas 88 cells, transparent edges, panel dimensions, ignores mouse, non-key")
        checkCards(directory)
    }
    private func checkCards(_ directory:URL){
        guard let atlas=atlas else{fatalError("missing atlas")}
        let view=NSView(frame:NSRect(x:0,y:0,width:470,height:436))
        let when=Date().timeIntervalSince1970
        let plan=Limits(limit_id:"codex",plan_type:"plus",
                      primary:WindowQuota(used_percent:28,window_minutes:300,resets_at:when+5580),
                      secondary:WindowQuota(used_percent:78,window_minutes:10080,resets_at:when+93000))
        let sample=Sample(stamp:when,quota:plan,id:"sample",finished:when)
        for i in 0...1 {
            let center=NSPoint(x:i==0 ? 385:85,y:i==0 ? 310:96)
            let p=Placement.nextTo(center,visible:view.bounds)
            let card=Card(frame:p.frame)
            card.preferences=prefs
            prefs.set(i==0 ? "light":"dark",forKey:AppearanceMode.key)
            card.configure(sample,placement:p)
            view.addSubview(card)
            let pet=Stage(frame:area.offsetBy(dx:center.x-area.midX,dy:center.y-area.midY))
            pet.image=atlas.cell(Pose(row:7,column:3))
            view.addSubview(pet)
            let note=NSTextField(labelWithString:"正在执行任务…")
            note.font=NSFont.systemFont(ofSize:13,weight:.medium)
            note.textColor=i==0 ? .black:.white
            note.alignment = .center
            let r=NSRect(x:i==0 ? 208:20,y:center.y+74,width:242,height:40)
            let message=NSView(frame:r);message.wantsLayer=true
            message.layer?.backgroundColor=color(i==0 ? 0xF1F2F6:0x383941).cgColor
            message.layer?.cornerRadius=15
            note.frame=NSRect(x:5,y:11,width:232,height:18)
            message.addSubview(note);view.addSubview(message)
            precondition(!p.frame.intersects(r) && !p.frame.intersects(pet.frame))
        }
        prefs.removeObject(forKey:AppearanceMode.key)
        let window=NSPanel(contentRect:view.bounds,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.isOpaque=false;window.backgroundColor = .clear;window.contentView=view
        let img=view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:img)
        try! img.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent(profile.rawValue+"-配色.png"))
        print("PASS left and right placement, no message or pet intersection")
    }
}

// The host owns its native pet. Use our own static frame only during confirmed absence.
@MainActor final class IndependentPet:NSImageView {
    private var down:NSPoint?
    private var origin=NSPoint.zero
    private var dragged=false
    var click:(()->Void)?
    var moved:(()->Void)?
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override var mouseDownCanMoveWindow:Bool {false}
    func select(_ profile:PetProfile){
        image=Atlas(profile)?.cell(Pose(row:0,column:0)) ?? Atlas()?.cell(Pose(row:0,column:0))
    }
    static func make(_ profile:PetProfile,origin:NSPoint?,demo:Bool)->NSPanel? {
        guard let screen=NSScreen.main else{return nil}
        let display=screen.visibleFrame
        let view=IndependentPet(frame:NSRect(origin:.zero,size:sprite.size))
        view.select(profile)
        guard view.image != nil else{return nil}
        let panel=NSPanel(contentRect:view.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.identifier=NSUserInterfaceItemIdentifier("independent-pet")
        panel.isReleasedWhenClosed=false;panel.isOpaque=false;panel.backgroundColor = .clear
        panel.hasShadow=false;panel.hidesOnDeactivate=false;panel.level = .floating
        panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        panel.contentView=view
        let point=origin ?? NSPoint(x:display.maxX-sprite.width-16,y:screen.frame.minY+8)
        view.place(point)
        if demo {panel.alphaValue=0;panel.ignoresMouseEvents=true}
        panel.orderFrontRegardless()
        return panel
    }
    private func place(_ point:NSPoint) {
        let center=NSPoint(x:point.x+bounds.midX,y:point.y+bounds.midY)
        guard let screen=NSScreen.screens.first(where:{$0.frame.contains(center)}) ?? window?.screen ?? NSScreen.main else{return}
        var probe=DockGeometryProbe()
        window?.setFrameOrigin(IndependentDockPlacement.origin(desired:point,size:bounds.size,
            screen:screen.frame,visible:screen.visibleFrame,dockAt:{probe.hit($0)}))
    }
    override func mouseDown(with event:NSEvent){
        guard let window else{return}
        down=window.convertPoint(toScreen:event.locationInWindow);origin=window.frame.origin;dragged=false
    }
    override func mouseDragged(with event:NSEvent){
        guard let window,let down else{return}
        let point=window.convertPoint(toScreen:event.locationInWindow)
        let dx=point.x-down.x,dy=point.y-down.y
        guard dragged || hypot(dx,dy)>4 else{return}
        dragged=true;place(NSPoint(x:origin.x+dx,y:origin.y+dy));moved?()
    }
    override func mouseUp(with event:NSEvent){
        guard down != nil else{return}
        down=nil
        if !dragged {click?()}
    }
    override func rightMouseUp(with event:NSEvent){menu?.popUp(positioning:nil,at:convert(event.locationInWindow,from:nil),in:self)}
}
