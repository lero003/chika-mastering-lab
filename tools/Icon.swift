import AppKit
let output=URL(filePath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
func color(_ hex:Int) -> NSColor {
    NSColor(srgbRed:CGFloat(hex>>16)/255,green:CGFloat((hex>>8)&255)/255,blue:CGFloat(hex&255)/255,alpha:1)
}
for size in [16,32,128,256,512] {
    for scale in 1...2 {
        let pixels=size*scale
        let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:pixels,pixelsHigh:pixels,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let ctx=NSGraphicsContext(bitmapImageRep:rep)!
        NSGraphicsContext.current=ctx
        ctx.cgContext.scaleBy(x:CGFloat(pixels)/1024,y:CGFloat(pixels)/1024)
        let tile=NSBezierPath(roundedRect:NSRect(x:98,y:98,width:828,height:828),xRadius:188,yRadius:188)
        NSGraphicsContext.saveGraphicsState()
        let shadow=NSShadow()
        shadow.shadowBlurRadius=26
        shadow.shadowOffset=NSSize(width:0,height:-12)
        shadow.shadowColor=NSColor.black.withAlphaComponent(0.32)
        shadow.set()
        color(0x111622).setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting:color(0x0f1220),ending:color(0x293747))!.draw(in:tile,angle:75)
        tile.lineWidth=5
        color(0x425361).setStroke()
        tile.stroke()
        let bars=NSBezierPath()
        for (i,height) in [126,288,458,228,372,538,286,170,90].enumerated() {
            let x=512+(i-4)*74
            bars.appendRoundedRect(NSRect(x:x-24,y:512-height/2,width:48,height:height),xRadius:24,yRadius:24)
        }
        NSGradient(colors:[color(0x97f4ca),color(0x45e0b6),color(0x72caff)])!.draw(in:bars,angle:20)
        ctx.flushGraphics()
        let filename="icon_\(size)x\(size)"+(scale==2 ? "@2x" : "")+".png"
        try rep.representation(using:.png,properties:[:])!.write(to:output.appending(path:filename))
        NSGraphicsContext.current=nil
    }
}
