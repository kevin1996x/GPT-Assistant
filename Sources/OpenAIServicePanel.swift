import AppKit
import UserNotifications

/// A manually opened status window and independently opted-in background
/// reminder. The two public endpoints share one request/backoff schedule.
@MainActor final class OpenAIServicePanel:NSObject,NSWindowDelegate {
    private let prefs:UserDefaults
    private let memoryKey="status.public.notices.v1"
    private let lastAttemptKey="status.public.lastAttempt.v1"
    private let failuresKey="status.public.failures.v1"
    private var enabled=false,suspended=false
    private var generation:UInt64=0
    private var timer:Timer?
    private var task:Task<Void,Never>?
    private var authTask:Task<Void,Never>?
    private var allowedToNotify=false
    private var notifying:[String]=[]
    private var failures=0
    private var lastAttempt:Date?
    private var cache=OpenAIStatusCache()
    private var memory=OpenAIStatusNoticeMemory()
    private var panel:NSPanel?
    private var displayTimer:Timer?
    private var style:BubbleStyle = .blossom
    private var query:NSTextField?
    private var notice:NSTextField?
    private var rows:[OpenAIServiceGroup:NSTextField]=[:]
    private var incidents:NSTextView?
    private var reload:NSButton?
    private var message=""
    #if REMIMATE_DEMO
    private var demoRequest:(()->Void)?
    var demoWindow:NSWindow? {precondition(demoBundle);return panel}
    #endif
    init(prefs:UserDefaults = .standard){self.prefs=prefs;super.init()}
    var visibleWindowFrame:NSRect? {
        guard let panel,panel.isVisible,!panel.isMiniaturized,panel.isOnActiveSpace,panel.occlusionState.contains(.visible) else{return nil}
        return panel.frame
    }
    private func center()->UNUserNotificationCenter? {
        guard !demoBundle,Bundle.main.bundleURL.pathExtension=="app",Bundle.main.bundleIdentifier != nil else{return nil}
        return UNUserNotificationCenter.current()
    }
    private static func quiet(_ now:Date)->Bool {
        let hour=Calendar.current.component(.hour,from:now);return hour>=22 || hour<9
    }
    func configure(enabled value:Bool){
        guard value != enabled else{return}
        cancelWork()
        enabled=value;allowedToNotify=false
        if !value {
            prefs.removeObject(forKey:memoryKey);memory=OpenAIStatusNoticeMemory()
            if let center=center() {center.removePendingNotificationRequests(withIdentifiers:notifying)}
            notifying.removeAll();prefs.removeObject(forKey:lastAttemptKey);prefs.removeObject(forKey:failuresKey)
            message="提醒已关闭";render();return
        }
        if let stored=prefs.object(forKey:lastAttemptKey) as? Date,lastAttempt.map({$0<stored}) ?? true {lastAttempt=stored}
        failures=max(failures,min(4,max(0,prefs.integer(forKey:failuresKey))))
        memory=prefs.data(forKey:memoryKey).flatMap{try? JSONDecoder().decode(OpenAIStatusNoticeMemory.self,from:$0)} ?? OpenAIStatusNoticeMemory()
        if !suspended {authorizeNotifications()}
    }
    func suspend(){suspended=true;allowedToNotify=false;cancelWork();displayTimer?.invalidate();displayTimer=nil}
    func resume(){suspended=false;if enabled {authorizeNotifications()};if panel != nil {startDisplayTimer();render()}}
    func stop(){suspended=true;allowedToNotify=false;cancelWork();closePanel()}
    private func cancelWork(){
        generation &+= 1
        timer?.invalidate();timer=nil
        task?.cancel();task=nil;authTask?.cancel();authTask=nil
    }
    private func authorizeNotifications(){
        guard enabled,!suspended,let center=center(),authTask==nil else{return}
        let token=generation
        authTask=Task { @MainActor [weak self] in
            let setting=await center.notificationSettings()
            guard let self,!Task.isCancelled,self.generation==token,self.enabled,!self.suspended else{return}
            self.authTask=nil
            self.allowedToNotify=setting.authorizationStatus == .authorized || setting.authorizationStatus == .provisional
            if self.allowedToNotify {self.schedule()}
        }
    }
    private func schedule(){
        guard enabled,allowedToNotify,!suspended,task==nil,timer==nil else{return}
        let delay=OpenAIStatusPollPolicy.delay(now:Date(),lastAttempt:lastAttempt,failures:failures,manual:false)
        let timer=Timer(timeInterval:max(0.1,delay),repeats:false){[weak self] _ in
            MainActor.assumeIsolated {self?.timer=nil;self?.pollInBackground()}
        }
        self.timer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    private func pollInBackground(){
        guard enabled,allowedToNotify,!suspended,let center=center(),authTask==nil else{return}
        let token=generation
        authTask=Task { @MainActor [weak self] in
            let settings=await center.notificationSettings()
            guard let self,!Task.isCancelled,self.generation==token,self.enabled,!self.suspended else{return}
            self.authTask=nil
            self.allowedToNotify=settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            guard self.allowedToNotify,PublicUtility.service.reminderEnabled(self.prefs) else{return}
            self.request(manual:false)
        }
    }
    private func request(manual:Bool){
        guard !suspended,task==nil,manual ? panel != nil:(enabled && allowedToNotify) else{return}
        let now=Date(),delay=OpenAIStatusPollPolicy.delay(now:now,lastAttempt:lastAttempt,failures:failures,manual:manual)
        if delay>0 {
            if manual {message="稍后可刷新（约 \(Int(ceil(delay/60))) 分钟）";render()}
            else{schedule()}
            return
        }
        #if REMIMATE_DEMO
        if demoBundle {
            demoRequest?();return // never contact a real provider in a demo
        }
        #endif
        timer?.invalidate();timer=nil;lastAttempt=now;message="正在查询…"
        if enabled {prefs.set(now,forKey:lastAttemptKey)}
        let token=generation
        task=Task { @MainActor [weak self] in
            let response=await OpenAIServiceClient.fetch()
            guard let self,!Task.isCancelled,self.generation==token,!self.suspended,
                  (self.panel != nil || (self.enabled && self.allowedToNotify)) else{return}
            let finished=Date()
            self.cache.accept(summary:response.summary,incidents:response.incidents,at:finished)
            let failed=response.summary==nil || response.incidents==nil
            self.failures=response.rateLimited ? 4:failed ? min(4,self.failures+1):0
            if self.enabled {self.prefs.set(self.failures,forKey:self.failuresKey)}
            self.message=failed ? "部分或全部查询失败":""
            self.task=nil;self.render()
            if self.enabled,self.allowedToNotify {
                // No notification on a failed endpoint, unknown component or
                // first baseline. Quiet hours do not create delayed repeats.
                let changes=self.memory.evaluate(summary:response.summary,incidents:response.incidents)
                if let data=try? JSONEncoder().encode(self.memory) {self.prefs.set(data,forKey:self.memoryKey)}
                if !changes.isEmpty,!Self.quiet(finished) {await self.dispatch(changes,token:token)}
                self.schedule()
            }
        }
        render()
    }
    private func dispatch(_ changes:[String],token:UInt64) async {
        guard enabled,allowedToNotify,!suspended,token==generation,!Self.quiet(Date()),let center=center() else{return}
        let settings=await center.notificationSettings()
        guard !Task.isCancelled,enabled,token==generation,!suspended,!Self.quiet(Date()),
              settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else{return}
        let content=UNMutableNotificationContent();content.title="OpenAI 服务状态更新"
        content.body=changes.prefix(3).joined(separator:"；")+(changes.count>3 ? "（另有 \(changes.count-3) 项）":"")
        let id="remimate.openai.status."+UUID().uuidString
        notifying.append(id);if notifying.count>32 {notifying.removeFirst(notifying.count-32)}
        do {try await center.add(UNNotificationRequest(identifier:id,content:content,trigger:nil))}
        catch {}
        if token != generation || !enabled {center.removePendingNotificationRequests(withIdentifiers:[id])}
    }
    func show(style:BubbleStyle){
        self.style=style
        if let panel {
            render()
            #if REMIMATE_DEMO
            if demoBundle {return}
            #endif
            UtilityWindowPresentation.show(panel);return
        }
        makeWindow();render();startDisplayTimer()
        #if REMIMATE_DEMO
        if demoBundle {request(manual:true);return}
        #endif
        if let panel {UtilityWindowPresentation.show(panel)}
        // Initial explicit opening constitutes a manual public query; repeats
        // of the already-open window only bring it forward.
        if cache.attemptedAt==nil || OpenAIStatusPollPolicy.delay(now:Date(),lastAttempt:lastAttempt,failures:failures,manual:true)==0 {
            request(manual:true)
        }
    }
    @objc private func refresh(){request(manual:true)}
    @objc private func openSource(){NSWorkspace.shared.open(OpenAIServiceParser.website)}
    private func label(_ value:String,size:CGFloat=13,weight:NSFont.Weight = .regular)->NSTextField {
        let field=NSTextField(labelWithString:value);field.font = .systemFont(ofSize:size,weight:weight)
        field.isSelectable=true;field.isEditable=false;field.textColor=style.ink;return field
    }
    private func makeWindow(){
        let win=NSPanel(contentRect:NSRect(x:0,y:0,width:540,height:495),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        win.title="OpenAI 服务状态";win.isReleasedWhenClosed=false;UtilityWindowPresentation.configureFloating(win);win.delegate=self
        let stack=NSStackView();stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=8
        let content=win.contentView!;content.addSubview(stack);stack.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo:content.topAnchor,constant:16),stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:16),
            stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-16),stack.bottomAnchor.constraint(lessThanOrEqualTo:content.bottomAnchor,constant:-16)])
        let title=label("OpenAI 服务状态",size:18,weight:.semibold)
        let button=NSButton(title:"刷新",target:self,action:#selector(refresh));reload=button
        let source=NSButton(title:"官方状态页",target:self,action:#selector(openSource))
        let checked=label("尚未查询",size:11);query=checked
        let head=NSStackView(views:[title,button,source,checked]);head.orientation = .horizontal;head.alignment = .centerY;head.spacing=8
        stack.addArrangedSubview(head)
        let error=label("",size:12);notice=error;stack.addArrangedSubview(error)
        for group in OpenAIServiceGroup.allCases {
            let field=label("",size:group == .desktop ? 14:13,weight:group == .desktop || group == .overall ? .semibold:.regular)
            rows[group]=field;stack.addArrangedSubview(field)
        }
        stack.addArrangedSubview(label("现行及近期故障",size:14,weight:.semibold))
        let scroll=NSScrollView(frame:.zero);scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.drawsBackground=false
        let text=NSTextView(frame:NSRect(x:0,y:0,width:500,height:220));text.isEditable=false;text.isSelectable=true
        text.isVerticallyResizable=true;text.autoresizingMask=[.width];text.textContainer?.widthTracksTextView=true
        text.textContainerInset=NSSize(width:6,height:6);scroll.documentView=text;incidents=text
        stack.addArrangedSubview(scroll);scroll.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true
        scroll.heightAnchor.constraint(equalToConstant:215).isActive=true
        stack.addArrangedSubview(label("官方聚合状态，不代表个人账号可用性。",size:11))
        panel=win;win.center()
    }
    private func color(_ health:OpenAIHealth,cached:Bool)->NSColor {
        guard !cached else{return style.sub}
        switch health {case .operational:return style.labelTint(100);case .maintenance,.degraded:return style.labelTint(50);case .partial,.major:return style.labelTint(0);case .unknown:return style.sub}
    }
    private func startDisplayTimer(){
        guard displayTimer==nil,!suspended,!demoBundle,panel != nil else{return}
        let timer=Timer(timeInterval:60,repeats:true){[weak self] _ in
            MainActor.assumeIsolated {self?.render()}
        }
        displayTimer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    private func render(){
        guard let panel else{return}
        panel.appearance=style.panelAppearance;panel.backgroundColor=style.low
        let now=Date(),cached=cache.summaryStale(at:now),incidentCached=cache.incidentsStale(at:now)
        query?.stringValue=cache.attemptedAt.map{ResetNoticePresentation.localDateText($0)} ?? "尚未查询"
        query?.textColor=style.sub;notice?.textColor=style.sub;notice?.stringValue=message
        reload?.isEnabled=task==nil
        for (group,field) in rows {
            let health=cache.summary?.health(group) ?? .unknown
            field.stringValue=group.label+"："+(cached && cache.summary != nil ? "当前未知（上次："+health.label+"）":health.label)
            field.textColor=color(health,cached:cached)
        }
        var lines=[String]()
        if incidentCached && cache.incidents != nil {lines.append("上次有效故障记录；当前未知")}
        if let data=cache.incidents {
            if data.records.isEmpty {lines.append(incidentCached ? "上次记录无故障条目":"接口未返回近期故障条目")}
            for incident in data.display {
                lines.append(incident.title+" · "+incident.stage.label)
                lines.append("发布："+ResetNoticePresentation.localDateText(incident.published)+"  更新："+ResetNoticePresentation.localDateText(incident.updated))
                lines.append(incident.officialURL.absoluteString);lines.append("")
            }
        }else{lines.append("故障记录未知")}
        incidents?.backgroundColor=style.low;incidents?.textColor=style.ink;incidents?.font=NSFont.systemFont(ofSize:12)
        let joined=lines.joined(separator:"\n")
        if incidents?.string != joined {incidents?.string=joined}
        if let stack=panel.contentView?.subviews.first as? NSStackView {
            for field in stack.arrangedSubviews.compactMap({$0 as? NSTextField}) where !rows.values.contains(where:{$0===field}) && field !== notice {field.textColor=style.ink}
            if let head=stack.arrangedSubviews.first as? NSStackView,let title=head.arrangedSubviews.first as? NSTextField {title.textColor=style.ink}
        }
    }
    func windowWillClose(_ note:Notification){
        guard (note.object as AnyObject?)===panel else{return};closeReferences()
    }
    private func closePanel(){
        let old=panel;old?.delegate=nil;closeReferences();old?.close()
    }
    private func closeReferences(){
        displayTimer?.invalidate();displayTimer=nil
        panel=nil;query=nil;notice=nil;rows.removeAll();incidents=nil;reload=nil
        // Closing a manual-only window cancels its request. A separately
        // enabled, currently authorized background monitor may continue.
        if !(enabled && allowedToNotify){cancelWork()}
    }
}


#if REMIMATE_DEMO
extension OpenAIServicePanel {
    static func checkDemo(in directory:URL){
        precondition(demoBundle)
        let name="local.remimate.demo.status."+UUID().uuidString
        let prefs=UserDefaults(suiteName:name)!;defer{prefs.removePersistentDomain(forName:name)}
        let ui=OpenAIServicePanel(prefs:prefs)
        var calls=0;ui.demoRequest={calls+=1}
        ui.show(style:.blossom);precondition(calls==1 && ui.panel != nil && !ui.enabled && ui.task==nil)
        let original=ui.panel
        ui.show(style:.lunar);precondition(ui.panel===original && calls==1)
        let now=Date(),components=Dictionary(uniqueKeysWithValues:Set(OpenAIServiceGroup.allCases.flatMap(\.ids)).map{($0,OpenAIHealth.operational)})
        var changed=components;changed[OpenAIServiceGroup.desktop.ids[0]] = .degraded
        let summary=OpenAIStatusSummary(fetchedAt:now,overall:.degraded,components:changed)
        let record=OpenAIServiceIncident(id:"fixture1",title:"Synthetic service incident",stage:.investigating,published:now.addingTimeInterval(-3600),updated:now)
        let feed=OpenAIStatusIncidents(fetchedAt:now,records:[record])
        ui.cache.accept(summary:summary,incidents:feed,at:now)
        for theme in BubbleStyle.allCases {
            ui.show(style:theme);precondition(ui.panel===original)
            precondition(ui.rows[.desktop]?.stringValue.contains("性能下降")==true && ui.incidents?.isSelectable==true)
            precondition(ui.panel?.hidesOnDeactivate==false && ui.panel?.level == .floating)
            renderDemoPanel(ui.panel!,theme,directory.appendingPathComponent("openai-status-\(theme.rawValue).png"))
        }
        ui.cache.accept(summary:nil,incidents:nil,at:now);ui.render()
        precondition(ui.rows[.desktop]?.stringValue.contains("当前未知")==true)
        original?.performClose(nil);precondition(ui.panel==nil && ui.task==nil && ui.displayTimer==nil)
        print("PASS official status manual-only open, reuse, theme, selectable incident, stale unknown and native close")
    }
}
#endif
