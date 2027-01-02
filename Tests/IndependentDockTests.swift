import Foundation
import CoreGraphics
@main struct IndependentDockTests {
    static func main(){
        let screen=CGRect(x:0,y:0,width:1736,height:1133)
        let visible=CGRect(x:0,y:95,width:1736,height:993)
        let size=CGSize(width:132,height:143)
        let dock=CGRect(x:480,y:0,width:776,height:95)
        func place(_ p:CGPoint,_ hit:(CGPoint)->Bool?)->CGPoint {
            IndependentDockPlacement.origin(desired:p,size:size,screen:screen,visible:visible,dockAt:hit)
        }
        let right=CGPoint(x:1580,y:0),left=CGPoint(x:0,y:0)
        precondition(place(right,{dock.contains($0)})==right,"right of short Dock can reach actual bottom")
        precondition(place(left,{dock.contains($0)})==left,"left of short Dock can reach actual bottom")
        precondition(place(CGPoint(x:810,y:0),{dock.contains($0)}).y==95,"never overlap actual Dock")
        precondition(place(CGPoint(x:350,y:0),{dock.contains($0)}).y==95,"edge overlap cannot slip through")
        precondition(place(right,{_ in nil}).y==95,"unknown geometry stays conservative")
        precondition(place(right,{_ in true}).y==95,"full-width Dock stays above")
        var queried=0
        precondition(place(CGPoint(x:1580,y:300),{_ in queried+=1;return true}).y==300 && queried==0,"no Dock probe above reserved strip")
        let outside=IndependentDockPlacement.origin(desired:CGPoint(x:3000,y:-100),size:size,screen:screen,visible:visible,dockAt:{!dock.isEmpty && dock.contains($0)})
        precondition(outside.x==1604 && outside.y==0)
        let side=CGRect(x:95,y:0,width:1641,height:1088)
        let sidePlace=IndependentDockPlacement.origin(desired:left,size:size,screen:screen,visible:side,dockAt:{_ in fatalError("no bottom strip")})
        precondition(sidePlace.x==95 && sidePlace.y==0,"left Dock reservation retained")
        let auto=CGRect(x:0,y:0,width:1736,height:1088)
        precondition(IndependentDockPlacement.origin(desired:right,size:size,screen:screen,visible:auto,dockAt:{_ in fatalError("no bottom strip")})==right)
        let offset=CGPoint(x:-1736,y:240)
        let second=IndependentDockPlacement.origin(desired:CGPoint(x:right.x+offset.x,y:offset.y),size:size,
            screen:screen.offsetBy(dx:offset.x,dy:offset.y),visible:visible.offsetBy(dx:offset.x,dy:offset.y),
            dockAt:{dock.offsetBy(dx:offset.x,dy:offset.y).contains($0)})
        precondition(second==CGPoint(x:right.x+offset.x,y:offset.y))
        print("PASS bottom Dock free space left/right, real/edge overlap, unknown, full-width, automatic/side Dock, other display and bounds")
    }
}
