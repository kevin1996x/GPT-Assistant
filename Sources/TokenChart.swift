import AppKit

/// Utility panels float above ordinary app windows, below modal/system
/// levels. Only a deliberate show action activates/restores/focuses them.
/// Background content refresh never invokes this routine.
enum UtilityWindowPresentation {
    static func configureFloating(_ window:NSWindow) {
        if let panel=window as? NSPanel,!panel.isFloatingPanel {panel.isFloatingPanel=true}
        if window.level != .floating {window.level = .floating}
        window.hidesOnDeactivate=false
    }
    static func perform(minimized:Bool,activate:()->Void,restore:()->Void,front:()->Void) {
        activate()
        if minimized {restore()}
        front()
    }
    static func show(_ window:NSWindow) {
        perform(minimized:window.isMiniaturized,activate:{NSApp.activate(ignoringOtherApps:true)},
                restore:{window.deminiaturize(nil)},front:{window.makeKeyAndOrderFront(nil)})
    }
}

/// On-demand Swift/AppKit panel. Authorization is checked on the main thread;
/// the history scan receives only a cancellable lease and never opens account,
/// quota, cache or credential files.
private final class TokenScanLease {
    private let lock=NSLock()
    private var stopped=false
    func cancel(){lock.lock();stopped=true;lock.unlock()}
    func cancelled()->Bool {lock.lock();defer{lock.unlock()};return stopped}
}

final class TokenBarsView:NSView {
    var style:BubbleStyle = .blossom
    var mode:TokenChartMode = .bars {didSet{needsDisplay=true}}
    var granularity:TokenChartGranularity = .daily {didSet{refreshBuckets()}}
    var report:DailyTokenReport? {didSet {refreshBuckets()}}
    private(set) var buckets:[TokenHistoryBucket]=[]
    var explanation="暂无已授权数据" {didSet {needsDisplay=true;updateAccessibility()}}
    override var isFlipped:Bool {true}
    override init(frame frameRect:NSRect){super.init(frame:frameRect);setAccessibilityElement(true);setAccessibilityRole(.group)}
    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    private func formatter(full:Bool=false)->DateFormatter{
        let f=DateFormatter();f.locale=Locale(identifier:"zh_CN");f.timeZone=report?.calendar.timeZone ?? .current;f.calendar=report?.calendar ?? .current;f.dateFormat=full ? "yyyy-MM-dd":"M/d";return f
    }
    private func refreshBuckets(){buckets=report?.buckets(granularity) ?? [];needsDisplay=true;updateAccessibility()}
    private func text(_ count:Int64)->String {TokenBatchSnapshot.short(count)}
    private func label(_ b:TokenHistoryBucket,_ f:DateFormatter)->String {
        let start=f.string(from:b.start)
        return granularity == .weekly && b.start != b.end ? start+" – "+f.string(from:b.end):start
    }
    private func detailText(for rows:[TokenHistoryBucket],empty:String)->String {
        let f=formatter(full:true)
        let content=rows.map{bucket in
            let value=bucket.knownTokens.map{TokenBatchSnapshot.number($0)+" 已知 Token"} ?? "未知"
            let coverage=granularity == .weekly ? "（已观察 \(bucket.observedDays)/\(bucket.dayCount) 天"+(bucket.dayCount<7 ? "，区间内部分周）":"）"):""
            return label(bucket,f)+"："+value+coverage
        }
        return content.isEmpty ? empty:"本机已知消耗（非完整账号账单）\n"+content.joined(separator:"\n")
    }
    // Hover and accessibility continue to describe every bucket, including
    // unknown gaps. Only the explicit Details list filters wholly unknown
    // entries; a known zero and a partly observed week remain included.
    var detailText:String {detailText(for:buckets,empty:explanation)}
    var listText:String {detailText(for:buckets.filter{$0.knownTokens != nil},empty:"暂无记录")}
    private func updateAccessibility(){
        setAccessibilityLabel(detailText);toolTip=detailText
    }
    override func draw(_ dirtyRect:NSRect){
        super.draw(dirtyRect)
        let outer=bounds.insetBy(dx:2,dy:2)
        style.high.setFill()
        NSBezierPath(roundedRect:outer,xRadius:12,yRadius:12).fill()
        guard report != nil,!buckets.isEmpty else {
            let attr:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:13),.foregroundColor:style.sub]
            let label=NSAttributedString(string:explanation,attributes:attr)
            let size=label.size()
            label.draw(at:NSPoint(x:bounds.midX-size.width/2,y:bounds.midY-size.height/2))
            return
        }
        let f=formatter()
        let plot=NSRect(x:20,y:25,width:max(1,bounds.width-40),height:max(1,bounds.height-55))
        let step=plot.width/CGFloat(max(buckets.count,1))
        let scale=Double(max(1,buckets.compactMap(\.knownTokens).max() ?? 1))
        let attrs:[NSAttributedString.Key:Any]=[.font:NSFont.monospacedDigitSystemFont(ofSize:10,weight:.regular),.foregroundColor:style.sub]
        let countAttrs:[NSAttributedString.Key:Any]=[.font:NSFont.monospacedDigitSystemFont(ofSize:10,weight:.medium),.foregroundColor:style.ink]
        func center(_ label:String,_ at:CGFloat,_ y:CGFloat,_ attributes:[NSAttributedString.Key:Any]){
            let s=NSAttributedString(string:label,attributes:attributes);let size=s.size()
            s.draw(at:NSPoint(x:at-size.width/2,y:y))
        }
        func point(_ i:Int,_ count:Int64)->NSPoint {
            NSPoint(x:plot.minX+(CGFloat(i)+0.5)*step,y:plot.maxY-CGFloat(Double(count)/scale)*plot.height)
        }
        style.stroke.setStroke()
        let baseline=NSBezierPath();baseline.move(to:NSPoint(x:plot.minX,y:plot.maxY));baseline.line(to:NSPoint(x:plot.maxX,y:plot.maxY));baseline.stroke()
        let tickStep=max(1,Int(ceil((granularity == .weekly ? 90.0:55.0)/max(1,step))))
        for (index,bucket) in buckets.enumerated(){
            let x=plot.minX+(CGFloat(index)+0.5)*step
            if let count=bucket.knownTokens {
                let p=point(index,count)
                if count>0 && mode != .line {
                    let barHeight=max(2,plot.maxY-p.y)
                    let w=min(34,max(2,step*0.65))
                    style.chartFill.setFill()
                    NSBezierPath(roundedRect:NSRect(x:x-w/2,y:plot.maxY-barHeight,width:w,height:barHeight),xRadius:min(4,w/2),yRadius:4).fill()
                }
                if count==0 && mode == .bars {
                    style.ink.setStroke()
                    NSBezierPath(ovalIn:NSRect(x:x-2,y:plot.maxY-4,width:4,height:4)).stroke()
                }
                if buckets.count<=7 {
                    let prefix=granularity == .weekly && bucket.observedDays<bucket.dayCount ? "≥":""
                    center(prefix+text(count),x,p.y-18,countAttrs)
                }
            } else if buckets.count<=16 {
                center("—",x,plot.maxY-15,attrs)
            } else {
                // Narrow 30/90-day chart: one small dash per unknown bucket,
                // never render a fake zero-value bar or connect missing points.
                style.sub.setStroke()
                let dash=NSBezierPath();let half=min(3,step*0.28)
                dash.move(to:NSPoint(x:x-half,y:plot.maxY-5));dash.line(to:NSPoint(x:x+half,y:plot.maxY-5));dash.stroke()
            }
            if index==buckets.count-1 || (index%tickStep==0 && buckets.count-1-index>=tickStep) {
                center(label(bucket,f),x,plot.maxY+7,attrs)
            }
        }
        if mode != .bars {
            // Same values and scale as bars. Each run stops at missing data;
            // single observations and explicit zero still receive a point.
            let radius=min(3.0,max(1.5,step*0.28))
            for run in TokenHistoryBucket.lineRuns(buckets) {
                let points=run.compactMap{index in buckets[index].knownTokens.map{point(index,$0)}}
                guard let first=points.first else{continue}
                if points.count>1 {
                    let path=NSBezierPath();path.move(to:first);for p in points.dropFirst(){path.line(to:p)}
                    path.lineJoinStyle = .round;path.lineCapStyle = .round
                    style.high.setStroke();path.lineWidth=4;path.stroke()
                    style.ink.setStroke();path.lineWidth=1.7;path.stroke()
                }
                for p in points {
                    let mark=NSBezierPath(ovalIn:NSRect(x:p.x-radius,y:p.y-radius,width:radius*2,height:radius*2))
                    style.high.setFill();mark.fill()
                    style.ink.setStroke();mark.lineWidth=1.6;mark.stroke()
                }
            }
        }
    }
}

final class TokenChartController:NSObject,NSWindowDelegate {
    private var options=StatisticsOptions()
    var isOpen:Bool {window != nil}
    var visibleWindowFrame:NSRect? {
        guard let window,window.isVisible,!window.isMiniaturized,window.isOnActiveSpace,window.occlusionState.contains(.visible) else{return nil}
        return window.frame
    }
    #if REMIMATE_DEMO
    var demoWindow:NSWindow? {precondition(demoBundle);return window}
    #endif
    private var plusAccount:(()->String?)?
    private var shownAccount:String?
    private var exhaustionGroup:NSStackView?
    private var averagePeriod:NSSegmentedControl?
    private var averageSummary:NSTextField?
    private var plusHelpText=""
    private var windowUsage:((Int)->[PlusWindowSample]?)?
    private var clearWindowUsage:(()->Bool)?
    private var windowUsageGroup:NSStackView?
    private var usagePeriod:NSSegmentedControl?
    private var usageSummary:NSTextField?
    private var usageBars:PlusWindowUsageBars?
    private var usageDetail:NSButton?
    private var usagePopover:NSPopover?
    private var modeSelector:NSSegmentedControl?
    private var groupSelector:NSSegmentedControl?
    private var detailsButton:NSButton?
    private var style:BubbleStyle = .blossom
    private var window:NSWindow?
    private var root:URL?
    private var sessionsAuthorized:(()->Bool)?
    private var quotaAuthorized:(()->Bool)?
    private var plusStore:PlusExhaustionStore?
    private var renewalStore:SubscriptionDateStore?
    private var resetCredits:(()->Int?)?
    private var resetUITimer:Timer?
    private var lease:TokenScanLease?
    private var sessionWasAuthorized=false
    private var period:NSSegmentedControl?
    private var bars:TokenBarsView?
    private var tokenTotal:NSTextField?
    private var tokenHelpText=""
    private var tokenInfo:NSButton?
    private var helpPopover:NSPopover?
    private var mainStack:NSStackView?
    private var plusGroup:NSStackView?
    private var plusSummary:NSTextField?
    private var resetSummary:NSTextField?
    private var dateKind:NSSegmentedControl?
    private var picker:NSDatePicker?
    private var dateSummary:NSTextField?
    private var dateEditRow:NSStackView?
    private var dateSummaryRow:NSStackView?
    private var dateCancel:NSButton?
    private var clearDate:NSButton?
    private var dateEditor=SubscriptionDateEditor(stored:nil)
    private var refreshButton:NSButton?

    /// Must be called from the main thread by the explicitly selected menu.
    func show(root:URL,sessionsAuthorized:@escaping ()->Bool,plusStore:PlusExhaustionStore,
              quotaAuthorized:@escaping ()->Bool,renewalStore:SubscriptionDateStore,
              plusAccount:@escaping ()->String? = {nil},resetCredits:@escaping ()->Int?,windowUsage:((Int)->[PlusWindowSample]?)?=nil,clearWindowUsage:(()->Bool)?=nil,options:()->StatisticsOptions,style:()->BubbleStyle){
        let selected=options(),theme=style()
        let reuse=window != nil && self.options==selected && self.root==root
        if !reuse {closeAndClear()}
        else if self.style != theme {applyTheme(theme)}
        self.options=selected;self.style=theme;self.plusAccount=plusAccount;self.windowUsage=windowUsage;self.clearWindowUsage=clearWindowUsage
        precondition(Thread.isMainThread)
        self.root=root;self.sessionsAuthorized=sessionsAuthorized;self.quotaAuthorized=quotaAuthorized
        self.plusStore=plusStore;self.renewalStore=renewalStore;self.resetCredits=resetCredits
        if window==nil {makeWindow()}
        if (self.options.resetCredits || self.options.plusExhaustion || self.options.plusWindowUsage),resetUITimer==nil {
            let timer=Timer(timeInterval:5,repeats:true){[weak self] _ in self?.refreshCreditsAndAccount()}
            resetUITimer=timer;RunLoop.main.add(timer,forMode:.common)
        }
        if self.options.subscriptionDate && !reuse {restoreDate()}
        refreshLiveDetails()
        let allowed=sessionsAuthorized()
        // Revalidate scope even if the previous denied flag was already false.
        if !allowed || !quotaAuthorized() {helpPopover?.close();helpPopover=nil}
        if !reuse || !allowed || allowed != sessionWasAuthorized {refreshTokens()}
        #if REMIMATE_DEMO
        if demoBundle { return }
        #endif
        if let window {UtilityWindowPresentation.show(window)}
    }
    func updateAppearance(_ next:BubbleStyle){if window != nil && style != next {applyTheme(next);style=next}}
    private func applyTheme(_ next:BubbleStyle){
        let previous=style
        window?.appearance=next.panelAppearance;window?.backgroundColor=next.low
        func recolor(_ view:NSView){
            if let bar=view as? TokenBarsView {bar.style=next;bar.needsDisplay=true}
            if let bar=view as? PlusWindowUsageBars {bar.theme=next}
            if let field=view as? NSTextField {
                if field.textColor==previous.sub {field.textColor=next.sub}
                else if field.textColor==previous.ink {field.textColor=next.ink}
            }
            if let text=view as? NSTextView {
                if text.textColor==previous.ink {text.textColor=next.ink}
                if text.backgroundColor==previous.low {text.backgroundColor=next.low}
            }
            if let button=view as? NSButton,button.title=="ⓘ" {
                let title=NSMutableAttributedString(attributedString:button.attributedTitle)
                title.addAttribute(.foregroundColor,value:next.ink,range:NSRange(location:0,length:title.length))
                button.attributedTitle=title;button.contentTintColor=next.ink
            }
            view.subviews.forEach(recolor)
        }
        if let content=window?.contentView {recolor(content)}
        if let content=helpPopover?.contentViewController?.view {if content.wantsLayer {content.layer?.backgroundColor=next.low.cgColor};recolor(content)}
    }
    /// Call immediately after either existing privacy permission changes.
    /// Keep independently authorized sections and manually saved date visible.
    func authorizationChanged(){
        precondition(Thread.isMainThread)
        guard window != nil else {return}
        helpPopover?.close();helpPopover=nil
        refreshLiveDetails()
        if sessionsAuthorized?() != true || !sessionWasAuthorized {refreshTokens()}
    }
    /// Called on agent termination or explicit teardown. No stale private
    /// statistics remain in controls or background completion closures.
    func closeAndClear(){
        precondition(Thread.isMainThread)
        cancelScan()
        let old=window;window=nil;old?.delegate=nil;old?.close()
        clearReferences()
    }
    func windowWillClose(_ notification:Notification){
        guard (notification.object as AnyObject?) === window else{return}
        cancelScan();window=nil;clearReferences()
    }
    private func clearReferences(){
        resetUITimer?.invalidate();resetUITimer=nil
        helpPopover?.close();helpPopover=nil
        bars?.report=nil;plusSummary?.stringValue="";resetSummary?.stringValue="";tokenTotal?.stringValue=""
        tokenHelpText="";tokenInfo=nil;mainStack=nil
        plusAccount=nil;shownAccount=nil;exhaustionGroup=nil;averagePeriod=nil;averageSummary=nil;plusHelpText="";modeSelector=nil;groupSelector=nil;detailsButton=nil
        usagePopover?.close();usagePopover=nil;usageBars?.samples=[];usageSummary?.stringValue=""
        windowUsage=nil;clearWindowUsage=nil;windowUsageGroup=nil;usagePeriod=nil;usageSummary=nil;usageBars=nil;usageDetail=nil
        root=nil;sessionsAuthorized=nil;quotaAuthorized=nil;plusStore=nil;renewalStore=nil;resetCredits=nil
        period=nil;bars=nil;tokenTotal=nil;plusGroup=nil;plusSummary=nil;resetSummary=nil;dateKind=nil;picker=nil;dateSummary=nil
        dateEditRow=nil;dateSummaryRow=nil;dateCancel=nil;dateEditor=SubscriptionDateEditor(stored:nil);clearDate=nil;refreshButton=nil
        sessionWasAuthorized=false
    }
    private func cancelScan(){
        lease?.cancel();lease=nil
    }
    private func label(_ value:String,size:CGFloat=12,weight:NSFont.Weight = .regular,color:NSColor = .labelColor)->NSTextField{
        let field=NSTextField(labelWithString:value);field.font=NSFont.systemFont(ofSize:size,weight:weight);field.textColor=color == .secondaryLabelColor ? style.sub:style.ink
        field.maximumNumberOfLines=0;field.lineBreakMode = .byWordWrapping
        return field
    }
    private func makeWindow(){
        let win=NSPanel(contentRect:NSRect(x:0,y:0,width:650,height:635),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        win.appearance=style.panelAppearance;win.backgroundColor=style.low;win.title="统计与套餐 · RemiMate";win.isReleasedWhenClosed=false;UtilityWindowPresentation.configureFloating(win);win.delegate=self;win.center()
        let stack=NSStackView();stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=10;stack.detachesHiddenViews=true
        mainStack=stack
        stack.translatesAutoresizingMaskIntoConstraints=false
        guard let content=win.contentView else{return}
        content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:20),
            stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-20),
            stack.topAnchor.constraint(equalTo:content.topAnchor,constant:18),
            stack.bottomAnchor.constraint(lessThanOrEqualTo:content.bottomAnchor,constant:-18)])
        func full(_ view:NSView){stack.addArrangedSubview(view);view.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true}
        if !options.dailyHistory && !options.plusExhaustion && !options.resetCredits && !options.subscriptionDate && !options.plusWindowUsage {
            full(label("在「统计与套餐」中开启项目。"))
        }
        if options.dailyHistory {
        let title=label("Token 消耗统计",size:19,weight:.semibold)
        let help=helpButton("Token 统计说明",action:#selector(showTokenHelp));tokenInfo=help
        full(header([title,help]))
        let toolbar=NSStackView();toolbar.orientation = .horizontal;toolbar.alignment = .centerY;toolbar.spacing=8
        let selector=NSSegmentedControl(labels:TokenHistoryPeriod.allCases.map(\.label),trackingMode:.selectOne,target:self,action:#selector(changePeriod))
        selector.selectedSegment=0;period=selector;toolbar.addArrangedSubview(selector)
        let refresh=NSButton(title:"刷新",target:self,action:#selector(refreshClicked));refreshButton=refresh;toolbar.addArrangedSubview(refresh)
        let detail=NSButton(title:"明细",target:self,action:#selector(showDetails));detailsButton=detail;toolbar.addArrangedSubview(detail)
        full(toolbar)
        let groups=NSSegmentedControl(labels:TokenChartGranularity.allCases.map(\.label),trackingMode:.selectOne,target:self,action:#selector(changeChart))
        groups.selectedSegment=0;groupSelector=groups
        let modes=NSSegmentedControl(labels:TokenChartMode.allCases.map(\.label),trackingMode:.selectOne,target:self,action:#selector(changeChart))
        modes.selectedSegment=0;modeSelector=modes
        full(header([groups,modes]))
        let total=label("暂无已知用量",size:15,weight:.semibold);tokenTotal=total;full(total)
        let bar=TokenBarsView(frame:.zero);bar.style=style;bar.heightAnchor.constraint(equalToConstant:220).isActive=true
        bars=bar;full(bar)
        }
        if options.plusExhaustion || options.resetCredits {
        let plus=NSStackView();plus.orientation = .vertical;plus.alignment = .leading;plus.spacing=5
        if options.plusExhaustion {
        let exhaustion=NSStackView();exhaustion.orientation = .vertical;exhaustion.alignment = .leading;exhaustion.spacing=5
        exhaustionGroup=exhaustion;plus.addArrangedSubview(exhaustion)
        exhaustion.widthAnchor.constraint(equalTo:plus.widthAnchor).isActive=true
        let plusTitle=label("Plus 5 小时触底",size:14,weight:.semibold)
        let plusHeader=NSStackView();plusHeader.orientation = .horizontal;plusHeader.alignment = .centerY;plusHeader.spacing=10
        plusHeader.addArrangedSubview(plusTitle)
        plusHeader.addArrangedSubview(helpButton("Plus 触底统计说明",action:#selector(showPlusHelp)))
        plusHeader.addArrangedSubview(NSButton(title:"清除本机记录…",target:self,action:#selector(clearPlus)))
        exhaustion.addArrangedSubview(plusHeader)
        let summary=label("",size:12);plusSummary=summary;exhaustion.addArrangedSubview(summary)
        summary.widthAnchor.constraint(equalTo:exhaustion.widthAnchor).isActive=true
        let avg=NSSegmentedControl(labels:["7 天","30 天","60 天","90 天"],trackingMode:.selectOne,target:self,action:#selector(changeAverage))
        avg.selectedSegment=0;averagePeriod=avg
        let average=label("日均：—",size:12);averageSummary=average
        exhaustion.addArrangedSubview(header([avg,average]))
        }
        if options.resetCredits {
        let reset=label("可用重置：未知",size:12,weight:.medium);reset.toolTip="最近有效查询（60 秒内）；仅显示可用次数，不执行重置。";resetSummary=reset;plus.addArrangedSubview(reset)
        reset.widthAnchor.constraint(equalTo:plus.widthAnchor).isActive=true
        }
        plusGroup=plus;full(plus)
        }
        if options.plusWindowUsage {
            let group=NSStackView();group.orientation = .vertical;group.alignment = .leading;group.spacing=5
            windowUsageGroup=group
            group.addArrangedSubview(header([label("Plus 5 小时触底用量",size:14,weight:.semibold),
                helpButton("Plus 5 小时触底用量说明",action:#selector(showWindowUsageHelp)),
                NSButton(title:"清除本机记录…",target:self,action:#selector(clearUsage))]))
            let filter=NSSegmentedControl(labels:["7 天","30 天","60 天","90 天"],trackingMode:.selectOne,target:self,action:#selector(changeUsagePeriod))
            filter.selectedSegment=0;usagePeriod=filter
            let details=NSButton(title:"明细",target:self,action:#selector(showUsageDetails));usageDetail=details
            group.addArrangedSubview(header([filter,details]))
            let total=label("本机已知样本均值：—",size:12);total.isSelectable=true;usageSummary=total;group.addArrangedSubview(total)
            total.widthAnchor.constraint(equalTo:group.widthAnchor).isActive=true
            let graph=PlusWindowUsageBars(frame:.zero);graph.theme=style;graph.setAccessibilityElement(true);graph.setAccessibilityRole(.group)
            group.addArrangedSubview(graph);graph.widthAnchor.constraint(equalTo:group.widthAnchor).isActive=true;graph.heightAnchor.constraint(equalToConstant:55).isActive=true;usageBars=graph
            full(group)
        }
        if options.subscriptionDate {
        full(header([label("套餐日期（手动记录）",size:14,weight:.semibold),helpButton("套餐日期说明",action:#selector(showDateHelp))]))
        let dateRow=NSStackView();dateRow.orientation = .horizontal;dateRow.alignment = .centerY;dateRow.spacing=8
        let kind=NSSegmentedControl(labels:["续费日","到期日"],trackingMode:.selectOne,target:nil,action:nil)
        kind.selectedSegment=0;dateKind=kind;dateRow.addArrangedSubview(kind)
        let date=NSDatePicker();date.datePickerStyle = .textFieldAndStepper;date.datePickerElements = .yearMonthDay
        date.dateValue=Date();picker=date;dateRow.addArrangedSubview(date)
        dateRow.addArrangedSubview(NSButton(title:"保存",target:self,action:#selector(saveDate)))
        let cancel=NSButton(title:"取消",target:self,action:#selector(cancelDateEdit));dateCancel=cancel;dateRow.addArrangedSubview(cancel)
        let clear=NSButton(title:"清除",target:self,action:#selector(clearManualDate));clearDate=clear;dateRow.addArrangedSubview(clear)
        dateEditRow=dateRow;stack.addArrangedSubview(dateRow)
        let dateStatus=label("未设置套餐日期。",size:12);dateSummary=dateStatus
        let summary=header([dateStatus,NSButton(title:"修改",target:self,action:#selector(editDate))])
        dateSummaryRow=summary;stack.addArrangedSubview(summary)
        }
        window=win
        resizeToFit()
        win.center()
    }
    private func header(_ views:[NSView])->NSStackView {
        let row=NSStackView(views:views);row.orientation = .horizontal;row.alignment = .centerY;row.spacing=8
        return row
    }
    private func helpButton(_ title:String,action:Selector)->NSButton {
        let button=NSButton(title:"ⓘ",target:self,action:action)
        // Inline system tint can be nearly invisible against a custom card
        // palette. Use its already contrast-verified main ink instead.
        button.isBordered=false
        button.attributedTitle=NSAttributedString(string:"ⓘ",attributes:[
            .font:NSFont.systemFont(ofSize:16,weight:.semibold),.foregroundColor:style.ink])
        button.contentTintColor=style.ink
        button.widthAnchor.constraint(equalToConstant:26).isActive=true
        button.heightAnchor.constraint(equalToConstant:24).isActive=true
        button.toolTip=title;button.setAccessibilityLabel(title)
        return button
    }
    private func showHelp(_ text:String,from button:NSButton){
        helpPopover?.close()
        let detail=NSTextField(wrappingLabelWithString:text)
        detail.font=NSFont.systemFont(ofSize:13);detail.textColor=style.ink
        detail.preferredMaxLayoutWidth=284
        let controller=NSViewController()
        let content=NSView();content.wantsLayer=true;content.layer?.backgroundColor=style.low.cgColor
        detail.translatesAutoresizingMaskIntoConstraints=false;content.addSubview(detail)
        NSLayoutConstraint.activate([detail.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:12),
            detail.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-12),detail.topAnchor.constraint(equalTo:content.topAnchor,constant:12),
            detail.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-12),detail.widthAnchor.constraint(equalToConstant:284)])
        controller.view=content
        let popover=NSPopover();popover.behavior = .transient;popover.contentViewController=controller
        popover.contentSize=NSSize(width:308,height:max(72,detail.fittingSize.height+24));helpPopover=popover
        #if REMIMATE_DEMO
        // Exercise the same action and popover construction in the offscreen
        // fixture without displaying a transient window on the owner's desktop.
        if demoBundle {return}
        #endif
        popover.show(relativeTo:button.bounds,of:button,preferredEdge:.maxY)
    }
    @objc private func showTokenHelp(_ sender:NSButton){showHelp(tokenHelpText+"\n"+TokenStatisticsDisclaimer.full,from:sender)}
    @objc private func showPlusHelp(_ sender:NSButton){showHelp(plusHelpText,from:sender)}
    @objc private func showDateHelp(_ sender:NSButton){showHelp("手动记录的套餐日期，不是额度重置时间。可随时修改。",from:sender)}
    private func resizeToFit(){
        guard let window,let mainStack else{return}
        window.contentView?.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width:650,height:max(110,mainStack.fittingSize.height+44)))
    }
    @objc private func changePeriod(){refreshTokens()}
    @objc private func changeAverage(){refreshPlus()}
    @objc private func changeChart(){
        bars?.granularity=TokenChartGranularity(rawValue:groupSelector?.selectedSegment ?? 0) ?? .daily
        bars?.mode=TokenChartMode(rawValue:modeSelector?.selectedSegment ?? 0) ?? .bars
    }
    @objc private func showDetails(_ sender:NSButton){
        guard sessionsAuthorized?()==true,let bars,bars.report != nil else{return}
        helpPopover?.close()
        let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:420,height:340))
        scroll.hasVerticalScroller=true;scroll.drawsBackground=false
        let detail=NSTextView(frame:NSRect(x:0,y:0,width:400,height:340))
        detail.isEditable=false;detail.isSelectable=true;detail.isVerticallyResizable=true
        detail.autoresizingMask=[.width];detail.textContainer?.widthTracksTextView=true
        detail.textContainerInset=NSSize(width:12,height:12);detail.drawsBackground=true;detail.backgroundColor=style.low
        detail.string=bars.listText+"\n\n"+TokenStatisticsDisclaimer.full;detail.textColor=style.ink;detail.font=NSFont.monospacedDigitSystemFont(ofSize:13,weight:.regular)
        scroll.documentView=detail
        let controller=NSViewController();controller.view=scroll
        let pop=NSPopover();pop.behavior = .transient;pop.contentViewController=controller;pop.contentSize=NSSize(width:420,height:340);helpPopover=pop
        #if REMIMATE_DEMO
        if demoBundle {return}
        #endif
        pop.show(relativeTo:sender.bounds,of:sender,preferredEdge:.maxY)
    }
    @objc private func refreshClicked(){refreshLiveDetails();refreshTokens();restoreDateSummary()}
    private func refreshTokens(){
        cancelScan();bars?.report=nil;detailsButton?.isEnabled=false
        guard options.dailyHistory else{return}
        let allowed=sessionsAuthorized?()==true
        sessionWasAuthorized=allowed
        period?.isEnabled=allowed;groupSelector?.isEnabled=allowed;modeSelector?.isEnabled=allowed
        refreshButton?.isEnabled=allowed || quotaAuthorized?()==true
        guard allowed,let root=root else{
            tokenTotal?.stringValue="本地任务日志未授权"
            tokenHelpText="在「数据与隐私」授权本地任务日志后可统计。"
            bars?.explanation="Token 历史不可用"
            return
        }
        let requested=TokenHistoryPeriod.allCases[max(0,min(2,period?.selectedSegment ?? 0))].days
        let flag=TokenScanLease();lease=flag
        tokenTotal?.stringValue="正在统计…";bars?.explanation="读取本地记录…"
        tokenHelpText="输入+输出，缓存和推理不重复计；非套餐扣减。"
        DispatchQueue.global(qos:.utility).async{[weak self] in
            let result=TokenDailyHistory.scan(root:root,days:requested,cancelled:flag.cancelled)
            DispatchQueue.main.async{[weak self] in
                guard let self=self,self.lease===flag,!flag.cancelled(),self.window != nil,
                      self.sessionsAuthorized?()==true else{return}
                self.lease=nil
                self.bars?.report=result;self.detailsButton?.isEnabled=result != nil
                if let report=result {
                    self.tokenTotal?.stringValue=report.knownTotal.map{"近 \(requested) 天已知合计：\(TokenBatchSnapshot.number($0)) Token"+(report.boundedOrIncomplete ? " · 部分记录":"")} ?? "近 \(requested) 天无可确认的 Token 记录"
                    self.tokenHelpText="本机已知 Token（输入+输出；最多 48 文件/24 MiB），非完整账单。周一分周，仅计区间内已知日；组合图同值，未知断线。— 未知，不计为 0。\(report.boundedOrIncomplete ? " 部分记录缺失。" : "")"
                } else {
                    self.tokenTotal?.stringValue="暂无可确认记录";self.bars?.explanation="无可用数据"
                    self.tokenHelpText="— 未知；未观察到的消耗不计为 0。"
                }
            }
        }
    }
    func refreshLiveDetails(){
        precondition(Thread.isMainThread)
        guard window != nil else{return}
        refreshPlus();refreshWindowUsage()
    }
    private func refreshCreditsAndAccount(){
        let current=quotaAuthorized?()==true ? plusAccount?():nil
        if current != shownAccount {refreshPlus()} else {refreshResetCredits()}
        refreshWindowUsage()
    }
    private var usageDays:Int {[7,30,60,90][max(0,min(3,usagePeriod?.selectedSegment ?? 0))]}
    private func refreshWindowUsage(){
        guard options.plusWindowUsage,windowUsageGroup != nil else{return}
        let samples=sessionsAuthorized?()==true && quotaAuthorized?()==true ? windowUsage?(usageDays):nil
        windowUsageGroup?.isHidden=samples==nil
        usageBars?.samples=samples ?? [];usageDetail?.isEnabled=samples?.isEmpty==false
        let known=samples?.compactMap(\.knownTokens) ?? []
        let average=known.isEmpty ? nil:Double(known.reduce(0.0){$0+Double($1)})/Double(known.count)
        let value=average.flatMap{n in n.isFinite && n>=0 && n<Double(Int64.max) ? TokenBatchSnapshot.number(Int64(n.rounded())):nil} ?? "—"
        usageSummary?.stringValue="本机已知样本均值："+value+" tok · "+String(known.count)+"/"+String(samples?.count ?? 0)+" 个窗口"+(known.isEmpty ? "":" · 部分")
        if samples==nil {usagePopover?.close();if helpPopover===usagePopover {helpPopover=nil};usagePopover=nil}
        resizeToFit()
    }
    @objc private func changeUsagePeriod(){refreshWindowUsage()}
    @objc private func showWindowUsageHelp(_ sender:NSButton){
        showHelp("只统计已触底的 Plus 5 小时窗口，每窗记录一次；未触底不纳入。数值为本机可观察的 Token 消耗，其他设备、缺失日志可能导致部分或未知。均值只计已知样本；— 不代表 0。仅供参考，非官方套餐扣减。",from:sender);usagePopover=helpPopover
    }
    @objc private func showUsageDetails(_ sender:NSButton){
        guard sessionsAuthorized?()==true,quotaAuthorized?()==true,let samples=windowUsage?(usageDays),!samples.isEmpty else{return}
        helpPopover?.close()
        let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:440,height:300));scroll.hasVerticalScroller=true
        let text=NSTextView(frame:NSRect(x:0,y:0,width:420,height:300));text.isEditable=false;text.isSelectable=true;text.isVerticallyResizable=true
        text.autoresizingMask=[.width];text.textContainer?.widthTracksTextView=true;text.textColor=style.ink;text.backgroundColor=style.low
        text.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
        let f=DateFormatter();f.dateFormat="MM-dd HH:mm"
        text.string=samples.reversed().map{sample in
            f.string(from:Date(timeIntervalSince1970:sample.windowStart))+" 至 "+f.string(from:Date(timeIntervalSince1970:sample.resetAt))+"\n触底 "+f.string(from:Date(timeIntervalSince1970:sample.exhaustedAt))+" · 本机 "+(sample.knownTokens.map{TokenBatchSnapshot.number($0)+" tok（部分）"} ?? "—")+"\n"
        }.joined(separator:"\n")
        scroll.documentView=text
        let controller=NSViewController();controller.view=scroll
        let pop=NSPopover();pop.behavior = .transient;pop.contentViewController=controller;pop.contentSize=NSSize(width:440,height:300);helpPopover=pop;usagePopover=pop
        #if REMIMATE_DEMO
        if demoBundle{return}
        #endif
        pop.show(relativeTo:sender.bounds,of:sender,preferredEdge:.maxY)
    }
    @objc private func clearUsage(){
        guard sessionsAuthorized?()==true,quotaAuthorized?()==true,windowUsage?(usageDays) != nil else{return}
        let alert=NSAlert();alert.messageText="清除本机触底前 Token 记录？";alert.informativeText="只删除本机观察到的触底前 Token 样本，不改变套餐或其他统计。"
        alert.addButton(withTitle:"清除");alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn,sessionsAuthorized?()==true,quotaAuthorized?()==true else{return}
        if clearWindowUsage?()==true {refreshWindowUsage()} else {usageSummary?.stringValue="无法清除本机记录"}
    }
    private func refreshPlus(){
        let allowed=quotaAuthorized?()==true
        let key=allowed && options.plusExhaustion ? plusAccount?():nil
        shownAccount=key
        exhaustionGroup?.isHidden=key==nil
        plusGroup?.isHidden = !allowed || (key==nil && !options.resetCredits)
        plusSummary?.stringValue="";averageSummary?.stringValue="";resetSummary?.stringValue="";plusHelpText=""
        refreshResetCredits()
        guard allowed,let key,let store=plusStore else{resizeToFit();return}
        let now=Date().timeIntervalSince1970
        let periods=[1,7,30,60,90]
        let reports=periods.map{store.summary(days:$0,now:now,authorized:true,accountKey:key)}
        let counts=zip(periods,reports).map{days,value -> String in
            let label=days==1 ? "今天":"近 \(days) 天"
            guard let value,let count=value.knownTotal else{return label+" —"}
            return label+" \(count) 次"+(value.observedDays<days ? "*":"")
        }
        plusSummary?.stringValue=counts.joined(separator:"   ·   ")
        let days=[7,30,60,90][max(0,min(3,averagePeriod?.selectedSegment ?? 0))]
        let selected=reports[periods.firstIndex(of:days)!]
        let average=selected?.observedDailyAverage.map{String(format:"%.1f",$0).replacingOccurrences(of:"\\.0$",with:"",options:.regularExpression)} ?? "—"
        averageSummary?.stringValue="日均："+average+(selected?.observedDailyAverage==nil ? "":" 次")
        let coverage=zip(periods,reports).map{days,value in "\(days) 天：\(value?.observedDays ?? 0) 天"}.joined(separator:"；")
        plusHelpText="当前 Plus 账号本机观察，每个 5 小时窗口触底只计一次。— 未知，* 部分覆盖。日均按已观察日计算（已知 0 计入）。\n"+coverage+"（已观察日）。"
        resizeToFit()
    }
    private func refreshResetCredits(){
        guard window != nil,options.resetCredits else{return}
        guard quotaAuthorized?()==true else{resetSummary?.stringValue="";return}
        resetSummary?.stringValue="可用重置："+(resetCredits?().flatMap{$0>=0 ? String($0)+" 次":nil} ?? "未知")
    }
    @objc private func clearPlus(){
        guard options.plusExhaustion,quotaAuthorized?()==true,let key=plusAccount?(),let store=plusStore else{return}
        let alert=NSAlert();alert.messageText="清除本机 Plus 触底记录？";alert.informativeText="只删除此设备观察到的触底统计，不影响账号、套餐或其他设备。"
        alert.addButton(withTitle:"清除");alert.addButton(withTitle:"取消")
        guard alert.runModal() == .alertFirstButtonReturn,quotaAuthorized?()==true,plusAccount?()==key else{return}
        if !store.clear(){plusSummary?.stringValue="无法清除本机记录，请检查本地存储权限。";return}
        refreshPlus()
    }
    private func restoreDate(){
        dateEditor=SubscriptionDateEditor(stored:renewalStore?.load())
        fillDateEditor()
        restoreDateSummary()
    }
    private func fillDateEditor(){
        if let value=dateEditor.stored,let date=value.pickerDate(){
            dateKind?.selectedSegment=value.kind == .renewal ? 0:1;picker?.dateValue=date
        }else{dateKind?.selectedSegment=0;picker?.dateValue=Date()}
    }
    private func restoreDateSummary(){
        guard options.subscriptionDate else{return}
        dateEditRow?.isHidden = !dateEditor.isEditing
        dateSummaryRow?.isHidden = dateEditor.isEditing
        dateCancel?.isEnabled=dateEditor.stored != nil
        clearDate?.isEnabled=dateEditor.stored != nil
        if let value=dateEditor.stored {
            let remaining=value.daysRemaining()
            let detail=remaining>0 ? "还有 \(remaining) 天":remaining==0 ? "今天":"已过日期，请核对"
            dateSummary?.stringValue="手动记录\(value.kind.title)：\(value.dateLabel) · \(detail)"
        } else {dateSummary?.stringValue="未设置套餐日期。"}
        resizeToFit()
    }
    @objc private func editDate(){
        guard options.subscriptionDate else{return}
        dateEditor.beginEditing();fillDateEditor();restoreDateSummary()
    }
    @objc private func cancelDateEdit(){
        guard options.subscriptionDate else{return}
        dateEditor.cancel();fillDateEditor();restoreDateSummary()
    }
    @objc private func saveDate(){
        guard options.subscriptionDate,let date=picker?.dateValue,let store=renewalStore else{return}
        let kind:SubscriptionDateKind=dateKind?.selectedSegment==1 ? .expiry:.renewal
        guard let value=SubscriptionDate(kind:kind,date:date) else{return}
        store.save(value);dateEditor.didSave(value);restoreDateSummary()
    }
    @objc private func clearManualDate(){
        guard options.subscriptionDate else{return}
        renewalStore?.clear();dateEditor.didClear();fillDateEditor();restoreDateSummary()
    }
}

#if REMIMATE_DEMO
extension TokenChartController {
    static func checkDemo(in directory:URL) {
        precondition(demoBundle)
        var focusActions=[String]()
        UtilityWindowPresentation.perform(minimized:true,activate:{focusActions.append("activate")},restore:{focusActions.append("restore")},front:{focusActions.append("front")})
        precondition(focusActions==["activate","restore","front"])
        focusActions.removeAll()
        UtilityWindowPresentation.perform(minimized:false,activate:{focusActions.append("activate")},restore:{focusActions.append("restore")},front:{focusActions.append("front")})
        precondition(focusActions==["activate","front"])
        precondition(NSWindow.Level.floating.rawValue>NSWindow.Level.normal.rawValue && NSWindow.Level.floating.rawValue<NSWindow.Level.modalPanel.rawValue)
        let controller=TokenChartController()
        let suite="local.gptassistant.demo.chart."+UUID().uuidString
        let prefs=UserDefaults(suiteName:suite)!
        defer {prefs.removePersistentDomain(forName:suite)}
        let store=PlusExhaustionStore(fileURL:directory.appendingPathComponent("synthetic-plus.json"))
        var online=true,reads=0
        var verifiedKey:String?=String(repeating:"a",count:64)
        func setup(_ options:StatisticsOptions,_ style:BubbleStyle,authorized:Bool=false) {
            controller.show(root:directory,sessionsAuthorized:{authorized},plusStore:store,quotaAuthorized:{online},
                renewalStore:SubscriptionDateStore(defaults:prefs),plusAccount:{verifiedKey},resetCredits:{reads+=1;return 0},
                options:{options},style:{style})
            controller.window?.contentView?.layoutSubtreeIfNeeded()
        }
        setup(StatisticsOptions(),.blossom)
        precondition(controller.bars==nil && controller.picker==nil && controller.plusGroup==nil && reads==0)
        setup(StatisticsOptions(subscriptionDate:true),.mist)
        precondition(controller.picker != nil && controller.plusGroup==nil && reads==0)
        func buttons(_ view:NSView)->[NSButton]{
            view.subviews.compactMap{$0 as? NSButton}+view.subviews.flatMap(buttons)
        }
        func button(_ name:String)->NSButton? {buttons(controller.window!.contentView!).first{$0.title==name}}
        controller.dateKind?.selectedSegment=1
        controller.saveDate()
        precondition(button("修改") != nil && controller.dateEditRow?.isHidden==true && controller.dateSummaryRow?.isHidden==false)
        controller.editDate()
        precondition(controller.dateEditRow?.isHidden==false && controller.dateSummaryRow?.isHidden==true)
        controller.cancelDateEdit()
        precondition(controller.dateEditRow?.isHidden==true)
        controller.clearManualDate()
        precondition(controller.dateEditRow?.isHidden==false && controller.dateEditor.stored==nil)
        setup(StatisticsOptions(plusExhaustion:true),.pearl)
        precondition(controller.plusSummary != nil && controller.resetSummary==nil && reads==0 && controller.exhaustionGroup?.isHidden==false)
        precondition(controller.averageSummary?.stringValue.hasPrefix("日均：")==true && controller.plusHelpText.contains("已观察日") && controller.plusHelpText.contains("— 未知"))
        let same=controller.window
        setup(StatisticsOptions(plusExhaustion:true),.pearl)
        precondition(controller.window===same && controller.window?.hidesOnDeactivate==false && controller.window?.level == .floating)
        verifiedKey=nil;controller.refreshLiveDetails();precondition(controller.exhaustionGroup?.isHidden==true)
        verifiedKey=String(repeating:"a",count:64);controller.refreshLiveDetails()
        setup(StatisticsOptions(resetCredits:true),.lunar)
        precondition(controller.plusSummary==nil && controller.resetSummary?.stringValue=="可用重置：0 次" && controller.resetSummary?.toolTip?.contains("不执行重置")==true)
        online=false;controller.authorizationChanged()
        precondition(controller.resetSummary?.stringValue=="" && controller.plusGroup?.isHidden==true)
        online=true
        func capture(_ name:String,_ style:BubbleStyle){
            let content=controller.window!.contentView!
            content.layoutSubtreeIfNeeded()
            let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds)!
            content.cacheDisplay(in:content.bounds,to:bitmap)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)
            style.low.setFill()
            content.bounds.fill(using:.destinationOver)
            NSGraphicsContext.restoreGraphicsState()
            try! bitmap.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent(name+".png"))
        }
        for style in BubbleStyle.allCases {
            // Each screenshot begins with a fresh denied fixture. Reuse is
            // tested separately with an injected authorized observation.
            controller.closeAndClear()
            setup(StatisticsOptions(dailyHistory:true,plusExhaustion:true,subscriptionDate:true,resetCredits:true),style)
            let help=buttons(controller.window!.contentView!).filter{$0.title=="ⓘ"}
            precondition(help.count==3)
            for button in help {
                precondition(button.isEnabled && button.bounds.width>=24 && button.bounds.height>=24)
                precondition(button.accessibilityLabel()==button.toolTip && button.toolTip?.isEmpty==false)
                precondition((button.attributedTitle.attribute(.foregroundColor,at:0,effectiveRange:nil) as? NSColor)==style.ink)
            }
            let view=controller.bars!
            precondition(controller.lease==nil && controller.period?.isEnabled==false)
            for count in [7,30,90] {
                let calendar=Calendar.current
                let days: [DailyTokenDay] = (0..<count).map { (i: Int) -> DailyTokenDay in
                    let dayOffset: Int = i - count + 1
                    let date: Date = calendar.date(byAdding: .day, value: dayOffset, to: Date())!
                    let knownTokens: Int64? = i == 0 ? nil : (Int64(i) - 1) * 302_666_667
                    return DailyTokenDay(date: date, knownTokens: knownTokens)
                }
                let knownTotal: Int64 = days.compactMap { (day: DailyTokenDay) -> Int64? in
                    day.knownTokens
                }.reduce(Int64(0), +)
                view.report=DailyTokenReport(days:days,calendar:calendar,knownTotal:knownTotal,filesRead:1,boundedOrIncomplete:true)
                controller.period?.selectedSegment=count==7 ? 0:count==30 ? 1:2
                controller.period?.isEnabled=true
                controller.tokenTotal?.stringValue="近 \(count) 天已知合计：\(TokenBatchSnapshot.number(view.report!.knownTotal!)) Token"
                controller.tokenHelpText="合成数据 · — 为未知，0 为已观察到的零消耗。缓存和推理未重复计入。"
                precondition(view.toolTip!.contains("未知") && view.toolTip!.contains("：0 已知 Token"))
                precondition(!view.listText.contains("：未知") && view.listText.contains("：0 已知 Token"))
                precondition(view.listText.split(separator:"\n").count==count,"known days plus single list heading")

                let content=controller.window!.contentView!
                content.layoutSubtreeIfNeeded()
                precondition(view.bounds.width>500 && view.bounds.height>=219)
                capture("stats-\(style.rawValue)-\(count)",style)
                for group in TokenChartGranularity.allCases {
                    controller.groupSelector?.selectedSegment=group.rawValue
                    for mode in TokenChartMode.allCases {
                        controller.modeSelector?.selectedSegment=mode.rawValue;controller.changeChart()
                        precondition(view.mode==mode && view.granularity==group)
                        precondition(view.buckets.compactMap(\.knownTokens).reduce(0,+)==view.report!.knownTotal)
                        precondition(!view.listText.contains("：未知"))
                        let knownRows=view.buckets.filter{$0.knownTokens != nil}.count
                        precondition(view.listText.split(separator:"\n").count==knownRows+1)
                        if group == .weekly {precondition(view.listText.contains("已观察"))}

                        if style == .blossom && count==90 {capture("stats-90-\(group.rawValue)-\(mode.rawValue)",style)}
                    }
                }
                controller.groupSelector?.selectedSegment=0;controller.modeSelector?.selectedSegment=0;controller.changeChart()
                if style == .blossom && count==7 {
                    let sameWindow=controller.window
                    let sameView=controller.bars
                    // Inject a completed, authorized synthetic observation, not
                    // real log access. Reuse must not start another scanner.
                    controller.sessionWasAuthorized=true;controller.sessionsAuthorized={true}
                    controller.groupSelector?.selectedSegment=1;controller.modeSelector?.selectedSegment=2;controller.changeChart()
                    setup(StatisticsOptions(dailyHistory:true,plusExhaustion:true,subscriptionDate:true,resetCredits:true),style,authorized:true)
                    precondition(controller.window===sameWindow && controller.bars===sameView && view.report != nil && view.granularity == .weekly && view.mode == .combined && controller.lease==nil)
                    setup(StatisticsOptions(dailyHistory:true,plusExhaustion:true,subscriptionDate:true,resetCredits:true),.lunar,authorized:true)
                    precondition(controller.window===sameWindow && controller.bars===sameView && view.style == .lunar && view.report != nil && controller.lease==nil)
                    setup(StatisticsOptions(dailyHistory:true,plusExhaustion:true,subscriptionDate:true,resetCredits:true),style,authorized:true)
                    controller.groupSelector?.selectedSegment=0;controller.modeSelector?.selectedSegment=0;controller.changeChart()
                    // Verify the real NSButton action builds and closes the same
                    // popover without presenting it on the user's desktop.
                    // Exercise the real list popover with the synthetic
                    // report only; no background scan or real account access.
                    controller.sessionsAuthorized={true};controller.detailsButton?.isEnabled=true
                    controller.detailsButton?.performClick(nil)
                    let result=(controller.helpPopover?.contentViewController?.view as? NSScrollView)?.documentView as? NSTextView
                    precondition(result?.string==view.listText+"\n\n"+TokenStatisticsDisclaimer.full && result?.isSelectable==true && result?.isEditable==false)
                    controller.helpPopover?.close();controller.helpPopover=nil
                    controller.detailsButton?.isEnabled=false
                    controller.tokenInfo?.performClick(nil)
                    guard let popover=controller.helpPopover,
                        let label=popover.contentViewController?.view.subviews.first as? NSTextField else{fatalError("Missing help popover")}
                    precondition(label.stringValue==controller.tokenHelpText+"\n"+TokenStatisticsDisclaimer.full && label.textColor==style.ink)
                    popover.close();controller.helpPopover=nil
                    precondition(!popover.isShown)
                    controller.picker?.dateValue=Date().addingTimeInterval(30*86400)
                    controller.saveDate()
                    precondition(controller.dateEditRow?.isHidden==true && controller.dateSummaryRow?.isHidden==false)
                    precondition(controller.dateSummary?.stringValue.contains("还有")==true)
                    capture("stats-saved-date",style)
                    controller.editDate();controller.clearManualDate()
                    // Reopen must clear data when permission changes, even
                    // without an authorizationChanged callback.
                    setup(StatisticsOptions(dailyHistory:true,plusExhaustion:true,subscriptionDate:true,resetCredits:true),style)
                    precondition(controller.window===sameWindow && controller.bars===sameView && view.report==nil && controller.period?.isEnabled==false && controller.detailsButton?.isEnabled==false && controller.lease==nil)
                }
            }
        }
        let empty=TokenBarsView(frame:.zero)
        let calendar=Calendar.current
        let days=(0..<14).map{offset in DailyTokenDay(date:calendar.date(byAdding:.day,value:offset-14,to:Date())!,knownTokens:nil)}
        empty.report=DailyTokenReport(days:days,calendar:calendar,knownTotal:nil,filesRead:0,boundedOrIncomplete:true)
        precondition(empty.listText=="暂无记录" && empty.toolTip?.contains("未知")==true)
        empty.granularity = .weekly
        precondition(empty.listText=="暂无记录" && empty.buckets.count>1)
        let partial=days.enumerated().map{index,day in DailyTokenDay(date:day.date,knownTokens:index==0 ? 0:nil)}
        empty.report=DailyTokenReport(days:partial,calendar:calendar,knownTotal:0,filesRead:1,boundedOrIncomplete:true)
        precondition(empty.listText.contains("：0 已知 Token") && empty.listText.contains("已观察") && !empty.listText.contains("：未知"))
        precondition(empty.listText.split(separator:"\n").count==2 && empty.buckets.count>1)
        controller.closeAndClear()
        precondition(controller.resetUITimer==nil && controller.bars==nil)
        print("PASS offline chart rendering 5 themes × 7/30/90 days × 3 chart modes × 2 groupings, independent opt-ins, revocation, zero and unknown, contrast/accessibility help button, popover action and saved-date rendering")
    }
    static func checkUsageDemo(in directory:URL){
        precondition(demoBundle)
        let controller=TokenChartController(),account=String(repeating:"a",count:64)
        let now=Date().timeIntervalSince1970
        let sample=PlusWindowSample(account:account,resetAt:now+3600,windowStart:now-14400,observedFrom:now-30,exhaustedAt:now-1,knownTokens:1403270,partial:true)
        let unknown=PlusWindowSample(account:account,resetAt:now-14400,windowStart:now-32400,observedFrom:now-18000,exhaustedAt:now-15000,knownTokens:nil,partial:true)
        let plus=PlusExhaustionStore(fileURL:directory.appendingPathComponent("usage-demo-count.json"))
        let name="local.remielle.usage-test."+UUID().uuidString
        let prefs=UserDefaults(suiteName:name)!;defer{prefs.removePersistentDomain(forName:name)}
        let renewal=SubscriptionDateStore(defaults:prefs)
        var valid=true
        for style in BubbleStyle.allCases {
            controller.show(root:directory,sessionsAuthorized:{valid},plusStore:plus,quotaAuthorized:{valid},renewalStore:renewal,
                resetCredits:{nil},windowUsage:{_ in valid ? [unknown,sample]:nil},clearWindowUsage:{false},options:{StatisticsOptions(plusWindowUsage:true)},style:{style})
            let heading=controller.windowUsageGroup!.arrangedSubviews[0] as! NSStackView
            let title=heading.arrangedSubviews.first as! NSTextField
            precondition(title.stringValue=="Plus 5 小时触底用量")
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            precondition(heading.fittingSize.width<=controller.window!.contentView!.bounds.width-40+1)
            precondition(controller.usageSummary?.stringValue.contains("1,403,270")==true)
            precondition(controller.usageBars?.samples.count==2 && controller.usageDetail?.isEnabled==true)
            let help=heading.arrangedSubviews.compactMap{$0 as? NSButton}.first{$0.title=="ⓘ"}!
            precondition(help.accessibilityLabel()=="Plus 5 小时触底用量说明")
            help.performClick(nil)
            let explanation=(controller.usagePopover?.contentViewController?.view.subviews.first as? NSTextField)?.stringValue ?? ""
            precondition(explanation.contains("未触底不纳入") && explanation.contains("— 不代表 0") &&
                         explanation.contains("均值只计已知样本") && explanation.contains("仅供参考") && explanation.contains("部分或未知"))
            controller.usagePopover?.close();controller.usagePopover=nil;controller.helpPopover=nil
            if let view=controller.window?.contentView {
                view.layoutSubtreeIfNeeded()
                if let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds){
                    view.cacheDisplay(in:view.bounds,to:bitmap)
                    try! bitmap.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent("plus-window-usage-\(style.rawValue).png"))
                }
            }
            valid=false;controller.refreshLiveDetails();precondition(controller.windowUsageGroup?.isHidden==true && controller.usageBars?.samples.isEmpty==true)
            valid=true
        }
        controller.closeAndClear()
        print("PASS Plus Token window UI theme, known/unknown, permission withdrawal")
    }

}
#endif

#if REMIMATE_DEMO
@MainActor func renderDemoPanel(_ panel:NSPanel,_ style:BubbleStyle,_ path:URL) {
    precondition(demoBundle && !panel.isVisible)
    let content=panel.contentView!
    content.layoutSubtreeIfNeeded()
    let bitmap=content.bitmapImageRepForCachingDisplay(in:content.bounds)!
    content.cacheDisplay(in:content.bounds,to:bitmap)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)
    style.low.setFill()
    content.bounds.fill(using:.destinationOver)
    NSGraphicsContext.restoreGraphicsState()
    try! bitmap.representation(using:.png,properties:[:])!.write(to:path)


}
#endif
