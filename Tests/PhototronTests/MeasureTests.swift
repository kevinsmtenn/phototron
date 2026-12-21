import CoreGraphics
import Foundation
import Testing
@testable import Phototron

/// Grey test images drawn in code, so the blur and brightness check runs without a photo library.
private func image(_ w: Int, _ h: Int, pixel: (Int, Int) -> UInt8) -> CGImage {
    var px = [UInt8](repeating: 0, count: w * h)
    for y in 0..<h { for x in 0..<w { px[y * w + x] = pixel(x, y) } }
    let provider = CGDataProvider(data: Data(px) as CFData)!
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

@Suite("Blur and brightness")
struct MeasureTests {
    @Test func flatImageHasNoSharpness() {
        let m = Scanner.measure(image(64, 64) { _, _ in 128 })
        #expect(m.sharp < 1)
        #expect(abs(m.luma - 128.0 / 255) < 0.01)
    }

    @Test func checkerboardIsSharp() {
        let m = Scanner.measure(image(64, 64) { x, y in (x + y) % 2 == 0 ? 255 : 0 })
        #expect(m.sharp > Tuning.blurVariance)
    }

    @Test func blackImageIsDark() {
        let m = Scanner.measure(image(32, 32) { _, _ in 0 })
        #expect(m.luma < Tuning.darkLuma)
    }

    @Test func tinyImageIsNotFlaggedBlurry() {
        // Too small to judge, so it counts as sharp rather than being thrown out as blurry.
        let m = Scanner.measure(image(2, 2) { _, _ in 0 })
        #expect(m.sharp == 1000)
    }
}
