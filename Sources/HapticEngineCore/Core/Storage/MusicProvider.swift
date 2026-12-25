import Foundation
/// Stable metadata-origin identifiers retained for decoding and existing local recording keys.
enum MusicProvider: String, Codable, CaseIterable, Identifiable {
    case netease, qq, kugou, qishui, bodian
    var id: String { rawValue }
    var name: String {
        switch self {
        case .netease: return "网易云音乐"
        case .qq: return "QQ 音乐"
        case .kugou: return "酷狗音乐"
        case .qishui: return "汽水音乐"
        case .bodian: return "波点音乐"
        }
    }
}
