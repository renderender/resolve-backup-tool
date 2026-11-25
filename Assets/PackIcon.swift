import Foundation

let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let entries = [
    ("icp4", "16x16"), ("icp5", "32x32"), ("ic07", "128x128"),
    ("ic08", "256x256"), ("ic09", "512x512"), ("ic11", "16x16@2x"),
    ("ic12", "32x32@2x"), ("ic13", "128x128@2x"), ("ic14", "256x256@2x"),
    ("ic10", "512x512@2x")
]

func header(_ type: String, length: Int) -> Data {
    var bytes = Data(type.utf8)
    var size = UInt32(length).bigEndian
    withUnsafeBytes(of: &size) { bytes.append(contentsOf: $0) }
    return bytes
}

var chunks = Data()
for (type, size) in entries {
    let png = try Data(contentsOf: iconset.appendingPathComponent("icon_" + size + ".png"))
    chunks.append(header(type, length: png.count + 8))
    chunks.append(png)
}
var icon = header("icns", length: chunks.count + 8)
icon.append(chunks)
try icon.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
