import AppKit
import Foundation
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("CordLinkIcon-"+UUID().uuidString+".iconset")
try FileManager.default.createDirectory(at:scratch,withIntermediateDirectories:true)
defer {try? FileManager.default.removeItem(at:scratch)}
// AppKit draws a restrained glass-like silver tile crossed by a black cable.
func render(_ side:Int)->Data {
    let n=CGFloat(side), im=NSImage(size:NSSize(width:n,height:n))
    im.lockFocus()
    NSColor.clear.setFill();NSBezierPath(rect:NSRect(x:0,y:0,width:n,height:n)).fill()
    let r=NSRect(x:n*0.09,y:n*0.09,width:n*0.82,height:n*0.82)
    let bg=NSBezierPath(roundedRect:r,xRadius:n*0.19,yRadius:n*0.19)
    NSGradient(starting:.white,ending:NSColor(white:0.74,alpha:1))!.draw(in:bg,angle:270)
    NSColor(white:1,alpha:0.75).setStroke();bg.lineWidth=max(1,n*0.012);bg.stroke()
    NSColor(white:0.14,alpha:1).setStroke()
    let cable=NSBezierPath();cable.move(to:NSPoint(x:n*0.30,y:n*0.62))
    cable.curve(to:NSPoint(x:n*0.69,y:n*0.37),controlPoint1:NSPoint(x:n*0.32,y:n*0.29),controlPoint2:NSPoint(x:n*0.65,y:n*0.73))
    cable.lineWidth=n*0.065;cable.lineCapStyle = .round;cable.stroke()
    NSColor(white:0.12,alpha:1).setFill()
    NSBezierPath(roundedRect:NSRect(x:n*0.245,y:n*0.62,width:n*0.11,height:n*0.15),xRadius:n*0.023,yRadius:n*0.023).fill()
    NSBezierPath(roundedRect:NSRect(x:n*0.635,y:n*0.24,width:n*0.11,height:n*0.16),xRadius:n*0.023,yRadius:n*0.023).fill()
    im.unlockFocus()
    return NSBitmapImageRep(data:im.tiffRepresentation!)!.representation(using:.png,properties:[:])!
}
for size in [16,32,128,256,512] {
    try render(size).write(to:scratch.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(size*2).write(to:scratch.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/bin/iconutil");p.arguments=["-c","icns",scratch.path,"-o",output.path];try p.run();p.waitUntilExit()
if p.terminationStatus != 0 {exit(p.terminationStatus)}
