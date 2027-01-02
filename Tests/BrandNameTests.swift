import Foundation

@main struct BrandNameTests {
    static func main() throws {
        guard CommandLine.arguments.count==2 else {fatalError("Provide development test bundle")}
        let url=URL(fileURLWithPath:CommandLine.arguments[1]).standardizedFileURL
        // Inspect plain plist bytes before asking any LaunchServices/Foundation
        // display-name API. A production-ID development copy must never be
        // discovered/registered by local UI tests or pollute installed TCC.
        let data=try Data(contentsOf:url.appendingPathComponent("Contents/Info.plist"))
        guard let raw=try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
              raw["CFBundleIdentifier"] as? String=="local.gptassistant.demo",
              raw["GPTAssistantDemo"] as? Bool==true else {
            fputs("Brand UI check refused non-demo bundle before invoking display-name APIs.\n",stderr);exit(2)
        }
        let bundle=Bundle(url:url)!
        precondition(url.lastPathComponent=="RemielleUsage.app","physical upgrade path changed")
        precondition(raw["CFBundleDisplayName"] as? String=="RemielleUsage","Finder raw name must match basename")
        precondition(raw["CFBundleName"] as? String=="RemielleUsage")
        precondition(raw["CFBundleExecutable"] as? String=="RemielleUsage")
        precondition(bundle.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String=="RemiMate")
        precondition(bundle.object(forInfoDictionaryKey:"CFBundleName") as? String=="RemiMate")
        let display=FileManager.default.displayName(atPath:url.path)
        let resource=try url.resourceValues(forKeys:[.localizedNameKey]).localizedName
        precondition(display=="RemiMate","Finder display name: \(display)")
        precondition(resource=="RemiMate","LaunchServices URL display name: \(resource ?? "nil")")
        precondition(bundle.bundleIdentifier=="local.gptassistant.demo")
        print("PASS RemiMate localized Finder and URL display names; unchanged physical app/executable and identifier")
    }
}
