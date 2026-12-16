import Foundation
import CoreGraphics
import ImageIO
let source=URL(fileURLWithPath:CommandLine.arguments[1])
let dest=URL(fileURLWithPath:CommandLine.arguments[2])
let space=CGColorSpace(name:CGColorSpace.rommrgb)!
for name in ["ins-w","ins-2","ins-70","120-sg"] {
    let url=source.appendingPathComponent(name+".png")
    let image=CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL,nil)!,0,nil)!
    let ctx=CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,
        bytesPerRow:image.width*4,space:space,
        bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
    ctx.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
    try Data(bytes:ctx.data!,count:ctx.bytesPerRow*image.height).write(to:dest.appendingPathComponent(name+".rgba"))
    print(name,image.width,image.height)
}
