import AppKit
import UserNotifications

/// Main-thread coordinator, independent of quota queries, updater and account state.
/// The caller owns a separate, explicit public-notice reminder opt-in.
@MainActor
final class ResetReminderController: NSObject, NSWindowDelegate {
    private let defaults: UserDefaults
    private let stateKey = "stats.resetNotice.v1.state"
    private let failuresKey = "stats.resetNotice.v1.failures"
    private let attemptKey = "stats.resetNotice.v1.lastAttempt"
    private var state = ResetNoticeState()
    private var enabled = false
    private var manualSession=false
    var isOpen:Bool {panel != nil}
    private var manualAccess:Bool {manualSession && ResetManualConsent.allowed(defaults)}
    private var canQuery:Bool {enabled || manualAccess}
    private var suspended = false
    private var generation: UInt64 = 0
    private var task: Task<Void,Never>?
    private var timer: DispatchWorkItem?
    private var failures = 0
    private var lastAttempt: Date?
    private var style: () -> BubbleStyle = { .blossom }
    private var latest: ResetNotice?
    private var sourceAsOf: Date?
    private var checkedAt: Date?
    private var status = ""
    private var panel: NSPanel?
    private var panelTheme:BubbleStyle?
    private var currentNotice: ResetNotice?
    private var statisticsHelp:NSPopover?
    private var expectedField:NSTextField?
    private var scopeField:NSTextField?
    private var countdownField:NSTextField?
    private var countdownTimer:Timer?
    private var countdownTheme:BubbleStyle = .blossom
    private var nativeIdentifier: String?
    var visibleWindowFrame:NSRect? {
        guard let panel,panel.isVisible,!panel.isMiniaturized,panel.isOnActiveSpace,panel.occlusionState.contains(.visible) else{return nil}
        return panel.frame
    }
    #if REMIMATE_DEMO
    var demoWindow:NSWindow? {precondition(demoBundle);return panel}
    #endif

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
    }

    func configure(enabled value: Bool, style: @escaping () -> BubbleStyle) {
        self.style = style
        if value == enabled {
            if !value && !manualSession {
                status=""
                defaults.removeObject(forKey: stateKey)
                state=ResetNoticeState()
                latest = nil; sourceAsOf = nil; checkedAt = nil
                closePanel()
            }
            return
        }
        invalidate()
        enabled = value
        if !value {
            manualSession=false
            defaults.removeObject(forKey: stateKey)
            state = ResetNoticeState()
            latest = nil; sourceAsOf = nil; checkedAt = nil
            status = ""
            closePanel()
            if let identifier = nativeIdentifier, let center = notificationCenter() {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
            }
            nativeIdentifier = nil
            return
        }
        state = defaults.data(forKey: stateKey).flatMap { try? JSONDecoder().decode(ResetNoticeState.self, from: $0) } ?? ResetNoticeState()
        lastAttempt = defaults.object(forKey: attemptKey) as? Date
        failures = min(4,max(0,defaults.integer(forKey:failuresKey)))
        latest=state.latestForDisplay
        sourceAsOf=state.newestSnapshot
        checkedAt=state.lastSuccessfulCheck
        status = ""
        if !suspended { schedule() }
    }

    func suspend() { suspended = true; invalidate();stopCountdown() }
    func resume() {
        suspended = false
        if enabled {schedule()}
        if canQuery {startCountdownIfNeeded()}
    }
    /// Quit cancels work but preserves preference and delivered keys for next launch.
    func stop() {
        suspended = true; invalidate();closePanel()
    }

    private func invalidate() {
        generation &+= 1
        task?.cancel(); task = nil
        timer?.cancel(); timer = nil
    }

    private func schedule(manual:Bool=false) {
        guard (manual ? manualAccess:enabled), !suspended, task == nil, timer == nil else { return }
        let now = Date()
        let delay = ResetNoticePollPolicy.delay(now:now,lastAttempt:lastAttempt,failures:failures,manual:manual)
        let token = generation
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, token == self.generation else { return }
                if manual {
                    guard self.manualAccess else {self.timer=nil;return}
                } else {
                    // Only background polling requires system notification permission.
                    let settings = await self.notificationCenter()?.notificationSettings()
                    guard token == self.generation else { return }
                    guard PublicUtility.reset.reminderEnabled(self.defaults),
                          settings?.authorizationStatus == .authorized || settings?.authorizationStatus == .provisional else {
                        self.timer = nil
                        return
                    }
                }
                self.timer = nil
                self.poll(manual:manual)
            }
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func persist(_ value: ResetNoticeState) {
        state = value
        if enabled,let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: stateKey) }
    }

    private static func quiet(_ now: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let hour = calendar.component(.hour, from: now)
        return hour >= 22 || hour < 9
    }
    private func notificationCenter() -> UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return nil }
        return UNUserNotificationCenter.current()
    }
    private func queryPermitted(manual:Bool,token:UInt64)->Bool {
        !Task.isCancelled && token==generation && !suspended &&
            (manual ? manualAccess:(enabled && PublicUtility.reset.reminderEnabled(defaults)))
    }
    private func poll(manual:Bool) {
        guard (manual ? manualAccess:enabled), !suspended, task == nil,!demoBundle else { return }
        let token = generation
        let now = Date()
        lastAttempt = now
        if enabled {defaults.set(now, forKey: attemptKey)}
        task = Task { @MainActor [weak self] in
            guard let self,self.queryPermitted(manual:manual,token:token) else{return}
            var response: ResetNoticeFeed?
            var limited=false
            do { response = try await ResetNoticeClient.fetch() }
            catch ResetNoticeClient.Failure.limited { limited=true;response=nil }
            catch { response = nil }
            guard self.queryPermitted(manual:manual,token:token) else{return}
            if limited {self.failures=4}
            let finished = Date()
            if let response,
               self.state.newestSnapshot.map({response.asOf >= $0}) ?? true {
                self.failures = 0
                self.sourceAsOf = response.asOf
                // Always persist first-success baseline or updated revision watermark.
                var baseline = self.state
                _ = baseline.evaluate(response, now: finished, mayNotify: false)
                self.persist(baseline)
                self.latest=baseline.latestForDisplay
                self.checkedAt=baseline.lastSuccessfulCheck
                self.status=self.latest==nil ? "暂无可验证公开记录":
                    (baseline.latestSnapshot != response.asOf || response.records.isEmpty ? "暂无新记录 · 显示缓存":"")
                // A quiet hour never consumes new notices. OS permission denied does
                // not bypass system Focus with an unsolicited floating panel.
                if self.enabled && !Self.quiet(finished) {
                    var proposed = self.state
                    let notices = proposed.evaluate(response, now: finished, mayNotify: true)
                    if !notices.isEmpty, let event = notices.last {
                        let delivered = await self.dispatch(event, count: notices.count, token: token)
                        guard !Task.isCancelled, token == self.generation, self.enabled, !self.suspended else { return }
                        if delivered { self.persist(proposed) }
                    }
                }
            } else {
                self.status = "查询失败"
                self.failures = min(4, self.failures + 1)
            }
            if self.enabled {self.defaults.set(self.failures,forKey:self.failuresKey)}
            self.task = nil
            if self.panel != nil {self.showLatest(userInitiated:false,activate:false)}
            self.schedule()
        }
        if panel != nil {showLatest(userInitiated:false,activate:false)}
    }

    private func dispatch(_ event: ResetNotice, count: Int, token: UInt64) async -> Bool {
        guard enabled, !suspended, generation == token, !Self.quiet(Date()), let center = notificationCenter() else {
            return false
        }
        let settings = await center.notificationSettings()
        guard enabled, !suspended, generation == token, !Task.isCancelled, !Self.quiet(Date()),
              settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return false }
        let content = UNMutableNotificationContent()
        content.title = Self.heading(event)
        content.body = Self.dateText(event.published) + " · NextReset 第三方记录" +
            (count > 1 ? "（另有 \(count-1) 条）" : "") +
            "。不代表本账户额度到账；在菜单查看原帖。"
        // No sound or time-sensitive interruption; defer to system Focus.
        let identifier = "remimate.reset-notice." + UUID().uuidString
        nativeIdentifier = identifier
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
            guard generation == token, enabled, !suspended else {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                return false
            }
            return true
        } catch {
            return false
        }
    }

    private static let announcementTitle="特殊额度重置公告"
    private static func stageLabel(_ event:ResetNotice)->String {
        let prefix=event.kind=="banked" ? "重置卡":""
        switch event.stageGroup {
        case "announcement":return prefix+"预告"
        case "rollout":return prefix+"发放中"
        default:return prefix+"已确认"
        }
    }
    private static func heading(_ event:ResetNotice)->String {announcementTitle+" · "+stageLabel(event)}

    private static func dateText(_ date: Date) -> String {ResetNoticePresentation.dateText(date)}

    /// Explicit manual consent is separate from a background reminder. Opening
    /// a manually authorized window queries once, never starts polling/notifications.
    func showManual(style:@escaping ()->BubbleStyle){
        guard ResetManualConsent.allowed(defaults) else{return}
        self.style=style
        manualSession=true
        showLatest(userInitiated:true)
    }

    /// Revocation cancels even a late manual network response. Independent
    /// reminder permission stays unchanged and may resume its own polling.
    func revokeManualAccess() {
        ResetManualConsent.revoke(defaults)
        invalidate();closePanel()
        if !enabled {latest=nil;sourceAsOf=nil;checkedAt=nil;state=ResetNoticeState();status=""}
        if enabled && !suspended {schedule()}
    }

    /// Only after explicit manual or reminder opt-in. Never asks for notification permissions
    /// here. On first empty view, schedule a query; manual queries respect cache
    /// and failure backoff. Background redraws do not trigger another query.
    func showLatest(userInitiated:Bool=false,activate:Bool=true) {
        guard demoBundle || canQuery else{closePanel();return}
        let existing=panel
        let appearance=style()
        if userInitiated,let existing,panelTheme==appearance {
            // Reopening is a focus action, not a data refresh. Preserve the
            // current content/selection and any in-flight query.
            #if REMIMATE_DEMO
            if demoBundle {startCountdownIfNeeded();return}
            #endif
            if activate {UtilityWindowPresentation.show(existing)}
            startCountdownIfNeeded();return
        }
        if userInitiated,existing==nil,latest==nil {requestManualRefresh()}
        statisticsHelp?.close();statisticsHelp=nil
        stopCountdown(clearFields:true)
        let heading = NSTextField(labelWithString:Self.announcementTitle)
        heading.font = .systemFont(ofSize:18,weight:.semibold)
        heading.textColor=appearance.ink
        let refresh=NSButton(title:"手动查询",target:self,action:#selector(refreshLatest))
        refresh.isEnabled=manualAccess && !suspended && task==nil && !demoBundle
        let now=Date()
        let delay=ResetNoticePollPolicy.delay(now:now,lastAttempt:lastAttempt,failures:failures,manual:true)
        if task != nil { refresh.toolTip="正在查询…" }
        else if delay>0 { refresh.toolTip="可查询时间："+ResetNoticePresentation.localDateText(now.addingTimeInterval(delay)) }
        let query=NSTextField(labelWithString:checkedAt.map{ResetNoticePresentation.localDateText($0)} ?? "—")
        query.font = .monospacedDigitSystemFont(ofSize:11,weight:.regular)
        query.textColor=appearance.sub;query.isSelectable=true;query.isEditable=false
        query.maximumNumberOfLines=1;query.setContentCompressionResistancePriority(.required,for:.horizontal)
        query.toolTip="本次查询";query.setAccessibilityLabel("本次查询："+query.stringValue)
        heading.setContentCompressionResistancePriority(.required,for:.horizontal)
        refresh.setContentCompressionResistancePriority(.required,for:.horizontal)
        let toolbar=NSStackView(views:[heading,refresh,query]);toolbar.orientation = .horizontal;toolbar.alignment = .centerY;toolbar.spacing=9
        // Keep the existing width unless native text metrics require more.
        let width:CGFloat=max(438,ceil(toolbar.fittingSize.width)+36)
        let content=NSView()
        content.wantsLayer=true;content.layer?.backgroundColor=appearance.low.cgColor
        func label(_ text: String, color: NSColor, size: CGFloat = 12) -> NSTextField {
            let view = NSTextField(wrappingLabelWithString:text)
            view.font = .systemFont(ofSize:size)
            view.textColor = color;view.isSelectable=true;view.isEditable=false
            view.preferredMaxLayoutWidth = width - 36
            view.widthAnchor.constraint(equalToConstant: width-36).isActive = true
            return view
        }
        var displayStatus = status
        if let sourceAsOf, Date().timeIntervalSince(sourceAsOf)>7200 {
            displayStatus = status.hasPrefix("查询失败") ? "查询失败 · 公开数据已过期":"公开数据已过期"+(status.isEmpty ? "":" · "+status)
        }
        var sections:[NSView]=[toolbar]
        if !displayStatus.isEmpty {sections.append(label(displayStatus,color:appearance.sub))}
        if let latest {
            currentNotice = latest
            sections.append(label("公告发布时间："+Self.dateText(latest.published)+" · "+Self.stageLabel(latest),color:appearance.ink))
            let countdown=ResetNoticePresentation.expectedCountdown(latest,now:Date())
            let pending=countdown?.hasPrefix("还有 ")==true
            // Expected time and applicable scope communicate one matching
            // timing state. Unknown, elapsed, and confirmed use neutral ink.
            let timingColor=pending ? appearance.labelTint(100):appearance.ink
            countdownTheme=appearance
            if let expected=latest.expected {
                let expectedLabel=label("预计重置时间："+Self.dateText(expected),color:timingColor,size:13)
                expectedLabel.font = .systemFont(ofSize:13,weight:.semibold)
                expectedField=expectedLabel
                sections.append(expectedLabel)
                if let countdown {
                    let row=label(countdown,color:pending ? appearance.labelTint(100):appearance.sub,size:13)
                    row.font = .systemFont(ofSize:13,weight:.semibold);row.maximumNumberOfLines=1
                    countdownField=row;sections.append(row)
                }
            }
            let scope=label("范围："+latest.scopeText,color:timingColor,size:13)
            scope.font = .systemFont(ofSize:13,weight:.semibold);scopeField=scope;sections.append(scope)
            if ResetNoticeFeed.trustedPost(latest.post) {
                let button = NSButton(title:"查看 Tibo 原帖",target:self,action:#selector(openPost))
                button.bezelStyle = .rounded
                sections.append(button)
            }
        } else { currentNotice = nil; if displayStatus != "暂无可验证公开记录" {sections.append(label("暂无已确认公告",color:appearance.ink))} }
        let statisticTitle=NSTextField(labelWithString:"已确认公开重置次数")
        statisticTitle.font = .systemFont(ofSize:14,weight:.semibold);statisticTitle.textColor=appearance.ink
        statisticTitle.isSelectable=true;statisticTitle.isEditable=false
        let help=NSButton(title:"ⓘ",target:self,action:#selector(showStatisticsHelp(_:)))
        help.isBordered=false
        help.attributedTitle=NSAttributedString(string:"ⓘ",attributes:[.font:NSFont.systemFont(ofSize:16,weight:.semibold),.foregroundColor:appearance.ink])
        help.contentTintColor=appearance.ink;help.widthAnchor.constraint(equalToConstant:26).isActive=true
        help.heightAnchor.constraint(equalToConstant:24).isActive=true
        help.toolTip="重置次数统计口径及原始证据";help.setAccessibilityLabel("重置次数统计口径及原始证据")
        let statsHeader=NSStackView(views:[statisticTitle,help]);statsHeader.orientation = .horizontal;statsHeader.alignment = .centerY;statsHeader.spacing=6
        sections.append(statsHeader)
        let statistics=state.statisticsSnapshot?.report(now:Date())
        func countText(_ count:ResetNoticeStatisticsSnapshot.Counts?)->String {
            let total=count.map{String($0.total)} ?? "—"
            let global=count.map{String($0.global)} ?? "—"
            let banked=count.map{String($0.banked)} ?? "—"
            return "合计 "+total+" · 全员 "+global+" · 重置卡 "+banked
        }
        sections.append(label("今年："+countText(statistics?.yearCount),color:appearance.ink))
        sections.append(label("近 30 天："+countText(statistics?.recentCount),color:appearance.ink))
        if let cached=state.statisticsSnapshot,sourceAsOf != cached.asOf || status.hasPrefix("查询失败") {
            sections.append(label("上次有效统计："+Self.dateText(cached.asOf),color:appearance.sub))
        }
        if let sourceAsOf {
            sections.append(label("公开源更新时间："+Self.dateText(sourceAsOf),color:appearance.sub))
        }
        let attribution=label("NextReset（独立来源）· 记录可能不全，不代表个人到账。",color:appearance.sub)
        // Preserve source evidence and revision information without the
        // unwanted permanent clutter. Available on hover / accessibility help.
        if let latest {
            let details="NextReset 主要证据已核验；修订 \(latest.revision)，原帖 \(latest.post)"
            attribution.toolTip=details;attribution.setAccessibilityHelp(details)
        }
        sections.append(attribution)
        let stack = NSStackView(views:sections)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo:content.topAnchor,constant:18),
            stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:18),
            stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-18),
            stack.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-18)
        ])
        let size=NSSize(width:width,height:max(220,stack.fittingSize.height+36))
        let p=existing ?? NSPanel(contentRect:NSRect(origin:.zero,size:size),
                      styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        p.title=Self.announcementTitle; p.isReleasedWhenClosed=false;UtilityWindowPresentation.configureFloating(p);p.delegate=self
        p.appearance=appearance.panelAppearance;p.backgroundColor=appearance.low;p.contentView=content
        p.setContentSize(size)
        if existing==nil {p.center()}
        panel=p;panelTheme=appearance
        #if REMIMATE_DEMO
        if demoBundle {startCountdownIfNeeded();return}
        #endif
        if activate {UtilityWindowPresentation.show(p)}
        startCountdownIfNeeded()
        // Background content updates never order a window ahead of another app.
    }
    private func stopCountdown(clearFields:Bool=false){
        countdownTimer?.invalidate();countdownTimer=nil
        if clearFields {expectedField=nil;scopeField=nil;countdownField=nil}
    }
    private func tickCountdown(now:Date=Date()){
        guard canQuery,!suspended,let panel,!panel.isMiniaturized,(panel.isVisible || demoBundle),
              let notice=currentNotice,let field=countdownField,
              let text=ResetNoticePresentation.expectedCountdown(notice,now:now) else{stopCountdown();return}
        let pending=text.hasPrefix("还有 ")
        // Don't rebuild any view or window; avoid disrupting a selection in
        // the countdown itself. Other text and scroll/popover state stay put.
        let selecting=field.currentEditor() != nil
        if field.stringValue != text && !selecting {field.stringValue=text}
        field.textColor=pending ? countdownTheme.labelTint(100):countdownTheme.sub
        let timingColor=pending ? countdownTheme.labelTint(100):countdownTheme.ink
        expectedField?.textColor=timingColor
        scopeField?.textColor=timingColor
        if !pending && !selecting {stopCountdown()}
    }
    private func startCountdownIfNeeded(){
        guard canQuery,!suspended,let panel,!panel.isMiniaturized,(panel.isVisible || demoBundle),countdownField != nil else{return}
        tickCountdown()
        guard countdownTimer==nil,let notice=currentNotice,
              ResetNoticePresentation.expectedCountdown(notice,now:Date())?.hasPrefix("还有 ")==true || countdownField?.stringValue.hasPrefix("还有 ")==true else{return}
        let timer=Timer(timeInterval:1,repeats:true){[weak self] _ in MainActor.assumeIsolated {self?.tickCountdown()}}
        countdownTimer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    func windowDidMiniaturize(_ notification:Notification){
        guard (notification.object as AnyObject?)===panel else{return}
        stopCountdown()
    }
    func windowDidDeminiaturize(_ notification:Notification){
        guard (notification.object as AnyObject?)===panel else{return}
        startCountdownIfNeeded()
    }
    private func requestManualRefresh(){
        guard manualAccess,!suspended,task==nil else{return}
        timer?.cancel();timer=nil;generation &+= 1
        schedule(manual:true)
    }
    @objc private func refreshLatest(){
        guard task==nil,ResetNoticePollPolicy.delay(now:Date(),lastAttempt:lastAttempt,failures:failures,manual:true)==0 else{return}
        requestManualRefresh()
        showLatest()
    }

    @objc private func showStatisticsHelp(_ sender:NSButton){
        statisticsHelp?.close()
        let appearance=style()
        let explanation="按本地日历：今年自 1 月 1 日；近 30 天含今天，可跨年。已确认公开事件去重；重置卡为发放次数，非个人余额，记录可能不全。— 未查询，0 无确认记录。"
        let detail=NSTextField(wrappingLabelWithString:explanation)
        detail.font = .systemFont(ofSize:13);detail.textColor=appearance.ink
        detail.isSelectable=true;detail.isEditable=false;detail.preferredMaxLayoutWidth=300
        let source=NSButton(title:"NextReset 数据来源",target:self,action:#selector(openStatisticsSource))
        source.toolTip="查看公开原帖、证据及修订记录"
        source.setAccessibilityLabel("NextReset 数据来源：公开原帖、证据及修订记录")
        let stack=NSStackView(views:[detail,source]);stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=8
        detail.widthAnchor.constraint(equalToConstant:300).isActive=true
        let content=NSView();content.wantsLayer=true;content.layer?.backgroundColor=appearance.low.cgColor
        stack.translatesAutoresizingMaskIntoConstraints=false;content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:12),
            stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-12),
            stack.topAnchor.constraint(equalTo:content.topAnchor,constant:12),
            stack.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-12)])
        let controller=NSViewController();controller.view=content
        let popover=NSPopover();popover.behavior = .transient;popover.contentViewController=controller
        popover.contentSize=NSSize(width:324,height:stack.fittingSize.height+24);statisticsHelp=popover
        #if REMIMATE_DEMO
        if demoBundle {return}
        #endif
        popover.show(relativeTo:sender.bounds,of:sender,preferredEdge:.maxY)
    }
    @objc private func openStatisticsSource(){
        // Explicit click only; no additional polling or copying of the public
        // event archive. The cached typed events retain provenance internally.
        guard let url=URL(string:"https://nextreset.org/developers/#dataset-codex") else{return}
        NSWorkspace.shared.open(url)
    }
    @objc private func openPost() {
        guard let post=currentNotice?.post, ResetNoticeFeed.trustedPost(post), let url=URL(string:post) else {return}
        NSWorkspace.shared.open(url)
    }
    func windowWillClose(_ notification:Notification){
        guard (notification.object as AnyObject?)===panel else{return}
        panel=nil;panelTheme=nil;currentNotice=nil;statisticsHelp?.close();statisticsHelp=nil;stopCountdown(clearFields:true)
        let wasManual=manualSession;manualSession=false
        if !enabled || wasManual {invalidate();if enabled && !suspended {schedule()}}
    }
    @objc private func closePanel(){
        let old=panel;panel=nil;panelTheme=nil;currentNotice=nil;statisticsHelp?.close();statisticsHelp=nil;stopCountdown(clearFields:true);old?.delegate=nil;old?.close()
        let wasManual=manualSession;manualSession=false
        if !enabled || wasManual {invalidate();if enabled && !suspended {schedule()}}
    }
}

#if REMIMATE_DEMO
extension ResetReminderController {
    static func checkDemo(in directory:URL) {
        precondition(demoBundle)
        let manualName="local.remimate.demo.manual.notice."+UUID().uuidString
        let manualPrefs=UserDefaults(suiteName:manualName)!
        let manual=ResetReminderController(defaults:manualPrefs)
        manual.showManual(style:{.blossom})
        precondition(manual.panel==nil && manual.timer==nil)
        precondition(!ResetManualConsent.authorize(manualPrefs){false})
        precondition(ResetManualConsent.authorize(manualPrefs){true})
        manual.showManual(style:{.blossom})
        precondition(manual.panel != nil && manual.manualSession && !manual.enabled && manual.task==nil)
        let manualWindow=manual.panel;manual.showLatest(userInitiated:true)
        precondition(manual.panel===manualWindow && !manual.enabled)
        manualWindow?.performClose(nil)
        precondition(manual.panel==nil && !manual.manualSession && manual.task==nil && manual.timer==nil)
        precondition(ResetManualConsent.allowed(UserDefaults(suiteName:manualName)!))
        manual.showManual(style:{.blossom});precondition(manual.panel != nil && manual.timer != nil)
        let queuedGeneration=manual.generation
        precondition(manual.queryPermitted(manual:true,token:queuedGeneration))
        manual.revokeManualAccess()
        precondition(!manual.queryPermitted(manual:true,token:queuedGeneration) && !manual.queryPermitted(manual:true,token:manual.generation))
        precondition(!ResetManualConsent.allowed(manualPrefs) && manual.panel==nil && manual.timer==nil && manual.task==nil)
        manualPrefs.removePersistentDomain(forName:manualName)
        let name="local.gptassistant.demo.notices."+UUID().uuidString
        let prefs=UserDefaults(suiteName:name)!
        defer {prefs.removePersistentDomain(forName:name)}
        let ui=ResetReminderController(defaults:prefs)
        let now=Date()
        precondition(ResetManualConsent.authorize(prefs){true})
        ui.enabled=true;ui.showManual(style:{.blossom})
        precondition(ui.timer != nil && ui.task==nil,"empty notice schedules query but demo never contacts provider")
        let emptyStack=ui.panel!.contentView!.subviews.compactMap{$0 as? NSStackView}.first!
        precondition(emptyStack.arrangedSubviews.compactMap{($0 as? NSTextField)?.stringValue}.contains("今年：合计 — · 全员 — · 重置卡 —"))
        let emptyToolbar=emptyStack.arrangedSubviews.first as! NSStackView
        precondition((emptyToolbar.arrangedSubviews.last as? NSTextField)?.stringValue=="—")
        ui.lastAttempt=now
        ui.refreshLatest()
        precondition(ui.status.isEmpty && ui.checkedAt==nil && ui.panel?.contentView===emptyStack.superview)
        ui.showLatest()
        let cooldownStack=ui.panel!.contentView!.subviews.compactMap{$0 as? NSStackView}.first!
        let cooldownToolbar=cooldownStack.arrangedSubviews.first as! NSStackView
        precondition((cooldownToolbar.arrangedSubviews[1] as? NSButton)?.toolTip?.hasPrefix("可查询时间")==true)
        ui.invalidate();ui.enabled=false
        let global=ResetNotice(id:"reset-fixture-global",revision:2,kind:"automatic_global",stage:"confirmed",post:"https://x.com/thsottiaux/status/21",published:now,expected:nil,plans:[],unqualifiedGlobal:true)
        let banked=ResetNotice(id:"reset-fixture-bank",revision:1,kind:"banked",stage:"confirmed",post:"https://x.com/thsottiaux/status/22",published:now,expected:nil,plans:[])
        ui.state.statisticsSnapshot=ResetNoticeStatisticsSnapshot(asOf:now,records:[global,banked])
        ui.status="";ui.sourceAsOf=now;ui.checkedAt=now
        for theme in BubbleStyle.allCases {
            ui.style={theme}
            for stage in ["announced","confirmed"] {
                ui.latest=ResetNotice(id:"reset-demo",revision:1,kind:"automatic_global",stage:stage,
                    post:"https://x.com/thsottiaux/status/1",published:now,expected:now.addingTimeInterval(600),plans:stage=="announced" ? ["plus"]:[],
                    unqualifiedGlobal:stage=="confirmed")
                ui.showLatest()
                let panel=ui.panel!
                let stack=panel.contentView!.subviews.compactMap{$0 as? NSStackView}.first!
                let labels=stack.arrangedSubviews.compactMap{($0 as? NSTextField)?.stringValue}
                precondition(labels.contains("范围："+ui.latest!.scopeText))
                precondition(panel.title==Self.announcementTitle && !labels.contains(Self.heading(ui.latest!)))
                let toolbar=stack.arrangedSubviews.first as! NSStackView
                let query=toolbar.arrangedSubviews.last as! NSTextField
                precondition((toolbar.arrangedSubviews[0] as? NSTextField)?.stringValue==Self.announcementTitle)
                precondition((toolbar.arrangedSubviews[1] as? NSButton)?.title=="手动查询")
                precondition(query.stringValue==ResetNoticePresentation.localDateText(now) && query.isSelectable && !query.isEditable)
                precondition(!query.stringValue.contains("UTC") && !query.stringValue.contains("本次查询"))
                precondition(!labels.contains(where:{$0.hasPrefix("本次查询") || $0.contains("公开完成声明")}))
                panel.contentView?.layoutSubtreeIfNeeded()
                precondition(toolbar.fittingSize.width<=panel.contentView!.bounds.width-36+1,"toolbar fits without clipping")
                precondition(query.frame.width+1>=query.intrinsicContentSize.width,"query timestamp fits")
                precondition(labels.contains("今年：合计 2 · 全员 1 · 重置卡 1"))
                precondition(labels.contains("近 30 天：合计 2 · 全员 1 · 重置卡 1"))
                let info=stack.arrangedSubviews.compactMap{$0 as? NSStackView}.flatMap{$0.arrangedSubviews}.compactMap{$0 as? NSButton}.first{$0.title=="ⓘ"}!
                precondition(info.isEnabled && info.accessibilityLabel()==info.toolTip)
                info.performClick(nil)
                let helpStack=ui.statisticsHelp?.contentViewController?.view.subviews.compactMap{$0 as? NSStackView}.first
                let detail=helpStack?.arrangedSubviews.first as? NSTextField
                precondition(detail?.isSelectable==true && detail?.isEditable==false)
                precondition(detail?.stringValue.contains("近 30 天含今天，可跨年")==true && detail?.stringValue.contains("非个人余额")==true)
                precondition(detail?.stringValue.contains("— 未查询，0 无确认记录")==true && !(detail?.stringValue.contains("https://x.com") ?? true))
                precondition((helpStack?.arrangedSubviews.last as? NSButton)?.title=="NextReset 数据来源")
                precondition(ui.state.statisticsSnapshot?.records.contains(where:{$0.post=="https://x.com/thsottiaux/status/22"})==true)
                precondition((ui.statisticsHelp?.contentSize.height ?? 500)<230,"compact explanation")

                ui.statisticsHelp?.close();ui.statisticsHelp=nil
                precondition(labels.contains("公告发布时间："+Self.dateText(now)+" · "+Self.stageLabel(ui.latest!)) && labels.contains("预计重置时间："+Self.dateText(ui.latest!.expected!)))
                let published=stack.arrangedSubviews.compactMap{$0 as? NSTextField}.first{$0.stringValue.hasPrefix("公告发布时间：")}!
                let content=panel.contentView!
                for field in [published,ui.expectedField!] {
                    let frame=field.convert(field.bounds,to:content)
                    let measured=field.cell!.cellSize(forBounds:field.bounds)
                    precondition(frame.minX>=content.bounds.minX-1 && frame.maxX<=content.bounds.maxX+1 &&
                                 frame.minY>=content.bounds.minY-1 && frame.maxY<=content.bounds.maxY+1 &&
                                 field.bounds.width+1>=measured.width && field.bounds.height+1>=measured.height &&
                                 field.bounds.width+1>=field.intrinsicContentSize.width &&
                                 field.bounds.height+1>=field.intrinsicContentSize.height,
                                 "long notice labels fit actual content and minimum-width window without clipping")
                }
                precondition(ui.expectedField?.font==NSFont.systemFont(ofSize:13,weight:.semibold))
                let scope=stack.arrangedSubviews.compactMap{$0 as? NSTextField}.first{$0.stringValue.hasPrefix("范围：")}
                precondition(scope?.font==NSFont.systemFont(ofSize:13,weight:.semibold) && scope?.textColor==ui.expectedField?.textColor && scope===ui.scopeField)

                if stage=="announced" {
                    precondition(ui.expectedField?.textColor==theme.labelTint(100) && scope?.textColor==theme.labelTint(100) && ui.countdownField?.stringValue.hasPrefix("还有 ")==true)
                } else {
                    precondition(ui.expectedField?.textColor==theme.ink && scope?.textColor==theme.ink && ui.countdownField==nil)
                }

                precondition(!labels.contains(where:{$0.hasPrefix("验证：") || $0.hasPrefix("上次公开记录") || $0.hasPrefix("原帖时间")}))
                precondition(stack.arrangedSubviews.compactMap{$0 as? NSTextField}.allSatisfy{$0.isSelectable && !$0.isEditable})
                precondition(panel.hidesOnDeactivate==false && panel.level == .floating)
                let oldContent=panel.contentView
                let oldCountdown=ui.countdownField
                ui.showLatest(userInitiated:true)
                precondition(ui.panel===panel && panel.contentView===oldContent && ui.countdownField===oldCountdown && ui.task==nil && ui.timer==nil)
                ui.showLatest(userInitiated:false,activate:false)
                precondition(ui.panel===panel,"refresh preserves window identity")
                precondition(stack.arrangedSubviews.contains{($0 as? NSButton)?.title=="查看 Tibo 原帖"})
                precondition(!ui.enabled && ui.task==nil && ui.timer==nil)
                renderDemoPanel(panel,theme,directory.appendingPathComponent("notice-\(theme.rawValue)-\(stage).png"))
                if stage=="announced" {
                    // Exercise the actual timer boundary under every palette.
                    // No polling is enabled and the very same view survives.
                    let liveScope=ui.scopeField,liveExpected=ui.expectedField
                    ui.enabled=true;ui.tickCountdown(now:ui.latest!.expected!)
                    precondition(ui.panel===panel && ui.scopeField===liveScope && ui.expectedField===liveExpected)
                    precondition(liveScope?.textColor==theme.ink && liveExpected?.textColor==theme.ink && ui.countdownField?.stringValue=="等待确认")
                    ui.enabled=false
                }
                precondition(panel.standardWindowButton(.closeButton) != nil && !stack.arrangedSubviews.contains{($0 as? NSButton)?.title=="关闭"})
                panel.performClose(nil)
                precondition(ui.panel==nil && ui.currentNotice==nil)
            }
        }
        // Explicit synthetic pending fixture: no schedule/network is started.
        ui.enabled=true
        let expected=now.addingTimeInterval(120)
        ui.latest=ResetNotice(id:"reset-timer",revision:1,kind:"automatic_global",stage:"rollout",post:"https://x.com/thsottiaux/status/25",published:now,expected:expected,plans:[])
        ui.showLatest()
        let samePanel=ui.panel
        let sameExpected=ui.expectedField
        let sameCountdown=ui.countdownField
        let sameScope=ui.scopeField
        precondition(sameScope?.textColor==sameExpected?.textColor)
        precondition(ui.countdownTimer != nil && ui.timer==nil && ui.task==nil)
        ui.tickCountdown(now:expected.addingTimeInterval(-5))
        precondition(ui.countdownField?.stringValue=="还有 5 秒" && ui.panel===samePanel && ui.expectedField===sameExpected && ui.countdownField===sameCountdown)
        ui.tickCountdown(now:expected)
        precondition(ui.countdownField?.stringValue=="等待确认" && ui.countdownTimer==nil && ui.scopeField===sameScope && sameScope?.textColor==sameExpected?.textColor && sameScope?.textColor==ui.countdownTheme.ink)
        ui.showLatest()
        precondition(ui.countdownTimer != nil)
        ui.suspend();precondition(ui.countdownTimer==nil)
        ui.suspended=false
        ui.startCountdownIfNeeded();precondition(ui.countdownTimer != nil)
        ui.panel?.performClose(nil);precondition(ui.countdownTimer==nil && ui.countdownField==nil && ui.scopeField==nil && ui.panel==nil)
        ui.enabled=false
        ui.latest=ResetNotice(id:"reset-no-time",revision:1,kind:"automatic_global",stage:"announced",post:"https://x.com/thsottiaux/status/26",published:now,expected:nil,plans:[])
        ui.showLatest();precondition(ui.expectedField==nil && ui.scopeField?.textColor==ui.style().ink && ui.countdownField==nil && ui.countdownTimer==nil);ui.closePanel()
        ui.status="查询失败";ui.showLatest()
        let failed=ui.panel!.contentView!.subviews.compactMap{$0 as? NSStackView}.first!
        let failedLabels=failed.arrangedSubviews.compactMap{($0 as? NSTextField)?.stringValue}
        let failedToolbar=failed.arrangedSubviews.first as! NSStackView
        precondition((failedToolbar.arrangedSubviews.last as? NSTextField)?.stringValue==ResetNoticePresentation.localDateText(now))
        precondition(failedLabels.contains("近 30 天：合计 2 · 全员 1 · 重置卡 1"))
        precondition(failedLabels.contains(where:{$0.hasPrefix("上次有效统计：")}))
        ui.configure(enabled:false,style:{.blossom})
        precondition(ui.state.statisticsSnapshot==nil && ui.panel==nil)
        ui.stop()
        precondition(ui.panel==nil && ui.task==nil)
        print("PASS demo notice panels: five themes, announcement, completion, trusted source and close without polling")
    }
}
#endif
