import SwiftUI

struct ResolveColorMark: View {
    var body: some View {
        ZStack {
            Circle().fill(.blue).frame(width: 10, height: 10).offset(y: -6)
            Circle().fill(.red).frame(width: 10, height: 10).offset(x: -6, y: 4)
            Circle().fill(.green).frame(width: 10, height: 10).offset(x: 6, y: 4)
        }
        .frame(width: 25, height: 23)
        .accessibilityHidden(true)
    }
}

struct DiskBackupMark: View {
    let size: CGFloat
    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "DiskBackup", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: "externaldrive.fill.badge.checkmark").font(.system(size: size * 0.6))
                    .foregroundStyle(Color.teal)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
