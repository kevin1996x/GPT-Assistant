import AppKit

@main struct AlphaTests {
    static func main(){
        let width=HeadArea.width,height=HeadArea.height,stride=width*4+16
        let crop=HeadArea.crop(CGSize(width:1138,height:2145))
        precondition(crop.midX==736 && crop.maxY<=1035)
        var pixels=Array(repeating:UInt8(0),count:stride*height)
        func fill(_ x:Int,_ y:Int,_ w:Int,_ h:Int,_ alpha:UInt8){
            for yy in y..<y+h {for xx in x..<x+w {
                pixels[yy*stride+xx*4+3]=alpha
            }}
        }
        func visible()->Bool? {
            pixels.withUnsafeBytes{ HeadArea.check($0.baseAddress!,width:width,height:height,stride:stride) }
        }
        precondition(visible()==false)
        fill(10,30,235,56,8)
        precondition(visible()==false)
        fill(width/2, height-9,13,9,255)
        precondition(visible()==false)
        fill(20,56,198,57,50)
        precondition(visible()==true)
        fill(0,0,width,height,0)
        precondition(visible()==false)
        fill(width-130,66,105,26,237)
        precondition(visible()==true)
        fill(0,0,width,height,0)
        for offset in 0..<7{fill(40+offset*12,88,6,10,220)}
        precondition(visible()==true)
        fill(0,0,width,height,255)
        precondition(visible()==nil)
        print("PASS empty area, shadow, small effects, translucent message, disappearance, edge, glyphs, opaque fallback")
    }
}
