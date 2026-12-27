import AppKit

let directory = URL(filePath:CommandLine.arguments[1], directoryHint:.isDirectory)
let sizes:[(Int, Int)] = [(16,16),(16,32),(32,32),(32,64),(128,128),(128,256),(256,256),(256,512),(512,512),(512,1024)]

for (pointSize, pixels) in sizes {
    let name = "icon_\(pointSize)x\(pointSize)" + (pixels == pointSize * 2 ? "@2x" : "") + ".png"
    let url = directory.appending(path:name)
    guard let data = try? Data(contentsOf:url), let rep = NSBitmapImageRep(data:data) else {
        preconditionFailure("missing icon \(name)")
    }
    precondition(rep.pixelsWide == pixels && rep.pixelsHigh == pixels,"wrong size for \(name)")
    var opaquePixels = 0
    var mintPixels = 0
    for y in 0..<pixels {
        for x in 0..<pixels {
            guard let color = rep.colorAt(x:x, y:y)?.usingColorSpace(.sRGB) else {
                preconditionFailure("unreadable pixel in \(name)")
            }
            if x == 0 || y == 0 || x == pixels - 1 || y == pixels - 1 {
                precondition(color.alphaComponent == 0,"non-transparent border pixel in \(name) at \(x),\(y)")
            }
            if color.alphaComponent > 0.8 {
                opaquePixels += 1
                if color.greenComponent > color.redComponent + 0.12 && color.greenComponent > 0.5 {
                    mintPixels += 1
                }
            }
        }
    }
    precondition(opaquePixels > pixels * pixels / 4,"icon \(name) lost its navy tile")
    precondition(mintPixels > pixels * pixels / 20,"icon \(name) lost the mint C and waveform")
}
print("PASS icon 1x/2x dimensions, transparent outer border, navy tile and mint mark")
