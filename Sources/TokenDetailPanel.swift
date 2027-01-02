import AppKit

/// Independent Plus measurement, using the *existing* trusted quota refresh.
/// Only on a real observed low→full transition does it read bounded local logs.
@MainActor final class PlusWindowUsageController {
    private let store:PlusExhaustionStore
    init(store:PlusExhaustionStore=PlusExhaustionStore(usageOnly:true)){self.store=store}
    private var meter=PlusWindowMeter()
    private var identity=PlusAccountObservation()
    private var account:String?
    private var lease:DetailScanLease?
    private var freshnessTimer:Timer?
    var changed:(()->Void)?
    func cancel(){lease?.cancel();lease=nil;freshnessTimer?.invalidate();freshnessTimer=nil;meter.clear();identity.clear();account=nil;changed?()}
    func read(days:Int,authorized:Bool,now:Double=Date().timeIntervalSince1970)->[PlusWindowSample]? {
        return store.usageSamples(days:days,now:now,authorized:authorized,accountKey:identity.current(now:now,authorized:authorized))
    }
    func clear(authorized:Bool)->Bool {
        guard authorized,identity.current(now:Date().timeIntervalSince1970,authorized:true) != nil else{return false}
        lease?.cancel();lease=nil;meter.clear()
        let ok=store.clear();changed?();return ok
    }
    func observe(root:URL,accountKey:String?,plan:String?,minutes:Int?,used:Double?,reset:Double?,now:Double,authorized:@escaping ()->Bool) {
        guard authorized(),PlusAccountObservation.validKey(accountKey),plan?.lowercased()=="plus",minutes==300 else{cancel();return}
        if account != accountKey {cancel();account=accountKey}
        identity.accept(plan:plan,accountKey:accountKey,at:now)
        freshnessTimer?.invalidate()
        let expiry=Timer(fire:Date(timeIntervalSince1970:now+300.001),interval:0,repeats:false){[weak self] _ in
            MainActor.assumeIsolated {
                guard let self else{return}
                self.freshnessTimer=nil
                self.identity.clear();self.lease?.cancel();self.lease=nil;self.changed?()
            }
        }
        freshnessTimer=expiry;RunLoop.main.add(expiry,forMode:.common)
        let sample=meter.observe(account:accountKey,plan:plan,minutes:minutes,used:used,reset:reset,now:now)
        changed?()
        guard let sample else{return}
        lease?.cancel()
        let scan=DetailScanLease();lease=scan
        // Use a single existing bounded scan. Nothing before the observation
        // boundary is attributed; a zero requires a recorded valid zero event.
        DispatchQueue.global(qos:.utility).async{[weak self] in
            let result=TokenDailyHistory.detailCollection(root:root,days:7,now:Date(timeIntervalSince1970:sample.exhaustedAt),cancelled:scan.cancelled)
            let amount=result?.composition(from:sample.observedFrom,through:sample.exhaustedAt).total
            DispatchQueue.main.async {
                guard let self,self.lease===scan,!scan.cancelled(),authorized(),
                      self.identity.current(now:Date().timeIntervalSince1970,authorized:true)==sample.account else{return}
                self.lease=nil
                let recorded=PlusWindowSample(account:sample.account,resetAt:sample.resetAt,windowStart:sample.windowStart,
                    observedFrom:sample.observedFrom,exhaustedAt:sample.exhaustedAt,knownTokens:amount,partial:true)
                _=self.store.recordUsage(recorded,authorized:true,accountKey:sample.account)
                self.changed?()
            }
        }
    }
    #if REMIMATE_DEMO
    static func checkDemo(in directory:URL){
        precondition(demoBundle)
        let store=PlusExhaustionStore(fileURL:directory.appendingPathComponent("usage-identity-fixture.json"),usageOnly:true)
        defer{_=store.clear()}
        let controller=PlusWindowUsageController(store:store),a=String(repeating:"a",count:64),b=String(repeating:"b",count:64)
        let now=Date().timeIntervalSince1970
        let sample=PlusWindowSample(account:a,resetAt:now+3600,windowStart:now-14400,observedFrom:now-30,exhaustedAt:now-1,knownTokens:1403270,partial:true)
        precondition(store.recordUsage(sample,authorized:true,accountKey:a))
        controller.identity.accept(plan:"plus",accountKey:a,at:now)
        precondition(controller.read(days:7,authorized:true,now:now)?.count==1)
        precondition(controller.read(days:7,authorized:false,now:now)==nil)
        precondition(controller.read(days:7,authorized:true,now:now+301)==nil)
        controller.identity.accept(plan:"plus",accountKey:b,at:now)
        precondition(controller.read(days:7,authorized:true,now:now)?.isEmpty==true)
        controller.identity.accept(plan:"pro",accountKey:a,at:now)
        precondition(controller.read(days:7,authorized:true,now:now)==nil)
        controller.cancel()
        precondition(controller.read(days:7,authorized:true,now:now)==nil)
        print("PASS Plus Token account freshness, Pro, account switch and revoked consent do not read old history")
    }
    #endif

}

final class TokenCompositionView:NSView {
    var theme:BubbleStyle = .blossom {didSet{needsDisplay=true}}
    var summary:TokenDetailSummary? {didSet{needsDisplay=true;setAccessibilityLabel(descriptionText)}}
    private var descriptionText:String{
        guard let s=summary,let total=s.total else{return "用量构成未知"}
        return "合计 "+TokenBatchSnapshot.number(total)+"，缓存读取 "+(s.cached.map(TokenBatchSnapshot.number) ?? "未知")+"，输出 "+(s.output.map(TokenBatchSnapshot.number) ?? "未知")
    }
    override func draw(_ dirtyRect:NSRect){
        super.draw(dirtyRect)
        let frame=bounds.insetBy(dx:0,dy:5)
        theme.low.setFill();NSBezierPath(roundedRect:frame,xRadius:5,yRadius:5).fill()
        guard let s=summary,let t=s.total,t>0,let output=s.output else{return}
        let parts:[(Int64,NSColor)]
        if let cached=s.cached,let uncached=s.uncached {parts=[(cached,theme.labelTint(100)),(uncached,theme.sub),(output,theme.ink)]}
        else if let input=s.input {parts=[(input,theme.sub),(output,theme.ink)]}
        else{return}
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect:frame,xRadius:5,yRadius:5).addClip()
        var x=frame.minX
        for (n,color) in parts where n>0 {
            let width=frame.width*CGFloat(Double(n)/Double(t))
            color.setFill();NSBezierPath(rect:NSRect(x:x,y:frame.minY,width:width,height:frame.height)).fill();x+=width
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
final class PlusWindowUsageBars:NSView {
    var theme:BubbleStyle = .blossom {didSet{needsDisplay=true}}
    var samples:[PlusWindowSample]=[] {didSet{needsDisplay=true;setAccessibilityLabel("本机触底窗口样本 "+String(samples.count))}}
    override var isFlipped:Bool {true}
    override func draw(_ dirtyRect:NSRect) {
        super.draw(dirtyRect)
        let frame=bounds.insetBy(dx:2,dy:5),values=samples
        guard !values.isEmpty else{return}
        let maxValue=max(1,values.compactMap(\.knownTokens).max() ?? 1)
        let step=frame.width/CGFloat(values.count)
        for (index,sample) in values.enumerated() {
            let x=frame.minX+CGFloat(index)*step
            if let known=sample.knownTokens {
                let height=max(2,frame.height*CGFloat(Double(known)/Double(maxValue)))
                theme.chartFill.setFill()
                NSBezierPath(rect:NSRect(x:x,y:frame.maxY-height,width:max(1,step*0.78),height:height)).fill()
            } else {
                theme.sub.setStroke()
                let mark=NSBezierPath(rect:NSRect(x:x,y:frame.maxY-5,width:max(1,step*0.78),height:4))
                mark.lineWidth=0.7;mark.stroke()
            }
        }
    }
}

/// Separate on-demand detail window. The raw session body never becomes a
/// model field, and only bounded local metadata is scanned while opted in.
@MainActor final class TokenDetailPanelController:NSObject,NSWindowDelegate,NSTableViewDataSource,NSTableViewDelegate {
    private struct DisplayRow:Equatable {
        let title:String,subtitle:String,tokens:String,tokenSub:String,cacheHit:String,speed:String,tools:String,duration:String
        var fullTitle:String {title+" · "+subtitle}
        var fullTokens:String {tokenSub.isEmpty ? tokens:tokens+" "+tokenSub}
    }
    private var titles:[String:String]=[:]
    private var visibleRows:[DisplayRow]=[]
    private var table:NSTableView?,tableScroll:NSScrollView?
    private var sessionPicker:NSPopUpButton?,taskPicker:NSPopUpButton?,pickerRow:NSStackView?
    private var selection=TokenDetailSelection(),catalog:[TokenDetailSessionChoice]=[]
    private var customColumns=false,applyingColumnWidths=false
    private var efficiency:NSTextField?
    private var window:NSPanel?,root:URL?,authorized:(()->Bool)?
    private var lease:DetailScanLease?,timer:Timer?
    private var selector:NSSegmentedControl?,summary:NSTextField?,notes:NSTextField?,bar:TokenCompositionView?
    private var style:BubbleStyle = .blossom
    private var result:TokenDetailCollection?
    var isOpen:Bool {window != nil}
    func show(root:URL,authorized:@escaping ()->Bool,style:BubbleStyle){
        guard authorized() else{close();return}
        self.root=root;self.authorized=authorized;self.style=style
        if window==nil {createWindow()}
        updateTheme();refresh()
        if let window {UtilityWindowPresentation.show(window)}
        if timer==nil {
            let t=Timer(timeInterval:20,repeats:true){[weak self] _ in MainActor.assumeIsolated {
                guard let self,self.window?.isVisible==true,self.window?.isMiniaturized==false else{return}
                self.refresh()
            }};timer=t;RunLoop.main.add(t,forMode:.common)
        }
    }
    func close(){clear(closeWindow:true)}
    private func clear(closeWindow:Bool){
        lease?.cancel();lease=nil;timer?.invalidate();timer=nil;result=nil;authorized=nil;root=nil
        titles.removeAll();visibleRows.removeAll();selection=TokenDetailSelection();catalog.removeAll();sessionPicker?.removeAllItems();taskPicker?.removeAllItems();table?.reloadData()
        summary?.stringValue="";notes?.stringValue="";bar?.summary=nil;efficiency?.stringValue=""
        let old=window;window=nil;old?.delegate=nil;if closeWindow {old?.close()}
        selector=nil;sessionPicker=nil;taskPicker=nil;pickerRow=nil;customColumns=false;summary=nil;notes=nil;bar=nil;efficiency=nil;table?.delegate=nil;table?.dataSource=nil;table=nil;tableScroll=nil
    }
    func windowWillClose(_ notification:Notification){if (notification.object as? NSWindow)===window {clear(closeWindow:false)}}
    private func createWindow(){
        let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:850,height:420),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        UtilityWindowPresentation.configureFloating(panel)
        panel.title="Token 详情";panel.identifier=NSUserInterfaceItemIdentifier("token-details");panel.delegate=self;panel.isReleasedWhenClosed=false
        panel.minSize=NSSize(width:480,height:400);panel.center()
        let content=NSView(frame:NSRect(x:0,y:0,width:850,height:420));panel.contentView=content
        let stack=NSStackView();stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=9;stack.translatesAutoresizingMaskIntoConstraints=false
        content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:14),stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-14),stack.topAnchor.constraint(equalTo:content.topAnchor,constant:14),stack.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-14)])
        let scopes=NSSegmentedControl(labels:TokenDetailScope.allCases.map(\.label),trackingMode:.selectOne,target:self,action:#selector(changeScope));scopes.selectedSegment=0;selector=scopes
        let refresh=NSButton(title:"刷新",target:self,action:#selector(refreshClicked))
        let header=NSStackView(views:[scopes,refresh]);header.orientation = .horizontal;header.alignment = .centerY
        stack.addArrangedSubview(header)
        let sessions=NSPopUpButton(frame:.zero,pullsDown:false),tasks=NSPopUpButton(frame:.zero,pullsDown:false)
        sessions.target=self;sessions.action=#selector(changeSession);sessions.setAccessibilityLabel("会话")
        tasks.target=self;tasks.action=#selector(changeTask);tasks.setAccessibilityLabel("任务")
        for picker in [sessions,tasks] {picker.setContentCompressionResistancePriority(.defaultLow,for:.horizontal);picker.setContentHuggingPriority(.defaultLow,for:.horizontal);picker.cell?.lineBreakMode = .byTruncatingTail}
        let sessionLabel=NSTextField(labelWithString:"会话"),taskLabel=NSTextField(labelWithString:"任务")
        let row=NSStackView(views:[sessionLabel,sessions,taskLabel,tasks]);row.orientation = .horizontal;row.alignment = .centerY;row.spacing=6
        stack.addArrangedSubview(row);row.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true
        sessions.widthAnchor.constraint(equalTo:tasks.widthAnchor,multiplier:1.4).isActive=true
        sessionPicker=sessions;taskPicker=tasks;pickerRow=row
        let total=NSTextField(labelWithString:"本机已观察：—");total.font = .systemFont(ofSize:15,weight:.semibold);total.isSelectable=true;summary=total;stack.addArrangedSubview(total)
        let histogram=TokenCompositionView(frame:.zero);histogram.setAccessibilityElement(true);histogram.setAccessibilityRole(.group);bar=histogram
        stack.addArrangedSubview(histogram);histogram.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true;histogram.heightAnchor.constraint(equalToConstant:28).isActive=true
        let info=NSTextField(wrappingLabelWithString:"");info.font = .systemFont(ofSize:12);info.isSelectable=true;notes=info;stack.addArrangedSubview(info);info.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true
        let stats=NSTextField(wrappingLabelWithString:"");stats.font = .systemFont(ofSize:12);stats.isSelectable=true;efficiency=stats
        stack.addArrangedSubview(stats);stats.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true
        let scroll=NSScrollView();scroll.hasVerticalScroller=true;scroll.hasHorizontalScroller=false;scroll.borderType = .noBorder
        let list=NSTableView(frame:NSRect(x:0,y:0,width:560,height:180))
        // The automatic table style can add an inset on each row. Explicit
        // plain geometry keeps all four columns inside the scroll viewport.
        list.style = .plain
        list.headerView=NSTableHeaderView(frame:NSRect(x:0,y:0,width:560,height:24));list.rowHeight=38;list.intercellSpacing=NSSize(width:6,height:3)
        list.columnAutoresizingStyle = .noColumnAutoresizing;list.allowsColumnReordering=false
        list.allowsColumnResizing=true;list.usesAlternatingRowBackgroundColors=false
        list.gridStyleMask = .solidHorizontalGridLineMask
        list.dataSource=self;list.delegate=self
        for (id,title,width,right) in [("title","会话标题",220.0,false),("tokens","Token 用量",168.0,true),
            ("cache","缓存命中率",98.0,true),("speed","输出速度 (tok/s)",124.0,true),("duration","运行时间",85.0,true),("tools","工具调用次数",104.0,true)] {
            let column=NSTableColumn(identifier:NSUserInterfaceItemIdentifier(id));column.title=title
            column.minWidth = ["title":88,"tokens":140,"cache":88,"speed":120,"duration":82,"tools":100][id] ?? 54
            column.maxWidth = ["title":1200,"tokens":600,"cache":240,"speed":300,"tools":240,"duration":400][id] ?? 400
            column.width=width;column.resizingMask=[.userResizingMask]
            column.headerCell.alignment=right ? .right:.left;list.addTableColumn(column)
        }
        list.autoresizingMask=[];scroll.documentView=list;table=list;tableScroll=scroll
        stack.addArrangedSubview(scroll);scroll.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true;scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:100).isActive=true
        window=panel
        content.layoutSubtreeIfNeeded();resizeColumns()
    }
    func updateAppearance(_ next:BubbleStyle){style=next;if window != nil {updateTheme()}}
    private func updateTheme(){
        window?.appearance=style.panelAppearance;window?.backgroundColor=style.low
        summary?.textColor=style.ink;notes?.textColor=style.sub;efficiency?.textColor=style.ink;table?.backgroundColor=style.low;table?.gridColor=style.stroke;bar?.theme=style;table?.reloadData()
    }
    private var scope:TokenDetailScope {TokenDetailScope(rawValue:selector?.selectedSegment ?? 0) ?? .conversation}
    @objc private func changeScope(){
        lease?.cancel();lease=nil;result=nil;titles.removeAll();catalog.removeAll();visibleRows.removeAll()
        table?.reloadData();bar?.summary=nil;notes?.stringValue="";efficiency?.stringValue="";updatePickers();refresh()
    }
    @objc private func changeSession(){
        guard authorized?()==true,scope == .conversation,
              let value=sessionPicker?.selectedItem?.representedObject as? String else{return}
        selection.choose(session:value,catalog:catalog);window?.makeFirstResponder(sessionPicker);render(force:true)
    }
    @objc private func changeTask(){
        guard authorized?()==true,scope == .conversation,let picker=taskPicker,picker.selectedItem?.isEnabled==true else{return}
        selection.choose(turn:picker.selectedItem?.representedObject as? String);window?.makeFirstResponder(taskPicker);render(force:true)
    }
    private func updatePickers(){
        pickerRow?.isHidden=scope != .conversation
        guard scope == .conversation,let sessions=sessionPicker,let tasks=taskPicker else{return}
        // Do not rebuild a still-identical menu during passive refresh; the
        // user can keep the open menu and active selection uninterrupted.
        var sessionEntries:[(String,String?,Bool)]=[],taskEntries:[(String,String?,Bool)]=[]
        var counts:[String:Int]=[:]
        for choice in catalog {
            let time=choice.tasks.first?.label() ?? "时间未知"
            let title=(titles[choice.session] ?? "未命名会话")+" · "+time
            counts[title,default:0]+=1
            let occurrence=counts[title]!
            sessionEntries.append((title+(occurrence>1 ? " · "+String(occurrence):""),choice.session,true))
        }
        if let session=selection.session,!catalog.contains(where:{$0.session==session}) {
            sessionEntries.insert(("原会话暂无记录",session,false),at:0)
        }
        if sessionEntries.isEmpty {sessionEntries=[("暂无记录",nil,false)]}
        if let selected=catalog.first(where:{$0.session==selection.session}) {
            taskEntries.append(("所有任务（累计）",nil,true))
            var seen:[String:Int]=[:]
            for choice in selected.tasks {
                let title=choice.label()
                seen[title,default:0]+=1
                let n=seen[title]!
                taskEntries.append((title+(n>1 ? " · "+String(n):""),choice.turn,true))
            }
            if let turn=selection.turn,!selected.tasks.contains(where:{$0.turn==turn}) {
                taskEntries.insert(("原任务暂无记录",turn,false),at:0)
            }
        } else {taskEntries=[("暂无记录",selection.turn,false)]}
        func fill(_ picker:NSPopUpButton,_ entries:[(String,String?,Bool)],chosen:String?) {
            let same=picker.itemArray.count==entries.count && zip(picker.itemArray,entries).allSatisfy{item,entry in
                item.toolTip==entry.0 && (item.representedObject as? String)==entry.1 && item.isEnabled==entry.2
            }
            if !same {
                picker.removeAllItems();picker.menu?.autoenablesItems=false
                var used=Set<String>()
                for (title,key,enabled) in entries {
                    var display=title.count<=56 ? title:String(title.prefix(30))+"…"+String(title.suffix(24))
                    let base=display;var n=2
                    while !used.insert(display).inserted {display=base+" · "+String(n);n+=1}
                    picker.addItem(withTitle:display)
                    let item=picker.itemArray.last!;item.representedObject=key;item.isEnabled=enabled;item.toolTip=title
                }
            }
            let index=entries.firstIndex(where:{$0.1==chosen}) ?? 0
            if picker.indexOfSelectedItem != index {picker.selectItem(at:index)}
            picker.toolTip=entries[index].0;picker.isEnabled=entries.contains(where:{$0.2})
        }
        fill(sessions,sessionEntries,chosen:selection.session);fill(tasks,taskEntries,chosen:selection.turn)
    }
    @objc private func refreshClicked(){refresh()}
    private func refresh(){
        guard authorized?()==true,let root,window != nil else{close();return}
        guard lease==nil else{return}
        let scan=DetailScanLease();lease=scan
        if result==nil {summary?.stringValue="正在读取已授权本机记录…"}
        let scope=self.scope
        DispatchQueue.global(qos:.utility).async{[weak self] in
            // Current session can include older turns; use 30 days for that
            // explicit view, bounded by the same existing scan caps.
            let now=Date()
            let value=TokenDailyHistory.detailCollection(root:root,days:scope.days,now:now,cancelled:scan.cancelled)
            let requested=Set(scope == .conversation ? (value?.sessionChoices(now:now).map(\.session) ?? []): (value?.rollup(scope,now:now).rows.compactMap(\.sessionID) ?? []))
            // Separate on-demand metadata only: A/other statistics never read
            // this index. The same B scan lease cancels both reads on close.
            let names=SessionTitleIndex.read(sessionsRoot:root,requested:requested,authorized:true,cancelled:scan.cancelled)
            DispatchQueue.main.async{
                guard let self,self.lease===scan,!scan.cancelled(),self.authorized?()==true,self.window != nil else{return}
                self.lease=nil;self.result=value;self.titles=names;self.render()
            }
        }
    }
    private func render(force:Bool=false,selectingText:Bool?=nil){
        guard authorized?()==true else{close();return}
        let scope=self.scope,now=Date()
        let nextCatalog=scope == .conversation ? (result?.sessionChoices(now:now) ?? []):[]
        var nextSelection=selection
        if scope == .conversation {nextSelection.reconcile(nextCatalog)}
        let rollup=(result ?? TokenDetailCollection()).rollup(scope,now:now,selection:nextSelection),s=rollup.composition
        func number(_ n:Int64?)->String{n.map(TokenBatchSnapshot.number) ?? "—"}
        let ratio=TokenDetailRow.cacheText(s.cacheRatio)
        let stampFormatter=DateFormatter();stampFormatter.locale=Locale(identifier:"en_US_POSIX");stampFormatter.timeZone = .current;stampFormatter.dateFormat="MM-dd HH:mm"
        let next=rollup.rows.map{r -> DisplayRow in
            let exact=r.composition.total.map(TokenBatchSnapshot.number) ?? "—"
            let components=exact.components(separatedBy:"（约")
            let token=components.first ?? "—"
            let sub=components.count>1 ? "约 "+components[1].replacingOccurrences(of:"）",with:""):""
            let time=r.start.isFinite && r.start>=0 ? stampFormatter.string(from:Date(timeIntervalSince1970:r.start)):"时间未知"
            let title=r.sessionID.flatMap{titles[$0]} ?? "未命名会话 · "+time
            return DisplayRow(title:title,subtitle:(r.startKnown ? "开始 ":"记录 ")+time,tokens:token,tokenSub:sub,
                cacheHit:r.cacheHitText,speed:r.outputSpeedText,tools:r.tools.map(String.init) ?? "—",duration:TokenBatchSnapshot.timeText(r.duration))
        }
        let selecting=selectingText ?? (((window?.firstResponder as? NSTextView)?.selectedRange().length ?? 0)>0)
        // Keep the entire visible snapshot together. A passive refresh while
        // copying text defers both summary and table, not just old rows.
        if selecting && !force && result != nil && !next.isEmpty {return}
        catalog=nextCatalog;selection=nextSelection;updatePickers()
        summary?.stringValue="本机已观察："+number(s.total)+" Token"+(rollup.partial ? " · 部分":"")
        bar?.summary=s
        notes?.stringValue=(s.cached==nil ? "输入合计 "+number(s.input)+"（缓存构成未知）":"构成（从左至右）：缓存读取 "+number(s.cached)+"  ·  未缓存输入 "+number(s.uncached))+"  ·  输出 "+number(s.output)+"（推理 "+number(s.reasoning)+"）\n缓存命中率 "+ratio+"  ·  — 未知；请求数/TTFT 无可靠记录时不推断。\n"+TokenStatisticsDisclaimer.short
        notes?.toolTip=TokenStatisticsDisclaimer.full
        let computed=TokenDetailRow.speedText(rollup.speed,partial:false)
        let speed=computed=="—" ? computed:(rollup.partial ? "部分平均 ":"平均 ")+computed+" tok/s"
        let header="已识别轮次 \(rollup.rows.isEmpty && s.total==nil ? "—":String(rollup.tasks))  ·  已验证用量增量 \(s.total==nil ? "—":String(s.requests))  ·  工具 \(rollup.tools.map(String.init) ?? "—")\n运行区间 \(TokenBatchSnapshot.timeText(rollup.wall))  ·  工具已知区间 \(TokenBatchSnapshot.timeText(rollup.toolSeconds))\n模型有效阶段 \(TokenBatchSnapshot.timeText(rollup.modelSeconds))  ·  \(speed)\n"
        efficiency?.stringValue=header.trimmingCharacters(in:.newlines)+(rollup.rows.isEmpty ? "\n暂无可验证任务":"")
        if visibleRows != next {visibleRows=next;table?.reloadData()}
        resizeColumns()
    }
    func windowDidResize(_ notification:Notification){
        guard (notification.object as? NSWindow)===window else{return}
        resizeColumns()
    }
    private func resizeColumns(){
        guard let table,let scroll=tableScroll,table.tableColumns.count==6 else{return}
        let width=scroll.contentView.bounds.width
        guard width>0 else{return}
        let available=width-6*table.intercellSpacing.width-8
        let token:CGFloat=available<700 ? 140:168
        let cache:CGFloat=98,speed:CGFloat=124,tools:CGFloat=104,duration:CGFloat=85
        applyingColumnWidths=true
        defer{applyingColumnWidths=false}
        if !customColumns {
            let widths=[min(1200,max(88,available-token-cache-speed-duration-tools)),token,cache,speed,duration,tools]
            for (column,value) in zip(table.tableColumns,widths){if abs(column.width-value)>0.5{column.width=value}}
        }
        let extent=table.tableColumns.reduce(CGFloat(0)){$0+$1.width}+6*table.intercellSpacing.width+4
        let needsScroll=extent>width+1
        if scroll.hasHorizontalScroller != needsScroll {scroll.hasHorizontalScroller=needsScroll}
        // Expand only the table document when the user explicitly widens a
        // column; the scroll viewport and summary retain their own width.
        let target=max(width,extent)
        if abs(table.frame.width-target)>0.5 {table.setFrameSize(NSSize(width:target,height:table.frame.height))}
        table.tile()
    }
    func tableViewColumnDidResize(_ notification:Notification){
        guard (notification.object as? NSTableView)===table,!applyingColumnWidths else{return}
        customColumns=true
        resizeColumns()
    }
    func numberOfRows(in tableView:NSTableView)->Int {visibleRows.count}
    func tableView(_ tableView:NSTableView,viewFor tableColumn:NSTableColumn?,row:Int)->NSView? {
        guard visibleRows.indices.contains(row),let id=tableColumn?.identifier.rawValue else{return nil}
        let value=visibleRows[row]
        let primary:String,secondary:String,tip:String,right:Bool
        switch id {
        case "title":primary=value.title;secondary=value.subtitle;tip=value.fullTitle;right=false
        case "tokens":primary=value.tokens;secondary=value.tokenSub;tip=value.fullTokens;right=true
        case "cache":primary=value.cacheHit;secondary="";tip=value.cacheHit+" · 缓存读取 / 输入，— 未知";right=true
        case "speed":primary=value.speed;secondary="";tip=value.speed+" tok/s · 已知模型有效阶段平均输出速度；* 部分记录，非总运行时长";right=true
        case "tools":primary=value.tools;secondary="";tip=value.tools;right=true
        case "duration":primary=value.duration;secondary="";tip=value.duration;right=true
        default:return nil
        }
        let cell=NSTableCellView();cell.toolTip=tip
        func field(_ text:String,size:CGFloat,secondary:Bool)->NSTextField {
            let f=NSTextField(labelWithString:text);f.isSelectable=true;f.isEditable=false;f.maximumNumberOfLines=1
            f.lineBreakMode = .byTruncatingTail;f.toolTip=tip
            f.font=right ? .monospacedDigitSystemFont(ofSize:size,weight:.regular):.systemFont(ofSize:size,weight:.regular)
            f.textColor=secondary ? style.sub:style.ink;f.alignment=right ? .right:.left
            f.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            return f
        }
        let top=field(primary,size:12,secondary:false);cell.textField=top
        let children:NSStackView=secondary.isEmpty ? NSStackView(views:[top]):NSStackView(views:[top,field(secondary,size:10,secondary:true)])
        children.orientation = .vertical;children.alignment = right ? .trailing:.leading;children.spacing=1
        children.translatesAutoresizingMaskIntoConstraints=false;cell.addSubview(children)
        NSLayoutConstraint.activate([children.leadingAnchor.constraint(equalTo:cell.leadingAnchor,constant:2),
            children.trailingAnchor.constraint(equalTo:cell.trailingAnchor,constant:-2),children.centerYAnchor.constraint(equalTo:cell.centerYAnchor)])
        for view in children.arrangedSubviews {view.widthAnchor.constraint(equalTo:children.widthAnchor).isActive=true}
        return cell
    }
    #if REMIMATE_DEMO
    static func checkDemo(in directory:URL){
        precondition(demoBundle)
        let counts=TokenUsageCounts(input:1390310,output:12960,cached:1334416,reasoning:511)!,now=Date().timeIntervalSince1970
        var model=TokenDetailCollection()
        var report=TokenTaskReport(key:UUID(),start:now-60,lastAt:now-1,end:now-1,knownTotal:counts.total,partial:false,phase:.finished,estimate:nil,sessionID:"synthetic",turnID:"turn")
        report.efficiency=TokenEfficiencyObservation(toolCount:2,toolIntervals:[TokenTimeSpan(start:now-30,end:now-10)],partial:false)
        report.generation=GenerationTotals(output:325,seconds:10,incomplete:true)
        model.ingest(report,TokenDetailEvent(session:"synthetic",turn:"turn",stamp:now-2,cumulative:counts,delta:counts))
        let controller=TokenDetailPanelController();controller.authorized={true}
        controller.createWindow();controller.result=model;controller.titles=["synthetic":"合成对话 👩‍💻"]
        for style in BubbleStyle.allCases {
            controller.style=style;controller.updateTheme();controller.selection=TokenDetailSelection()
            for scope in TokenDetailScope.allCases {
                controller.selector?.selectedSegment=scope.rawValue;controller.render()
                precondition(controller.summary?.stringValue.contains("1,403,270")==true)
                precondition(controller.notes?.stringValue.contains("1,334,416")==true && controller.notes?.stringValue.contains("55,894")==true)
                precondition(controller.notes?.stringValue.contains("仅供参考")==true && controller.notes?.toolTip==TokenStatisticsDisclaimer.full)
                precondition(controller.visibleRows.first?.title=="合成对话 👩‍💻" && controller.visibleRows.first?.tokens=="1,403,270")
                precondition(controller.visibleRows.first?.cacheHit=="96%" && controller.visibleRows.first?.speed=="≈32.5*")
                precondition(controller.notes?.stringValue.contains("缓存命中率 96%")==true && controller.efficiency?.stringValue.contains("≈32.5 tok/s")==true)
                precondition(controller.window?.level == .floating && controller.window?.isFloatingPanel==true && controller.window?.hidesOnDeactivate==false)
                precondition(controller.table?.tableColumns.map(\.title)==["会话标题","Token 用量","缓存命中率","输出速度 (tok/s)","运行时间","工具调用次数"])
            }
            // A real long selectable title, identical title on another turn,
            // missing-index fallback and two layouts; no original IDs shown.
            var second=TokenTaskReport(key:UUID(),start:now-180,lastAt:now-120,end:now-120,knownTotal:0,partial:false,phase:.finished,estimate:nil,sessionID:"synthetic",turnID:"other")
            second.efficiency=TokenEfficiencyObservation()
            let missing=TokenTaskReport(key:UUID(),start:now-240,lastAt:now-200,end:now-200,knownTotal:nil,partial:true,phase:.finished,estimate:nil,sessionID:"private-id-fixture",turnID:"missing")
            var multiple=model
            multiple.ingest(second,TokenDetailEvent(session:"synthetic",turn:"other",stamp:now-121,cumulative:.zero,delta:.zero))
            multiple.ingest(missing,nil)
            controller.result=multiple;controller.selector?.selectedSegment=TokenDetailScope.conversation.rawValue
            let long="合成对话 👩‍💻 "+String(repeating:"长标题测试",count:15)
            controller.titles=["synthetic":long];controller.render()
            precondition(controller.sessionPicker?.numberOfItems==2 && controller.taskPicker?.numberOfItems==3)
            precondition(controller.selection.session=="synthetic" && controller.selection.turn=="turn" && controller.visibleRows.count==1)
            controller.taskPicker?.selectItem(at:0);controller.changeTask()
            precondition(controller.visibleRows.count==2 && controller.selection.turn==nil)
            controller.render();precondition(controller.selection.turn==nil && controller.visibleRows.count==2)
            let missingIndex=controller.sessionPicker!.itemArray.firstIndex{($0.representedObject as? String)=="private-id-fixture"}!
            controller.sessionPicker?.selectItem(at:missingIndex);controller.changeSession()
            precondition(controller.selection.turn=="missing" && controller.visibleRows.count==1)
            controller.titles["private-id-fixture"]=long;controller.render()
            precondition(controller.sessionPicker?.numberOfItems==2 && Set(controller.sessionPicker!.itemTitles).count==2)
            controller.titles.removeValue(forKey:"private-id-fixture")
            controller.result=model;controller.render()
            precondition(controller.selection.session=="private-id-fixture" && controller.selection.turn=="missing" &&
                         controller.visibleRows.isEmpty && controller.summary?.stringValue.contains("—")==true)
            controller.result=multiple;controller.render()
            precondition(controller.selection.turn=="missing" && controller.visibleRows.count==1)
            controller.selector?.selectedSegment=TokenDetailScope.today.rawValue;controller.render()
            let priorSummary=controller.summary?.stringValue,priorRows=controller.visibleRows
            controller.result=model;controller.render(selectingText:true)
            precondition(controller.summary?.stringValue==priorSummary && controller.visibleRows==priorRows)
            controller.render(force:true);precondition(controller.visibleRows.count==1)
            controller.result=multiple;controller.render(force:true)
            precondition(controller.pickerRow?.isHidden==true)
            precondition(controller.visibleRows.count==3 && controller.visibleRows.filter{$0.title==long}.count==2)
            precondition(controller.visibleRows.contains{$0.title.hasPrefix("未命名会话 · ") && !$0.title.contains("private-id-fixture")})
            for width:CGFloat in [480,610,850] {
                controller.window?.setContentSize(NSSize(width:width,height:440));controller.window?.contentView?.layoutSubtreeIfNeeded();controller.resizeColumns()
                if let table=controller.table,let scroll=controller.tableScroll {
                    precondition(table.tableColumns.map{$0.headerCell.alignment}==[.left,.right,.right,.right,.right,.right])
                    precondition(table.tableColumns.count==6 && table.allowsColumnResizing)
                    table.layoutSubtreeIfNeeded()
                    let clip=scroll.contentView
                    let extent=table.tableColumns.reduce(CGFloat(0)){$0+$1.width}+6*table.intercellSpacing.width
                    precondition(extent<=table.bounds.width+1 && scroll.hasHorizontalScroller==(extent>clip.bounds.width-3))
                    if width==480 {precondition(scroll.hasHorizontalScroller)}
                    if width==850 {precondition(!scroll.hasHorizontalScroller)}
                    for column in table.tableColumns.indices {
                        let frame=table.rect(ofColumn:column)
                        precondition(frame.minX>=table.bounds.minX-1 && frame.maxX<=table.bounds.maxX+1,"actual column fits the horizontally scrollable document")
                        if column>0 {
                            // Scroll to the actual column before asking AppKit
                            // to materialize its numeric cell views.
                            table.scrollColumnToVisible(column)
                            table.layoutSubtreeIfNeeded()
                            let visible=table.convert(frame,to:clip)
                            precondition(visible.minX>=clip.bounds.minX-1 && visible.maxX<=clip.bounds.maxX+1,
                                         "numeric column can be fully revealed without clipping")
                            for row in controller.visibleRows.indices {
                                guard let cell=table.view(atColumn:column,row:row,makeIfNecessary:true) as? NSTableCellView,
                                      let field=cell.textField else{preconditionFailure("actual numeric cell required")}
                                cell.layoutSubtreeIfNeeded()
                                let textFrame=field.convert(field.bounds,to:clip)
                                precondition(textFrame.minX>=clip.bounds.minX-1 && textFrame.maxX<=clip.bounds.maxX+1 &&
                                             field.bounds.width+1>=field.intrinsicContentSize.width,"numeric text fully visible")
                            }
                        }
                    }
                    table.scrollColumnToVisible(0)
                    let heading=table.headerView!
                    precondition(heading.frame.height>0 && heading.headerRect(ofColumn:5).maxX<=heading.bounds.maxX+1)
                    let titleRow=controller.visibleRows.firstIndex{$0.title==long}!
                    let cell=controller.tableView(table,viewFor:table.tableColumns[0],row:titleRow) as? NSTableCellView
                    precondition(cell?.textField?.isSelectable==true && cell?.toolTip?.contains(long)==true)
                }
            }
            if let table=controller.table,let scroll=controller.tableScroll {
                precondition(table.allowsColumnResizing)
                let column=table.tableColumns[0],oldWidth=column.width
                column.width=oldWidth+160
                controller.tableViewColumnDidResize(Notification(name:NSTableView.columnDidResizeNotification,object:table))
                let changed=column.width;controller.render()
                precondition(column.width==changed && changed>oldWidth && scroll.hasHorizontalScroller)
                controller.window?.setContentSize(NSSize(width:480,height:440));controller.resizeColumns()
                precondition(column.width==changed && scroll.hasHorizontalScroller)
                controller.customColumns=false;controller.window?.setContentSize(NSSize(width:850,height:440));controller.resizeColumns()
            }
            if let view=controller.window?.contentView {
                view.layoutSubtreeIfNeeded()
                if let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                    view.cacheDisplay(in:view.bounds,to:bitmap)
                    try! bitmap.representation(using:.png,properties:[:])!.write(to:directory.appendingPathComponent("token-detail-\(style.rawValue).png"))
                }
            }
            controller.result=model;controller.titles=["synthetic":"合成对话 👩‍💻"];controller.selection=TokenDetailSelection();controller.render()
        }
        controller.close();precondition(controller.window==nil && controller.result==nil && controller.lease==nil && controller.timer==nil && controller.titles.isEmpty && controller.visibleRows.isEmpty && controller.catalog.isEmpty && controller.selection.session==nil)
        print("PASS Token detail four scopes, switchable session/tasks, retained adjustable columns, five themes and safe close")
    }
    #endif

}
