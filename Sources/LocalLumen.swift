import AppKit
import ImageIO
import UniformTypeIdentifiers

enum LocalLumen {
    static func image()->NSImage? {
        // Do not let preview, downloaded demo, host probes or explicit private
        // bundles inherit a real user's artwork.
        let home=FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        guard Bundle.main.bundleURL.resolvingSymlinksInPath().path == home.appendingPathComponent("Applications/RemielleUsage.app").path,
              (Bundle.main.object(forInfoDictionaryKey:"GPTAssistantDemo") as? Bool)==false,
              (Bundle.main.object(forInfoDictionaryKey:"GPTAssistantPrivateLumen") as? Bool) != true,
              !CommandLine.arguments.contains("--test"),!CommandLine.arguments.contains("--check-host") else{return nil}
        return load(home:home)
    }
    static func load(home:URL)->NSImage? {
        let file=home.appendingPathComponent("Library/Application Support/GPT Assistant/Local Artwork/lumen.png").standardizedFileURL
        guard file.path==file.resolvingSymlinksInPath().standardizedFileURL.path,
              let attrs=try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              attrs.isRegularFile==true,attrs.isSymbolicLink != true,
              let size=attrs.fileSize,(24...4194304).contains(size),
              let src=CGImageSourceCreateWithURL(file as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              let kind=CGImageSourceGetType(src),kind as String == UTType.png.identifier,
              CGImageSourceGetCount(src)==1,
              let properties=CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any],
              let w=properties[kCGImagePropertyPixelWidth] as? Int,let h=properties[kCGImagePropertyPixelHeight] as? Int,
              (1...512).contains(w),(1...512).contains(h),
              let cg=CGImageSourceCreateImageAtIndex(src,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary) else{return nil}
        return NSImage(cgImage:cg,size:NSSize(width:w,height:h))
    }
}
