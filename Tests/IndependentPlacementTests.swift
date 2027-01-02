import Foundation
@main struct IndependentPlacementTests {
    static func main() {
        let screen=CGRect(x:0,y:40,width:1512,height:900)
        let pet=CGRect(x:1364,y:48,width:132,height:143)
        func place(_ pet:CGRect,_ screen:CGRect,_ obstacles:[CGRect]=[])->Placement? {
            Placement.independent(pet:pet,visible:screen,auxiliary:obstacles)
        }
        let result=place(pet,screen)!
        precondition(result.side==0 && !result.below && result.frame.minY>=pet.maxY,
                     "independent pet must prefer above when there is ample space")
        precondition(screen.insetBy(dx:7,dy:7).contains(result.frame) && !result.frame.intersects(pet))
        let elsewhere=CGRect(x:10,y:450,width:450,height:300)
        precondition(place(pet,screen,[elsewhere])==result,"unrelated modal must not side-jump")
        let overlapping=result.frame.insetBy(dx:10,dy:10)
        let fallback=place(pet,screen,[overlapping])!
        precondition(fallback.side != 0 && !fallback.frame.intersects(pet) && !fallback.frame.intersects(overlapping),
                     "only actual overlap triggers safe fallback")
        precondition(place(pet,screen,[])==result,"closing actual overlap returns above")
        let poseNearTop=CGRect(x:700,y:780,width:132,height:143)
        let nearTop=place(poseNearTop,screen)!
        precondition(nearTop.side != 0 && screen.contains(nearTop.frame) && !nearTop.frame.intersects(poseNearTop))
        let narrow=CGRect(x:0,y:0,width:320,height:630),narrowPet=CGRect(x:94,y:467,width:132,height:143)
        let below=place(narrowPet,narrow)!
        precondition(below.below && below.side==0 && below.frame.maxY<=narrowPet.minY,"below if top and both sides are unavailable")
        let tiny=CGRect(x:0,y:0,width:220,height:270)
        precondition(place(CGRect(x:40,y:60,width:132,height:143),tiny)==nil,"do not display offscreen or overlap pet")
        let other=screen.offsetBy(dx:-1512,dy:200),otherPet=pet.offsetBy(dx:-1512,dy:200)
        let otherResult=place(otherPet,other)!
        precondition(otherResult.frame==result.frame.offsetBy(dx:-1512,dy:200),"offset secondary screen")
        for x in stride(from:0,through:1380,by:30) {
            for y in stride(from:48,through:792,by:24) {
                let p=CGRect(x:x,y:y,width:132,height:143)
                if let layout=place(p,screen) {
                    precondition(!layout.frame.intersects(p) && screen.insetBy(dx:7,dy:7).contains(layout.frame))
                    if p.maxY+4+height<=screen.maxY-7 {
                        precondition(!layout.below && layout.side==0 && layout.frame.minY>p.maxY)
                    }
                }
            }
        }
        print("PASS independent head-first, unrelated vs intersecting modal, top/side/below, tiny and secondary screens (1504 positions)")
    }
}
