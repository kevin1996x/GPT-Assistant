import AppKit
import ScreenCaptureKit
import CoreMedia
import CoreVideo

// The overlay uses top-left coordinates. The calibrated mascot centre is
// (+167, +34) from the centre of the Quick Chat canvas. Stay above all
// 143 pt sprite frames, including the petals. The extra width allows for
// the native activity stack aligning to either edge.
enum HeadArea {
    static let width=424,height=148
    static func crop(_ size:CGSize)->CGRect {
        CGRect(x:floor(size.width/2+167-CGFloat(width)/2),
               y:floor(size.height/2+34-74-CGFloat(height)),
               width:CGFloat(width),height:CGFloat(height))
    }
    // Inspect only alpha. A coherent run of translucent material or a group
    // of opaque glyphs is a message. Ignore faint shadows and small effects.
    // An entirely opaque result has lost its transparency channel.
    static func check(_ base:UnsafeRawPointer,width w:Int,height h:Int,stride:Int)->Bool? {
        guard w==width,h==height,stride>=w*4 else{return nil}
        var solid=0,lines=0,broad=0,glyphRows=0
        for y in 0..<h {
            let row=base.advanced(by:y*stride).assumingMemoryBound(to:UInt8.self)
            var count=0,left=w,right=0,dark=0
            for x in 0..<w {
                let alpha=row[x*4+3]
                if alpha>=250 {solid+=1}
                if alpha>=38 {
                    count+=1;left=min(left,x);right=x
                    if alpha>=140 {dark+=1}
                }
            }
            lines = count>=45 && right-left>=50 ? lines+1:0
            broad=max(broad,lines)
            if dark>=12 && right-left>=55 {glyphRows+=1}
        }
        if solid>w*h*99/100 {return nil}
        return broad>=8 || glyphRows>=6
    }
    static func check(_ sample:CMSampleBuffer)->Bool? {
        guard let attachments=CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]],
           let status=attachments.first?[.status] as? Int,
           status == SCFrameStatus.complete.rawValue || status == SCFrameStatus.started.rawValue else{return nil}
        guard let buffer=sample.imageBuffer,CVPixelBufferGetPixelFormatType(buffer)==kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer,.readOnly)==kCVReturnSuccess else{return nil}
        defer{CVPixelBufferUnlockBaseAddress(buffer,.readOnly)}
        guard let base=CVPixelBufferGetBaseAddress(buffer) else{return nil}
        return check(base,width:CVPixelBufferGetWidth(buffer),height:CVPixelBufferGetHeight(buffer),
                     stride:CVPixelBufferGetBytesPerRow(buffer))
    }
}

// All control and callbacks run on the main queue. No pixel buffer is stored.
// Limit capture at the source to a single verified overlay and a subrectangle.
final class HeadProbe:NSObject,SCStreamOutput,SCStreamDelegate {
    private var stream:SCStream?
    private var generation=0
    private var hasVerifiedAlpha=false
    private var update:((NativeHeadFrame)->Void)?
    private(set) var target:CGWindowID?
    private(set) var targetOwner:pid_t?
    func stop(){
        generation+=1
        let old=stream
        stream=nil;target=nil;targetOwner=nil;update=nil;hasVerifiedAlpha=false
        old?.stopCapture(completionHandler:{_ in})
    }
    func begin(id:CGWindowID,host:String,owner:pid_t,update:@escaping(NativeHeadFrame)->Void) {
        stop()
        guard CGPreflightScreenCaptureAccess() else{update(.sample(nil));return}
        let token=generation
        target=id;targetOwner=owner;self.update=update
        SCShareableContent.getExcludingDesktopWindows(true,onScreenWindowsOnly:true){[weak self] content,_ in
            DispatchQueue.main.async {
                guard let self=self,self.generation==token else{return}
                guard let window=content?.windows.first(where:{$0.windowID==id}),
                      window.owningApplication?.bundleIdentifier==host,
                      window.owningApplication?.processID==owner,
                      window.isOnScreen,window.windowLayer==NSWindow.Level.floating.rawValue,
                      abs(window.frame.width-1138)<2,window.frame.height>1500 else{
                    self.fail();return
                }
                self.start(window)
            }
        }
    }
    private func fail(){
        let callback=update
        stop()
        callback?(.sample(nil))
    }
    private func start(_ window:SCWindow){
        let filter=SCContentFilter(desktopIndependentWindow:window)
        let config=SCStreamConfiguration()
        config.width=HeadArea.width;config.height=HeadArea.height
        config.sourceRect=HeadArea.crop(window.frame.size)
        config.scalesToFit=true;config.preservesAspectRatio=false
        config.showsCursor=false;config.capturesAudio=false
        if #available(macOS 15.0,*) {config.captureMicrophone=false;config.showMouseClicks=false}
        config.shouldBeOpaque=false;config.ignoreShadowsSingleWindow=true
        config.ignoreGlobalClipSingleWindow=true
        config.includeChildWindows=false
        config.pixelFormat=kCVPixelFormatType_32BGRA
        config.queueDepth=3;config.minimumFrameInterval=CMTime(value:1,timescale:8)
        let s=SCStream(filter:filter,configuration:config,delegate:self)
        do {try s.addStreamOutput(self,type:.screen,sampleHandlerQueue:.main)}
        catch {fail();return}
        stream=s
        s.startCapture{[weak self,weak s] error in
            DispatchQueue.main.async {
                guard let s=s else{return}
                guard let self=self,self.stream===s else{
                    if error==nil{s.stopCapture(completionHandler:{_ in})}
                    return
                }
                if error != nil {self.fail()}
            }
        }
    }
    func stream(_ source:SCStream,didStopWithError error:Error){
        DispatchQueue.main.async{[weak self] in
            if self?.stream===source {self?.fail()}
        }
    }
    func stream(_ source:SCStream,didOutputSampleBuffer sampleBuffer:CMSampleBuffer,of type:SCStreamOutputType){
        guard type == .screen,stream===source else{return}
        // SCK's idle status is liveness for unchanged content. Forward it
        // only from this exact active stream; the observation gate requires
        // a continuous, previously verified alpha sample for the same target.
        if let attachments=CMSampleBufferGetSampleAttachmentsArray(sampleBuffer,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]],
           attachments.first?[.status] as? Int == SCFrameStatus.idle.rawValue {
            // New stream cannot borrow previous stream's known alpha.
            guard hasVerifiedAlpha else{return}
            update?(.idle);return
        }
        let occupied=HeadArea.check(sampleBuffer)
        hasVerifiedAlpha=occupied != nil
        update?(.sample(occupied))
    }
}
