import AppKit
import CoreGraphics
@main struct StatusMenuArtworkTests {
    static func main() {
        guard CommandLine.arguments.count==2 else{fatalError("Pass a PNG fixture")}
        let source=NSImage(contentsOfFile:CommandLine.arguments[1])!
        let originalSize=source.size,originalTemplate=source.isTemplate
        let original=NSBitmapImageRep(cgImage:source.cgImage(forProposedRect:nil,context:nil,hints:nil)!)
        let converted=StatusMenuArtwork.template(source)!
        precondition(converted.isTemplate && converted.size==NSSize(width:18,height:18))
        precondition(source.size==originalSize && source.isTemplate==originalTemplate,"quota art unchanged")
        let result=NSBitmapImageRep(cgImage:converted.cgImage(forProposedRect:nil,context:nil,hints:nil)!)
        precondition(result.pixelsWide==original.pixelsWide && result.pixelsHigh==original.pixelsHigh)
        var clear=0,covered=0,nonBlackOriginal=0
        for y in 0..<original.pixelsHigh {
            for x in 0..<original.pixelsWide {
                let a=original.colorAt(x:x,y:y)!.usingColorSpace(.deviceRGB)!
                let b=result.colorAt(x:x,y:y)!.usingColorSpace(.deviceRGB)!
                precondition(abs(a.alphaComponent-b.alphaComponent)<0.012,"silhouette alpha changed")
                if a.alphaComponent>0.02 {
                    covered+=1
                    if max(a.redComponent,a.greenComponent,a.blueComponent)>0.05 {nonBlackOriginal+=1}
                    precondition(max(b.redComponent,b.greenComponent,b.blueComponent)<0.012,"RGB must be discarded for AppKit template")
                } else {clear+=1}
            }
        }
        precondition(clear>0 && covered>0 && nonBlackOriginal>0,"fixture must be actual colored transparent logo")
        precondition(StatusMenuArtwork.template(nil)?.isTemplate==true,"safe fallback is monochrome too")
        print("PASS status artwork alpha silhouette preserved, nonblack RGB removed, 18pt native template, original quota image unchanged")
    }
}
