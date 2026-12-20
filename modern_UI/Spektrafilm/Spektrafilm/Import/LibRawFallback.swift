// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage
import Foundation

enum LibRawFallback {
    private struct Reply: Decodable {
        struct Camera: Decodable {
            struct WhiteBalance: Decodable {
                let temperature: Double
                let tint: Double
            }
            let as_shot: WhiteBalance?
        }
        let ok: Bool
        let width: Int?
        let height: Int?
        let channels: Int?
        let camera: Camera?
    }

    static func decode(_ url: URL, settings: DecodeSettings,
                       sourceEXIF: [CFString: Any]?) throws -> DecodedImage {
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("FrameMatter-raw-\(UUID().uuidString).f32")
        defer { try? FileManager.default.removeItem(at: output) }
        let helper = Process()
        helper.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/spkraw-host")
        var arguments = ["decode", url.path, output.path, "--rgba", "--crop", "camera"]
        if settings.whiteBalance != .asShot {
            arguments += ["--temperature", String(settings.temperature), "--tint", String(settings.tint)]
        }
        helper.arguments = arguments
        helper.standardInput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        helper.standardOutput = pipe
        try helper.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        helper.waitUntilExit()
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        guard helper.terminationStatus == 0, let reply, reply.ok,
              let w = reply.width, let h = reply.height, reply.channels == 4,
              w > 0, h > 0, w <= Int.max / 16 / h else {
            throw ImageDecoder.Failure.unsupported(url)
        }
        let pixels = try Data(contentsOf: output, options: .alwaysMapped)
        guard pixels.count == w * h * 16 else { throw ImageDecoder.Failure.unsupported(url) }
        guard let space = ImageDecoder.linearProPhoto else { throw ImageDecoder.Failure.noColorSpace }
        let size = CGSize(width: w, height: h)
        let image = CIImage(bitmapData: pixels, bytesPerRow: w * 16, size: size,
                            format: .RGBAf, colorSpace: space)
        let framed = try settings.perspective.applying(to: image)
        if ProcessInfo.processInfo.environment["SPEKTRAFILM_CANVAS_LOG"] == "1" {
            FileHandle.standardError.write(Data("RAW decoded with LibRaw: \(url.lastPathComponent)\n".utf8))
        }
        return DecodedImage(linear: framed, display: framed, pixelSize: size, isRAW: true,
                            sourceURL: url, sourceEXIF: sourceEXIF,
                            asShotTemperature: reply.camera?.as_shot?.temperature,
                            asShotTint: reply.camera?.as_shot?.tint)
    }
}
