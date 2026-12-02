import ImageIO
import Metal

enum PaperBorder: String, CaseIterable, Codable, Sendable {
    case insW = "ins-w", ins2 = "ins-2", ins70 = "ins-70", sg120 = "120-sg"

    var title: String {
        switch self {
        case .insW: "INS W"
        case .ins2: "INS 2"
        case .ins70: "INS 70"
        case .sg120: "120 SG"
        }
    }

    // Top-left image coordinates. The opening extends under the soft paper edge.
    private var sheet: (size: CGSize, opening: CGRect) {
        switch self {
        case .insW:  (CGSize(width: 1344, height: 2016), CGRect(x: 147, y: 208, width: 1058, height: 1403))
        case .ins2:  (CGSize(width: 1344, height: 1680), CGRect(x: 160, y: 205, width: 1045, height: 1077))
        case .ins70: (CGSize(width: 2138, height: 2585), CGRect(x: 155, y: 163, width: 1831, height: 1881))
        case .sg120: (CGSize(width: 2000, height: 2000), CGRect(x: 318, y: 193, width: 1370, height: 1370))
        }
    }

    func outputSize(for photo: CGSize) -> CGSize {
        let scale = max(photo.width, photo.height) / max(sheet.size.width, sheet.size.height)
        return CGSize(width: max(1, (sheet.size.width * scale).rounded()),
                      height: max(1, (sheet.size.height * scale).rounded()))
    }

    /// The entire cropped photo, centred and covering the opening, in normalised sheet coordinates.
    func photoRect(for photo: CGSize) -> CGRect {
        let (size, opening) = sheet
        let scale = max(opening.width / max(photo.width, 1), opening.height / max(photo.height, 1))
        let w = photo.width * scale, h = photo.height * scale
        return CGRect(x: (opening.midX - w / 2) / size.width, y: (opening.midY - h / 2) / size.height,
                      width: w / size.width, height: h / size.height)
    }

    var openingRect: CGRect {
        let (size, r) = sheet
        return CGRect(x: r.minX / size.width, y: r.minY / size.height,
                      width: r.width / size.width, height: r.height / size.height)
    }

    /// The navigator holds a small, already geometry-corrected photograph.
    func thumbnail(around photo: CGImage) -> CGImage? {
        let source = CGSize(width: photo.width, height: photo.height)
        let out = outputSize(for: source)
        let width = Int(out.width), height = Int(out.height)
        guard let paper = artwork(maxPixel: max(width, height)),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: photo.colorSpace ?? ImageDecoder.displayP3,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let r = photoRect(for: source)
        ctx.draw(photo, in: CGRect(x: r.minX * out.width, y: (1 - r.maxY) * out.height,
                                   width: r.width * out.width, height: r.height * out.height))
        ctx.draw(paper, in: CGRect(origin: .zero, size: out))
        return ctx.makeImage()
    }

    func artwork(maxPixel: Int? = nil) -> CGImage? {
        guard let url = StockCatalog.bundle.url(forResource: rawValue, withExtension: "png",
                                                subdirectory: "Resources/PaperBorders"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        if let maxPixel {
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ] as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Convert the tagged artwork once to premultiplied, encoded working-space pixels.
    func texture(device: MTLDevice) -> MTLTexture? {
        guard let image = artwork(), let space = ImageDecoder.workingSpace,
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: image.width * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let bytes = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
            width: image.width, height: image.height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: descriptor) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
                    withBytes: bytes, bytesPerRow: ctx.bytesPerRow)
        return tex
    }
}
