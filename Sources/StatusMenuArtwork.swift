import AppKit
import CoreGraphics

enum StatusMenuArtwork {
    /// Preserve the existing art's exact alpha silhouette, discard RGB, and
    /// let AppKit tint the template white or dark for the actual menu bar.
    /// Never mutate the original quota card image.
    static func template(_ source:NSImage?)->NSImage? {
        let pointSize=NSSize(width:18,height:18)
        if let source,let cg=source.cgImage(forProposedRect:nil,context:nil,hints:nil),
           cg.width>0,cg.height>0,cg.width<=512,cg.height<=512,
           let ctx=CGContext(data:nil,width:cg.width,height:cg.height,bitsPerComponent:8,bytesPerRow:cg.width*4,
                             space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) {
            let rect=CGRect(x:0,y:0,width:cg.width,height:cg.height)
            ctx.setFillColor(red:0,green:0,blue:0,alpha:1);ctx.fill(rect)
            ctx.setBlendMode(.destinationIn);ctx.draw(cg,in:rect)
            if let mask=ctx.makeImage(){
                let result=NSImage(cgImage:mask,size:pointSize)
                result.isTemplate=true
                return result
            }
        }
        let fallback=NSImage(systemSymbolName:"sparkle",accessibilityDescription:"RemiMate")
        fallback?.size=pointSize;fallback?.isTemplate=true
        return fallback
    }
}
