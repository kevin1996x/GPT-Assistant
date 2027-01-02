import AppKit

enum BubbleStyle: Int, CaseIterable {
    case blossom, lunar, mist, pearl, violet
    var panelAppearance:NSAppearance? {
        NSAppearance(named:self == .lunar || self == .violet ? .darkAqua:.aqua)
    }
    var name:String { ["樱花白","月夜蓝","冰雾蓝","珍珠白","雾紫夜"][rawValue] }
    private func shade(_ a:Int,_ b:Int,_ c:Int,_ d:Int,_ e:Int)->NSColor {color([a,b,c,d,e][rawValue])}
    var high:NSColor {shade(0xFFE8F0,0x353357,0xF6FDFF,0xFAF7FF,0x3C3357)}
    var low:NSColor {shade(0xFFFCFB,0x1D203C,0xE3F1FF,0xEEE8FC,0x241F38)}
    var stroke:NSColor {shade(0xE8BFD0,0x666389,0xB1CEE8,0xC5B6E3,0x75658E)}
    var ink:NSColor {shade(0x392643,0xF7F3FF,0x1C3652,0x36294E,0xFAF6FF)}
    var sub:NSColor {shade(0x715366,0xC1BFDE,0x465F78,0x67577E,0xD1C6E5)}
    var icon:NSColor {shade(0xCD6089,0xFAD897,0x4A87C7,0x7853B8,0xE6CEFF)}
    // Chart marks are visually distinct on both gradient stops without relying on color alone.
    var chartFill:NSColor {shade(0xAE4975,0xFAD897,0x387BB8,0x7853B8,0xE6CEFF)}
    var track:NSColor {shade(0xEFDFE7,0x474965,0xCCDEEF,0xDED5EF,0x54486A)}
    // Keep the light theme’s yellow label darker than the bar for legibility.
    func warningRamp(_ n:Int,accent:NSColor)->NSGradient? {
        guard self != .mist else{return nil}
        switch QuotaTint.forRemaining(n) {
        case .green:return nil
        case .yellow:
            if self == .blossom || self == .pearl {
                return NSGradient(starting:color(0xFFB52E),ending:color(0xFFD458))
            }
            return NSGradient(starting:accent,ending:color(0xFFE7A2))
        case .red:
            if self == .blossom || self == .pearl {
                return NSGradient(colorsAndLocations:(accent,0),(color(0xF85969),0.4),(color(0xFF8880),1))
            }
            return NSGradient(starting:accent,ending:color(0xFFB09A))
        }
    }
    func labelTint(_ n:Int)->NSColor {
        switch QuotaTint.forRemaining(n) {
        case .green:return shade(0x096548,0x77E4C0,0x05634F,0x096849,0x77E4C0)
        case .yellow:return shade(0x834600,0xFFCB80,0x805300,0x804500,0xFFCF80)
        case .red:return shade(0xB01E40,0xFF8891,0xAB2542,0xAB1D39,0xFF96A8)
        }
    }
    func tint(_ n:Int)->NSColor {
        switch QuotaTint.forRemaining(n) {
        case .green:return shade(0x12815F,0x77E4C0,0x08785E,0x096849,0x77E4C0)
        case .yellow:return shade(0xC36D00,0xFFCB80,0xA16D00,0x894900,0xFFCF80)
        case .red:return shade(0xD63C55,0xFF8891,0xC1324A,0xB01E40,0xFF96A8)
        }
    }
}

// Local AppKit coordinates, with the origin in the top left.
enum BubblePainter {
    static var lumen: NSImage? = LocalLumen.image() ?? Bundle.main.url(forResource:"lumen",withExtension:"png").flatMap{NSImage(contentsOf:$0)}
    static func text(_ value:String,_ x:CGFloat,_ y:CGFloat,_ space:CGFloat,_ size:CGFloat,
                     _ weight:NSFont.Weight,_ tint:NSColor,right:Bool=false) {
        var font=NSFont.systemFont(ofSize:size,weight:weight)
        var attrs:[NSAttributedString.Key:Any]=[.font:font,.foregroundColor:tint]
        let str=value as NSString
        let measured=str.size(withAttributes:attrs).width
        if measured>space {
            font=NSFont.systemFont(ofSize:max(9,size*space/measured-0.1),weight:weight)
            attrs[.font]=font
        }
        let size=str.size(withAttributes:attrs)
        str.draw(at:NSPoint(x:right ? x+space-size.width : x,y:y-size.height*0.5),withAttributes:attrs)
    }
    static func sparkle(_ x:CGFloat,_ y:CGFloat,_ r:CGFloat,_ tint:NSColor) {
        let path=NSBezierPath()
        for i in 0...3 {
            let a=CGFloat(i)*CGFloat.pi/2
            func p(_ t:CGFloat,_ f:CGFloat)->NSPoint{NSPoint(x:x+r*f*cos(t),y:y+r*f*sin(t))}
            if i==0 {path.move(to:p(a,1))}
            path.curve(to:p(a + .pi/2,1),controlPoint1:p(a,0.35),controlPoint2:p(a + .pi/2,0.35))
        }
        path.close();tint.setFill();path.fill()
    }
    static func symbol(_ style:BubbleStyle) {
        let tint=style.icon
        tint.setFill()
        switch style {
        case .blossom:
            if let star=lumen {
                NSGraphicsContext.saveGraphicsState()
                let shadow=NSShadow()
                shadow.shadowColor=color(0xAA3C76).withAlphaComponent(0.36)
                shadow.shadowBlurRadius=1.4;shadow.shadowOffset=NSSize(width:0,height:-0.5)
                shadow.set()
                star.draw(in:NSRect(x:10.5,y:8,width:19,height:19),from:.zero,operation:.sourceOver,
                          fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high])
                NSGraphicsContext.restoreGraphicsState()
            } else {sparkle(19.5,17.5,7.5,tint)}
        case .lunar:
            let p=NSBezierPath()
            p.move(to:NSPoint(x:20,y:10.5))
            p.curve(to:NSPoint(x:26.2,y:20),controlPoint1:NSPoint(x:15,y:15),controlPoint2:NSPoint(x:20.8,y:22.5))
            p.curve(to:NSPoint(x:20,y:10.5),controlPoint1:NSPoint(x:20.5,y:30.5),controlPoint2:NSPoint(x:4.9,y:14))
            p.fill();sparkle(24.5,13.8,3.7,tint)
        case .pearl,.violet:
            let crystal=NSBezierPath()
            crystal.move(to:NSPoint(x:19,y:9))
            crystal.line(to:NSPoint(x:25,y:17))
            crystal.line(to:NSPoint(x:19,y:26))
            crystal.line(to:NSPoint(x:13,y:17))
            crystal.close();crystal.fill()
            sparkle(19,16.8,3.9,style.high)
            sparkle(25,10.5,2.6,tint)
        case .mist:
            sparkle(18.2,18.4,7.4,tint);sparkle(24.7,12.2,3.8,tint)
            sparkle(25.5,22.6,2,color(0x79ABC8))
        }
    }
    static func clock(at y:CGFloat,tint:NSColor) {
        let path=NSBezierPath(ovalIn:NSRect(x:13.5,y:y-4.5,width:9,height:9))
        path.move(to:NSPoint(x:18,y:y-2.5))
        path.line(to:NSPoint(x:18,y:y))
        path.line(to:NSPoint(x:20,y:y+1.2))
        path.lineWidth=0.95;path.lineCapStyle = .round;path.lineJoinStyle = .round
        tint.setStroke();path.stroke()
    }
    static func draw(_ sample:Sample?,_ style:BubbleStyle,below:Bool=false,pointer:CGFloat?=width/2,side:Int=0,compact:Bool=false,delayed:Bool=false,token:TokenBatchSnapshot?=nil,metrics:Set<TaskMetric>=[.speed],screenPermissionPending:Bool=false,
                     showsSubscriptionDate:Bool=false,subscriptionDate:SubscriptionDateCardPresentation?=nil,
                     now:Double=Date().timeIntervalSince1970,bodyWidth:CGFloat=width) {
        let width=bodyWidth
        NSGraphicsContext.saveGraphicsState()
        defer {NSGraphicsContext.restoreGraphicsState()}
        if side>0 {let t=NSAffineTransform();t.translateX(by:tip,yBy:0);t.concat()}
        if below {let t=NSAffineTransform();t.translateX(by:0,yBy:tip);t.concat()}
        let baseBodyHeight=side==0 ? height-tip:(compact ? compactHeight:sideHeight)
        let bodyHeight=baseBodyHeight+(showsSubscriptionDate ? Placement.subscriptionDateRowHeight:0)
        let rect=NSRect(x:0.5,y:0.5,width:width-1,height:bodyHeight-1)
        let radius:CGFloat=compact ? 13:17
        let shape=NSBezierPath(roundedRect:rect,xRadius:radius,yRadius:radius)
        style.stroke.setStroke();shape.lineWidth=1
        let gradient=NSGradient(starting:style.high,ending:style.low)!
        gradient.draw(in:shape,angle:90);shape.stroke()
        if let y=pointer,side != 0 {
            let d:CGFloat=side<0 ? 1:-1,x=side<0 ? rect.maxX:rect.minX
            let edge=NSBezierPath()
            edge.move(to:NSPoint(x:x,y:y-10))
            edge.curve(to:NSPoint(x:x+d*8.5,y:y),controlPoint1:NSPoint(x:x,y:y-6),controlPoint2:NSPoint(x:x+d*8.5,y:y-3))
            edge.curve(to:NSPoint(x:x,y:y+10),controlPoint1:NSPoint(x:x+d*8.5,y:y+3),controlPoint2:NSPoint(x:x,y:y+6))
            edge.lineWidth=1;edge.stroke()
            edge.line(to:NSPoint(x:x-d,y:y+10));edge.line(to:NSPoint(x:x-d,y:y-10));edge.close()
            NSGraphicsContext.saveGraphicsState()
            edge.addClip();gradient.draw(in:rect.insetBy(dx:-tip,dy:0),angle:90)
            NSGraphicsContext.restoreGraphicsState()
        } else if let x=pointer{
            let sign:CGFloat=below ? -1:1, y=below ? rect.minY:rect.maxY
            let p=NSBezierPath();p.move(to:.init(x:x-10,y:y))
            p.curve(to:.init(x:x,y:y+sign*8.5),controlPoint1:.init(x:x-6,y:y),controlPoint2:.init(x:x-3,y:y+sign*8.5))
            p.curve(to:.init(x:x+10,y:y),controlPoint1:.init(x:x+3,y:y+sign*8.5),controlPoint2:.init(x:x+6,y:y))
            p.lineWidth=1;p.stroke()
            p.line(to:.init(x:x+10,y:y-sign));p.line(to:.init(x:x-10,y:y-sign));p.close()
            (below ? style.high:style.low).setFill();p.fill()
        }
        let visible=TaskMetric.allCases.filter{metrics.contains($0)}
        let showMetrics=token != nil && !visible.isEmpty
        let fullMetrics=showMetrics && !compact
        let font=NSFont.systemFont(ofSize:compact ? 9:10,weight:.medium)
        func cell(_ metric:TaskMetric)->(String,CGFloat) {
            let value=token?.cardMetric(metric,short:compact) ?? ""
            return (value,ceil((value as NSString).size(withAttributes:[.font:font]).width))
        }
        let values=showMetrics ? visible.map(cell):[]
        func required(_ row:[(String,CGFloat)])->CGFloat {row.reduce(0){$0+$1.1+3}}
        let metricSpace=width-26
        let wrapVertical=fullMetrics && side != 0 && values.count>1 && width<272 && required(values)>metricSpace
        NSGraphicsContext.saveGraphicsState()
        if compact || fullMetrics {let t=NSAffineTransform();t.translateX(by:0,yBy:wrapVertical ? -7:-5);t.concat()}
        symbol(style)
        NSGraphicsContext.restoreGraphicsState()
        let right=width-13
        let headerY:CGFloat=wrapVertical ? 10.5:(compact || fullMetrics) ? 12.5:17.2
        func header(_ value:String,_ x:CGFloat,_ space:CGFloat,_ size:CGFloat,_ tint:NSColor,rightAligned:Bool=false){
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect:NSRect(x:x-0.5,y:headerY-10,width:space+1,height:20)).addClip()
            text(value,x,headerY,space,size,.medium,tint,right:rightAligned)
            NSGraphicsContext.restoreGraphicsState()
        }
        let headerSize:CGFloat=compact ? 11:fullMetrics ? 12:14
        let metricsY:CGFloat=29
        let primaryY:CGFloat=wrapVertical ? 53:side==0 ? 47:46
        #if REMIMATE_DEMO
        if fullMetrics && !wrapVertical && demoBundle {
            // Check actual AppKit typographic rectangles for mixed CJK and
            // numeric text, not only nominal font sizes. The row positions are
            // independent of the selected metrics, data, and palette.
            func row(_ center:CGFloat,_ text:String,_ font:NSFont)->NSRect {
                let h=(text as NSString).size(withAttributes:[.font:font]).height
                return NSRect(x:0,y:center-h/2,width:width,height:h)
            }
            let heading=row(headerY,"Plus套餐",.systemFont(ofSize:headerSize,weight:.semibold))
            let query=row(headerY+0.5,"查询 12:34",.systemFont(ofSize:10.5))
            let detail=row(metricsY,"本次 1.2千万 运行 1分21秒",.systemFont(ofSize:10,weight:.medium))
            let quota=row(primaryY-0.5,"剩余 100%",.systemFont(ofSize:12.8,weight:.semibold))
            precondition(detail.minY-max(heading.maxY,query.maxY)>=2 && quota.minY-detail.maxY>=2,"full card metric typography row gap")
        }
        #endif
        text(usageTitle(sample?.quota?.plan_type),32,headerY,showMetrics && compact ? 62:right-116,headerSize,.semibold,style.ink)
        var wrapped=false
        if showMetrics {
            let x:CGFloat=compact ? 94:13
            let size:CGFloat=compact ? 9:10
            let space=right-x
            let items=values
            wrapped=compact && items.count>1 && required(items)>space
            let rows:[[(String,CGFloat)]]
            if wrapVertical {
                let split=(1..<items.count).min { lhs,rhs in
                    max(required(Array(items.prefix(lhs))),required(Array(items.dropFirst(lhs)))) <
                    max(required(Array(items.prefix(rhs))),required(Array(items.dropFirst(rhs))))
                }!
                rows=[Array(items.prefix(split)),Array(items.dropFirst(split))]
            } else if wrapped {
                let split=(items.count+1)/2;rows=[Array(items.prefix(split)),Array(items.dropFirst(split))]
            } else {rows=[items]}
            for (index,row) in rows.enumerated() {
                let y:CGFloat=wrapVertical ? (index==0 ? 24:37.5):wrapped ? (index==0 ? 7.5:19.5):(compact ? headerY:metricsY)
                let gap:CGFloat=3
                let total=required(row)-gap*CGFloat(row.count)
                let room=space-gap*CGFloat(row.count)
                // Leave normal fields at their measured width. Only exceptionally
                // long values share the remaining width after shorter ones fit.
                var remaining=room
                var limit=room
                for (i,length) in row.map({$0.1}).sorted().enumerated() {
                    limit=remaining/CGFloat(row.count-i)
                    if length>=limit {break}
                    remaining-=length
                }
                let padding=max(0,room-total)/CGFloat(row.count)
                var origin=x+1
                for (value,length) in row {
                    let scale=min(1,limit/length)
                    #if REMIMATE_DEMO
                    if demoBundle && wrapVertical {
                        precondition(scale>=0.70 && origin+length*scale<=right+1.5,"narrow vertical metric text must fit legibly")
                    }
                    #endif
                    NSGraphicsContext.saveGraphicsState()
                    let transform=NSAffineTransform()
                    transform.translateX(by:origin,yBy:y)
                    transform.scaleX(by:scale,yBy:1)
                    transform.concat()
                    text(value,0,0,length,size,.medium,style.ink)
                    NSGraphicsContext.restoreGraphicsState()
                    origin+=length*scale+gap+padding
                }
            }
        }
        if showsSubscriptionDate,let subscriptionDate {
            let y=baseBodyHeight+Placement.subscriptionDateRowHeight/2
            // Subtle calendar line and theme-adaptive text. A past date is an
            // ordinary civil-day observation, not a billing failure.
            let divider=NSBezierPath()
            divider.move(to:NSPoint(x:13,y:baseBodyHeight-0.5))
            divider.line(to:NSPoint(x:right,y:baseBodyHeight-0.5))
            divider.lineWidth=0.7;style.stroke.setStroke();divider.stroke()
            let calendar=NSBezierPath(roundedRect:NSRect(x:13.5,y:y-4.5,width:9,height:9),xRadius:1.8,yRadius:1.8)
            calendar.move(to:NSPoint(x:14,y:y-1.4));calendar.line(to:NSPoint(x:22,y:y-1.4))
            calendar.move(to:NSPoint(x:16,y:y-5.6));calendar.line(to:NSPoint(x:16,y:y-3.3))
            calendar.move(to:NSPoint(x:20,y:y-5.6));calendar.line(to:NSPoint(x:20,y:y-3.3))
            calendar.lineWidth=0.95;calendar.lineCapStyle = .round;style.sub.setStroke();calendar.stroke()
            if width<272 {
                let dateRoom=right-27-6
                let dateWidth=ceil((subscriptionDate.date as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:11,weight:.medium)]).width)
                let remainWidth=ceil((subscriptionDate.remaining as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:11,weight:.regular)]).width)
                let firstSpace=min(dateRoom,max(dateRoom*0.48,min(dateWidth,dateRoom-remainWidth)))
                text(subscriptionDate.date,27,y,firstSpace,11,.medium,style.ink)
                text(subscriptionDate.remaining,27+firstSpace+6,y,dateRoom-firstSpace,11,.regular,style.sub,right:true)
            } else {
                text(subscriptionDate.date,27,y,140,11,.medium,style.ink)
                text(subscriptionDate.remaining,171,y,right-171,11,.regular,style.sub,right:true)
            }
            #if REMIMATE_DEMO
            if demoBundle {
                let font=NSFont.systemFont(ofSize:11,weight:.medium)
                let measured=(subscriptionDate.date as NSString).size(withAttributes:[.font:font])
                precondition(measured.height/2+1<Placement.subscriptionDateRowHeight/2,"subscription date typography has vertical padding")
            }
            #endif
        }
        guard let sample=sample else{
            if screenPermissionPending && !(showMetrics && compact) {text("录屏待授权",right-92,headerY+0.5,92,10.5,.regular,style.sub,right:true)}
            text("暂无用量记录",13,compact ? 34:67,right-13,12.5,.medium,style.ink)
            text("右键气泡设置额度来源",13,compact ? 54:91,right-13,11,.regular,style.sub);return
        }
        let date=Date(timeIntervalSince1970:sample.stamp)
        let fmt=DateFormatter();fmt.dateFormat=sample.live ? "'查询' HH:mm":"'本地' HH:mm"
        if !(showMetrics && compact) {
            let timestamp=screenPermissionPending ? "录屏待授权":(sample.live ? fmt.string(from:date):"本地·账户未确认")
            text(timestamp,right-92,headerY+0.5,92,10.5,.regular,style.sub,right:true)
        }
        for (i,q) in [sample.quota?.primary,sample.quota?.secondary].enumerated() {
            let barWidth=compact ? (width-44)/2:right-13
            let x:CGFloat=compact && i==1 ? right-barWidth:13
            let y:CGFloat=compact ? (wrapped ? 33:29):(fullMetrics ? (i==0 ? primaryY:(wrapVertical ? 91:side==0 ? 95:88)):(side==0 ? 40+CGFloat(i)*55:37+CGFloat(i)*49))
            let lineY=compact ? 51:y+(wrapVertical ? 22.5:side==0 ? 28:25)
            text(q?.label ?? (i==0 ? "短期额度":"长期额度"),x,y,compact ? 36:46,compact ? 10.8:11.8,.semibold,style.ink)
            guard let q=q,let remaining=q.remaining(at:now) else{
                if compact {text("本次未返回用量",x,lineY,barWidth,10.5,.regular,style.sub)}
                else {text("本次未返回用量",65,y,right-65,11,.regular,style.sub,right:true)}
                continue
            }
            let pending=q.estimated(at:now)
            let accent=style.tint(remaining)
            let detail=pending ? (delayed ? "稍后自动重试":"正在同步") : q.resetTime(at:now)
            if compact {
                text(q.countdown(at:now),x,lineY,barWidth,10.2,.regular,style.sub)
                text(detail,x,64,barWidth,10,.regular,style.sub)
            } else {
                clock(at:lineY,tint:style.sub)
                let countdown=q.countdown(at:now)
                if width<272 {
                    let measured=ceil((detail as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:10.5)]).width)
                    let trailing=min(92,max(56,measured+2))
                    let leading=right-27-trailing-6
                    #if REMIMATE_DEMO
                    if demoBundle {
                        let f=NSFont.systemFont(ofSize:9)
                        let a=("6天23小时59分后重置" as NSString).size(withAttributes:[.font:f]).width
                        let b=("12月31日 23:59" as NSString).size(withAttributes:[.font:f]).width
                        precondition(a<=right-27-min(92,max(56,ceil(("12月31日 23:59" as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:10.5)]).width)+2))-6 && b<=92,
                                     "longest narrow 7-day countdown and reset time fit")
                    }
                    #endif
                    text(countdown,27,lineY,leading,10.5,.regular,style.sub)
                    text(detail,right-trailing,lineY,trailing,10.5,.regular,style.sub,right:true)
                } else {
                    text(countdown,27,lineY,right-127,10.5,.regular,style.sub)
                    text(detail,right-92,lineY,92,10.5,.regular,style.sub,right:true)
                }
            }
            let caption=q.balanceLabel(at:now,delayed:delayed)
            let space:CGFloat=compact ? barWidth-40:116
            text(caption,x+barWidth-space,y-0.5,space,compact ? 11.5:(pending ? 11.5:12.8),.semibold,pending && delayed ? style.sub:style.labelTint(remaining),right:true)
            func bar(_ length:CGFloat,_ fill:NSColor,_ gradient:NSGradient?=nil){
                let thickness:CGFloat=compact ? 4:5
                let r=min(thickness/2,length/2)
                let path=NSBezierPath(roundedRect:.init(x:x,y:y+(compact ? 9:10),width:length,height:thickness),xRadius:r,yRadius:r)
                if let gradient=gradient {
                    gradient.draw(in:path,angle:0)
                } else {
                    fill.setFill();path.fill()
                }
            }
            bar(barWidth,style.track)
            if pending {
                // A lighter bar distinguishes the reset baseline from a server reading.
                bar(barWidth,accent.withAlphaComponent(delayed ? 0.24:0.56))
            } else if remaining>0 {
                bar(barWidth*CGFloat(remaining)/100,accent,style.warningRamp(remaining,accent:accent))
            }
        }
    }
}
