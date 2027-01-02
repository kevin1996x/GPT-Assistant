import AppKit

@MainActor final class IPPanelController:NSObject,NSWindowDelegate {
    private let client=IPCheckClient()
    private let state=IPCheckPanelState()
    private var work:Task<Void,Never>?
    private var panel:NSPanel?
    private var detail:NSTextField?
    private var address:NSTextField?
    private var check,reveal,copyButton:NSButton?
    // No persistent IP consent: opening is local and every check requires
    // its own explicit confirmation. Closed panels reject all late results.
    private var enabled:Bool { !demoBundle && state.isOpen }
    #if REMIMATE_DEMO
    private var fixtureConsent:(()->Bool)?
    private var fixtureFetch:(()->IPCheckResult?)?
    #endif
    var visibleWindowFrame:NSRect? {
        guard let panel,panel.isVisible,!panel.isMiniaturized,panel.isOnActiveSpace,panel.occlusionState.contains(.visible) else{return nil}
        return panel.frame
    }
    #if REMIMATE_DEMO
    var demoWindow:NSWindow? {precondition(demoBundle);return panel}
    #endif
    func show(style:BubbleStyle){
        if let panel {
            panel.appearance=style.panelAppearance;panel.backgroundColor=style.low
            func recolor(_ view:NSView){
                if let text=view as? NSTextField {text.textColor=style.ink}
                view.subviews.forEach(recolor)
            }
            if let content=panel.contentView {recolor(content)}
            #if REMIMATE_DEMO
            if demoBundle {return}
            #endif
            UtilityWindowPresentation.show(panel);return
        }
        state.open()
        let p=NSPanel(contentRect:NSRect(x:0,y:0,width:480,height:455),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        p.title="RemiMate · 出口 IP";p.isReleasedWhenClosed=false;p.delegate=self;p.appearance=style.panelAppearance;p.backgroundColor=style.low
        p.sharingType = .none;UtilityWindowPresentation.configureFloating(p)
        let stack=NSStackView();stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=12
        func line(_ text:String,_ size:CGFloat=13)->NSTextField{
            let field=NSTextField(wrappingLabelWithString:text)
            field.font = .systemFont(ofSize:size,weight:size>14 ? .semibold:.regular)
            field.textColor=style.ink;field.preferredMaxLayoutWidth=428
            field.widthAnchor.constraint(equalToConstant:428).isActive=true
            stack.addArrangedSubview(field);return field
        }
        func button(_ label:String,_ action:Selector)->NSButton {NSButton(title:label,target:self,action:action)}
        _=line("本次网络出口 · IPQuery",18)
        _=line("本次出口，不代表 Codex；关闭窗口即清除。")
        check=button("开始检测…",#selector(request))
        reveal=button("显示",#selector(toggle));copyButton=button("复制…",#selector(copyAddress))
        stack.addArrangedSubview(NSStackView(views:[check!,reveal!,copyButton!,button("来源说明",#selector(source)),button("支持地区",#selector(regions))]))
        address=line("",15);detail=line("")
        let note=line("未匹配 ≠ 不存在；低风险分 ≠ 安全。",12)
        note.toolTip=IPCheckDisplay.riskExplanation
        let scroll=NSScrollView(frame:p.contentView!.bounds)
        scroll.hasVerticalScroller=true;scroll.drawsBackground=false;scroll.autoresizingMask=[.width,.height]
        let doc=FlippedDocument()
        scroll.documentView=doc;doc.addSubview(stack);stack.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo:doc.topAnchor,constant:20),stack.leadingAnchor.constraint(equalTo:doc.leadingAnchor,constant:18)])
        p.contentView?.addSubview(scroll)
        panel=p;render();p.center()
        #if REMIMATE_DEMO
        if demoBundle {return}
        #endif
        UtilityWindowPresentation.show(p)
    }
    private final class FlippedDocument:NSView {override var isFlipped:Bool{true}}
    private func shortMatch(_ value:Bool?)->String {IPCheckDisplay.match(value).replacingOccurrences(of:"（不代表不存在）",with:"")}
    private func render(_ error:String="暂时无法检测，请稍后手动重试。"){
        let r=state.result
        check?.isEnabled=state.phase != .checking
        reveal?.isEnabled=r != nil;copyButton?.isEnabled=r != nil
        reveal?.title=state.isRevealed ? "隐藏":"显示"
        address?.stringValue=state.displayAddress ?? "出口地址尚未获取"
        address?.setAccessibilityLabel(address?.stringValue ?? "")
        if let r {
            let area=[r.country,r.region,r.city].map{$0 ?? "未知"}.joined(separator:" / ")
            detail?.stringValue=[
                "查询时间　"+r.checkedAt.formatted(),
                "地区　"+area,"ASN　"+(r.asn.map{"AS"+String($0)} ?? "未知"),
                "运营商　"+(r.isp ?? "未知"),"组织　"+(r.organization ?? "未知"),
                "网络类型　"+IPCheckDisplay.network(r.networkType),
                "VPN　"+shortMatch(r.vpn),
                "代理　"+shortMatch(r.proxy),
                "Tor　"+shortMatch(r.tor),
                "移动网络　"+shortMatch(r.mobile),
                "数据中心　"+shortMatch(r.datacenter),
                "IPQuery 风险指标（越高风险越高）　"+IPCheckDisplay.risk(r.riskScore),
                "机器人 / 滥用记录　"+IPCheckDisplay.unsupported
            ].joined(separator:"\n")
        } else {detail?.stringValue=state.phase == .checking ? "正在查询…":state.phase == .failed ? error:"尚未发起网络请求。"}
        if let stack=detail?.superview as? NSStackView {stack.superview?.setFrameSize(NSSize(width:450,height:stack.fittingSize.height+40))}
    }
    private func confirm(_ title:String,_ message:String)->Bool {
        let dialog=NSAlert();dialog.messageText=title;dialog.informativeText=message
        dialog.addButton(withTitle:"取消");dialog.addButton(withTitle:"确认")
        return dialog.runModal() == .alertSecondButtonReturn
    }
    @objc private func request(){
        let original=panel
        let consent:Bool
        #if REMIMATE_DEMO
        if demoBundle {
            guard state.isOpen,let fixtureConsent,fixtureFetch != nil else{return}
            consent=fixtureConsent()
        } else {
            guard enabled else{return}
            consent=confirm("向 IPQuery 发起一次检测？","服务端可见本次 HTTPS 请求的出口 IP，留存情况未知。不发送账户或用量，不保存历史。结果不代表 Codex 的真实网络出口。")
        }
        #else
        guard enabled else{return}
        consent=confirm("向 IPQuery 发起一次检测？","服务端可见本次 HTTPS 请求的出口 IP，留存情况未知。不发送账户或用量，不保存历史。结果不代表 Codex 的真实网络出口。")
        #endif
        guard consent,original===panel,state.isOpen,let ticket=state.begin(userConfirmed:consent) else{return}
        render()
        #if REMIMATE_DEMO
        if demoBundle {
            // Use the actual button/consent/state entry path, but never make
            // network requests from a demo, regardless of preferences.
            if let result=fixtureFetch?() {_=state.complete(ticket,result:result)}
            else{_=state.fail(ticket)}
            render();return
        }
        #endif
        guard enabled else{return}
        work=Task { [weak self,client] in
            do {
                let r=try await client.check(userConfirmed:true)
                guard let self,self.enabled,self.state.complete(ticket,result:r) else{return}
                self.work=nil;self.render()
            } catch {
                guard let self,self.enabled,self.state.fail(ticket) else{return}
                self.work=nil
                self.render((error as? IPCheckFailure) == .throttled ? "检测过于频繁，请稍后重试。":"检测未完成，暂时无法获取有效数据。")
            }
        }
    }
    @objc private func toggle(){guard enabled else{return};state.toggleReveal();render()}
    @objc private func copyAddress(){
        let original=panel
        guard enabled,let stamp=state.result?.checkedAt,confirm("复制完整 IP？","系统剪贴板和剪贴板历史可能保留此地址。"),
              enabled,original===panel,state.result?.checkedAt==stamp,let text=state.addressForCopy(userConfirmed:true) else{return}
        NSPasteboard.general.clearContents();NSPasteboard.general.setString(text,forType:.string)
    }
    @objc private func source(){
        let alert=NSAlert();alert.messageText="来源说明 · IPQuery"
        alert.informativeText=IPCheckDisplay.riskExplanation+" 未匹配不代表不存在；仅检测本次请求出口，关闭时清除。"
        alert.addButton(withTitle:"关闭");alert.addButton(withTitle:"查看 IPQuery 网站")
        if alert.runModal() == .alertSecondButtonReturn {NSWorkspace.shared.open(IPCheckParser.website)}
    }
    @objc private func regions(){NSWorkspace.shared.open(URL(string:"https://help.openai.com/en/articles/7947663")!)}
    func windowWillClose(_ notification:Notification){
        guard (notification.object as AnyObject?)===panel else{return}
        clear()
    }
    func close(){let old=panel;old?.delegate=nil;clear();old?.close()}
    private func clear(){
        state.close()
        for field in [address,detail]{field?.stringValue="";field?.setAccessibilityLabel("");field?.toolTip=nil}
        detail=nil;address=nil;panel=nil;check=nil;reveal=nil;copyButton=nil
        work?.cancel();work=nil
    }
}

#if REMIMATE_DEMO
extension IPPanelController {
    static func checkDemo(in directory:URL) {
        precondition(demoBundle)
        let result=IPCheckParser.parse(Data(#"{"ip":"192.0.2.3","isp":{"asn":"AS64500","isp":"Example"},"risk":{"risk_score":0,"is_proxy":false}}"#.utf8))!
        let manual=IPPanelController()
        var accepted=false,consents=0,requests=0
        manual.fixtureConsent={consents+=1;return accepted}
        manual.fixtureFetch={requests+=1;return result}
        manual.show(style:.blossom)
        precondition(consents==0 && requests==0 && manual.state.phase == .idle)
        manual.check?.performClick(nil)
        precondition(consents==1 && requests==0 && manual.state.phase == .idle)
        accepted=true;manual.check?.performClick(nil)
        precondition(consents==2 && requests==1 && manual.state.result?.address==result.address)
        manual.show(style:.lunar)
        precondition(consents==2 && requests==1 && manual.state.result?.address==result.address)
        manual.close()
        precondition(!manual.state.isOpen && manual.state.result==nil && manual.work==nil)
        manual.show(style:.blossom)
        precondition(requests==1 && manual.state.phase == .idle && manual.state.result==nil)
        manual.close()
        for style in BubbleStyle.allCases {
            let ui=IPPanelController()
            ui.show(style:style)
            let state=ui.state
            precondition(!ui.enabled && state.phase == .idle && ui.work==nil && ui.reveal?.isEnabled==false)
            precondition(state.begin(userConfirmed:false)==nil)
            let ticket=state.begin(userConfirmed:true)!
            ui.render()
            precondition(ui.check?.isEnabled==false && state.complete(ticket,result:result))
            ui.render()
            let original=ui.panel
            ui.show(style:style)
            precondition(ui.panel===original && ui.panel?.hidesOnDeactivate==false && ui.panel?.level == .floating && state.result != nil)
            precondition(ui.panel?.styleMask.contains(.miniaturizable)==true)
            let shownStyle:BubbleStyle=style == .lunar ? .blossom:.lunar
            ui.show(style:shownStyle)
            precondition(ui.panel===original && ui.detail?.textColor==shownStyle.ink && state.result != nil)
            ui.show(style:style)
            precondition(ui.detail!.stringValue.contains("IPQuery 风险指标") && ui.detail!.stringValue.contains("未提供") && ui.detail!.stringValue.contains("未匹配") && !ui.detail!.stringValue.contains("不代表不存在"))
            precondition(ui.detail!.stringValue.contains("0 / 100") && ui.detail!.stringValue.contains("未知"))
            precondition(ui.address!.stringValue==result.maskedAddress && ui.copyButton!.isEnabled)
            renderDemoPanel(ui.panel!,style,directory.appendingPathComponent("ip-\(style.rawValue).png"))
            state.toggleReveal();ui.render()
            precondition(ui.address!.stringValue==result.address && state.addressForCopy(userConfirmed:false)==nil)
            ui.show(style:style)
            precondition(ui.panel===original && ui.address!.stringValue==result.address && state.isRevealed)
            state.toggleReveal();ui.render()
            precondition(ui.address!.stringValue==result.maskedAddress)
            let late=state.begin(userConfirmed:true)!
            let pending=Task<Void,Never> { @MainActor in }
            ui.work=pending
            let field=ui.address!
            ui.close()
            precondition(pending.isCancelled && !state.isOpen && field.stringValue.isEmpty && ui.panel==nil)
            precondition(!state.complete(late,result:result) && state.result==nil)
        }
        print("PASS demo IP panels: five themes, no provider, masked/revealed, copy gate, cancellation and late result")
    }
}
#endif
