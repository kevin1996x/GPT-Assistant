import Foundation
import CoreGraphics
import AppKit

/// A short bottom Dock reserves the entire width of visibleFrame. Permit the
/// real free part of that strip, but never assume an unknown hit is free.
enum IndependentDockPlacement {
    static func origin(desired:CGPoint,size:CGSize,screen:CGRect,visible:CGRect,
                       dockAt:(CGPoint)->Bool?)->CGPoint {
        let x=max(visible.minX,min(desired.x,visible.maxX-size.width))
        let y=max(screen.minY,min(desired.y,max(screen.minY,visible.maxY-size.height)))
        let safeY=max(visible.minY,y)
        guard screen.minY<visible.minY,y<visible.minY,size.width>0,size.height>0 else {
            return CGPoint(x:x,y:safeY)
        }
        let strip=CGRect(x:screen.minX,y:screen.minY,width:screen.width,height:visible.minY-screen.minY)
        let footprint=CGRect(origin:CGPoint(x:x,y:y),size:size).insetBy(dx:-4,dy:-2).intersection(strip)
        guard !footprint.isNull,!footprint.isEmpty else{return CGPoint(x:x,y:safeY)}
        // The background of a visible Dock is hit-testable, including gaps
        // between its icons. Check a bounded grid across the pet footprint.
        func points(_ low:CGFloat,_ high:CGFloat,step:CGFloat)->[CGFloat] {
            let a=low+min(0.5,(high-low)/2),b=high-min(0.5,(high-low)/2)
            let n=max(1,Int(ceil((b-a)/step)))
            return (0...n).map{a+(b-a)*CGFloat($0)/CGFloat(n)}
        }
        for py in points(footprint.minY,footprint.maxY,step:24) {
            for px in points(footprint.minX,footprint.maxX,step:12) {
                if dockAt(CGPoint(x:px,y:py)) != false {return CGPoint(x:x,y:safeY)}
            }
        }
        return CGPoint(x:x,y:y)
    }
}

/// Read only window hit geometry, never pixels. Cache layer lookups within one
/// drag decision, and fail closed if WindowServer cannot verify a hit.
@MainActor struct DockGeometryProbe {
    private var layers=[Int:Int]()
    private let dockLayer=Int(CGWindowLevelForKey(.dockWindow))
    mutating func hit(_ point:NSPoint)->Bool? {
        var below=0
        for _ in 0..<12 {
            let number=NSWindow.windowNumber(at:point,belowWindowWithWindowNumber:below)
            guard number>0,number != below else{return nil}
            let layer:Int
            if let cached=layers[number] {layer=cached}
            else {
                let info=CGWindowListCopyWindowInfo(.optionIncludingWindow,CGWindowID(number)) as? [[String:Any]]
                guard let value=info?.first?[kCGWindowLayer as String] as? Int else{return nil}
                layers[number]=value;layer=value
            }
            if layer==dockLayer {return true}
            if layer<dockLayer {return false}
            below=number
        }
        return nil
    }
}
