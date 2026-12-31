import Foundation

/// Size in pixels, width first.
public struct PictureSize: Equatable, Hashable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// A decoded frame preview: contiguous height x width x 3 uint8 RGB in the full
/// picture orientation (display encoded and mirrored like `pictures.true`).
///
/// A class so that stores sharing one decode (tile and canvas, or the canvas
/// fallback) count its bytes once, as Python's `id(pix)` does.
public final class Picture: @unchecked Sendable {
    public let pixels: [UInt8]
    public let width: Int
    public let height: Int
    /// Frame size before thinning (pictures.true's `info["full_size"]`); nil
    /// for quick previews, which report none.
    public let fullSize: PictureSize?

    public init(pixels: [UInt8], width: Int, height: Int, fullSize: PictureSize? = nil) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.fullSize = fullSize
    }

    public var size: PictureSize { PictureSize(width: width, height: height) }
}

extension Orientation {
    /// `apply` for an H x W [x C] uint8 buffer already in the
    /// default orientation: mirror left-right when `relative().mirror`, then
    /// rotate clockwise by `turns` quarter turns.
    public func apply(
        pixels: [UInt8], width: Int, height: Int, channels: Int
    ) -> (pixels: [UInt8], width: Int, height: Int) {
        let relative = self.relative()
        let turns = relative.turns % 4
        if (turns == 0 && !relative.mirror) || pixels.isEmpty {
            return (pixels, width, height)
        }
        let newW = turns % 2 == 0 ? width : height
        let newH = turns % 2 == 0 ? height : width
        // The source pixel of output (x, y) is start + x * stepX + y * stepY.
        var stepX: Int
        var stepY: Int
        var start: Int
        switch turns {
        case 0: (stepX, stepY, start) = (1, width, 0)
        case 1: (stepX, stepY, start) = (-width, 1, (height - 1) * width)
        case 2: (stepX, stepY, start) = (-1, -width, height * width - 1)
        default: (stepX, stepY, start) = (width, -1, width - 1)
        }
        if relative.mirror {
            // Columns run backwards; rows keep their direction.
            if turns % 2 == 0 {
                stepX = -stepX
                start += turns == 0 ? width - 1 : 1 - width
            } else {
                stepY = -stepY
                start += turns == 1 ? width - 1 : 1 - width
            }
        }
        let (dx, dy, origin) = (stepX * channels, stepY * channels, start * channels)
        let band = 64
        let turned = [UInt8](unsafeUninitializedCapacity: pixels.count) { output, count in
            nonisolated(unsafe) let target = output.baseAddress!
            pixels.withUnsafeBufferPointer { input in
                nonisolated(unsafe) let source = input.baseAddress!
                DispatchQueue.concurrentPerform(iterations: (newH + band - 1) / band) { index in
                    let rows = (index * band)..<min(newH, (index + 1) * band)
                    for left in stride(from: 0, to: newW, by: band) {
                        let right = min(newW, left + band)
                        for y in rows {
                            var from = source + (origin + y * dy + left * dx)
                            var to = target + (y * newW + left) * channels
                            for _ in left..<right {
                                for c in 0..<channels { to[c] = from[c] }
                                from += dx
                                to += channels
                            }
                        }
                    }
                }
            }
            count = pixels.count
        }
        return (turned, newW, newH)
    }

    /// Apply to a 3-channel frame picture; fullSize is unchanged.
    public func apply(_ picture: Picture) -> Picture {
        let turned = apply(
            pixels: picture.pixels, width: picture.width, height: picture.height,
            channels: 3)
        return Picture(
            pixels: turned.pixels, width: turned.width, height: turned.height,
            fullSize: picture.fullSize)
    }
}
