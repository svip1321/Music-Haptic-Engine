import Foundation

enum RecordingISRC {
    /// Only normalize a supplied code. Never infer it from a title, duration
    /// or catalog ID: those do not guarantee the same recording.
    static func validated(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count <= 32 else { return nil }
        let code = raw.uppercased().filter { $0 != "-" && !$0.isWhitespace }
        guard code.range(of: #"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#, options: .regularExpression) != nil
        else { return nil }
        return code
    }
}
