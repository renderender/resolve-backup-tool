import Foundation

func formatBytes(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}


func duration(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds < 86_400 * 365 else { return L("over 1 year", "über 1 Jahr") }
    let shown = Int(max(0, seconds).rounded(.up))
    if shown >= 3_600 { return L("\(shown / 3_600) hr \((shown % 3_600) / 60) min", "\(shown / 3_600) Std. \((shown % 3_600) / 60) Min.") }
    if shown >= 60 { return L("\(shown / 60) min \(shown % 60) sec", "\(shown / 60) Min. \(shown % 60) Sek.") }
    return L("\(shown) sec", "\(shown) Sek.")
}
