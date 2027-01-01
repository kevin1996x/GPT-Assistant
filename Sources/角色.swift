import AppKit

// This selection belongs to the local helper. Never infer it from cloud migrations.
enum PetProfile:String, CaseIterable {
    case remielle, a, seat, b2, unavailable
    static let allCases:[PetProfile] = [.remielle,.a,.b2,.seat]
    static let key="matchedPet"
    static func read(_ prefs:UserDefaults)->PetProfile {
        guard prefs.object(forKey:key) != nil else{return .remielle}
        return prefs.string(forKey:key).flatMap(Self.init(rawValue:)) ?? .unavailable
    }
    var label:String {
        switch self{
        case .unavailable:return "请重新匹配桌宠"
        case .remielle:return "小蕾米"
        case .a:return "小白 A · 轻盈立绘"
        case .seat:return "小白 C·托腮坐姿"
        case .b2:return "小白 B · 浅雾紫站姿"
        }
    }
    func asset(_ file:String,base:URL?=Bundle.main.resourceURL)->URL? {
        guard self != .unavailable else{return nil}
        return base?.appendingPathComponent(rawValue).appendingPathComponent(file)
    }
    func theme(_ mode:AppearanceMode,for appearance:NSAppearance)->BubbleStyle {
        let original=mode.style(for:appearance)
        if self == .remielle {return original}
        return original == .lunar ? .violet:.pearl
    }
}
