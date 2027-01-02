import Foundation
@main struct IPPanelStateTests {
    static func main() {
        let panel = IPCheckPanelState()
        let fixture = IPCheckParser.parse(Data(#"{"ip":"192.0.2.3"}"#.utf8))!
        precondition(!panel.isOpen && panel.result == nil && panel.begin(userConfirmed: true) == nil)
        panel.open()
        precondition(panel.isOpen && panel.phase == .idle && panel.begin(userConfirmed: false) == nil)
        let first = panel.begin(userConfirmed: true)!
        precondition(panel.phase == .checking && panel.begin(userConfirmed: true) == nil)
        precondition(panel.complete(first,result:fixture) && panel.phase == .ready)
        precondition(panel.displayAddress == "•••• (IPv4)" && panel.addressForCopy(userConfirmed:false) == nil)
        panel.toggleReveal()
        precondition(panel.displayAddress == fixture.address && panel.addressForCopy(userConfirmed:true) == fixture.address)
        let next = panel.begin(userConfirmed:true)!
        precondition(panel.displayAddress == nil && panel.result == nil && !panel.isRevealed)
        precondition(!panel.complete(first,result:fixture))
        panel.close()
        precondition(!panel.isOpen && panel.result == nil && !panel.complete(next,result:fixture))
        panel.open()
        let third = panel.begin(userConfirmed:true)!
        precondition(!panel.fail(next))
        precondition(panel.fail(third) && panel.phase == .failed && panel.addressForCopy(userConfirmed:true) == nil)
        panel.close()
        panel.open()
        let fourth = panel.begin(userConfirmed:true)!
        precondition(panel.complete(fourth,result:fixture))
        panel.close()
        precondition(panel.result == nil && panel.displayAddress == nil && panel.addressForCopy(userConfirmed:true) == nil)
        for value in ["0.0.0.0","0.1.2.3","10.1.2.3","100.64.0.1","100.127.255.255","127.0.0.1","169.254.3.4","172.16.0.1","172.31.255.255","192.168.0.1","192.0.0.1","192.0.2.3","192.88.99.1","198.18.0.1","198.19.255.255","198.51.100.3","203.0.113.5","224.0.0.1","255.255.255.255","::","::1","::ffff:8.8.8.8","fe80::1","fc00::1","fd00::1","ff02::1","2001:db8::1","2001::1","2002::1","3fff::1","foo"] {
            precondition(!IPPublicAddress.isPublic(value))
        }
        for value in ["1.1.1.1","8.8.8.8","100.63.255.255","100.128.0.0","172.15.0.1","172.32.0.1","2001:4860:4860::8888","2606:4700:4700::1111"] {
            precondition(IPPublicAddress.isPublic(value))
        }
        precondition(IPCheckDisplay.network(nil)=="未知（未分类）")
        precondition(IPCheckDisplay.network("datacenter")=="数据中心")
        precondition(IPCheckDisplay.network("mobile")=="移动网络")
        precondition(IPCheckDisplay.network("mobile_datacenter")=="移动网络 / 数据中心（来源同时匹配）")
        precondition(IPCheckDisplay.network("residential") == "未知（未分类）")
        precondition(IPCheckDisplay.match(false)=="未匹配（不代表不存在）" && IPCheckDisplay.match(nil)=="未知")
        precondition(IPCheckDisplay.risk(0)=="0 / 100" && IPCheckDisplay.risk(100)=="100 / 100" && IPCheckDisplay.risk(nil)=="未知")
        precondition(IPCheckDisplay.unsupported=="未提供")
        precondition(IPCheckDisplay.riskExplanation.contains("越高") && IPCheckDisplay.riskExplanation.contains("可信度"))
        print("IP public-address synthetic classification passed")
        print("IP panel synthetic lifecycle passed")
    }
}
