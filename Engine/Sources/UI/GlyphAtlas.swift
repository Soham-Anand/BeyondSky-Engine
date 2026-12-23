import CoreGraphics
import CoreText
import Foundation
import Metal

/// A texture atlas of rasterised glyphs.
public final class GlyphAtlas: @unchecked Sendable {
    /// Metrics for one glyph.
    public struct Glyph: Sendable {
        /// The UV rectangle of the glyph in the atlas: `(u0, v0, u1, v1)`.
        public var uvRect: SIMD4<Float>
        /// How far the pen advances after drawing this glyph.
        public var advance: Float
        /// The offset from the pen to the left edge of the ink.
        public var bearingX: Float
        /// The offset from the baseline to the top of the ink.
        public var bearingY: Float
        /// The width and height of the ink.
        public var size: SIMD2<Float>
    }

    /// The atlas texture.
    public let texture: MTLTexture
    /// The glyph metrics, keyed by character.
    public private(set) var glyphs: [Character: Glyph] = [:]
    /// The size of a glyph cell, in pixels.
    public let cellSize: Int
    /// The number of columns in the grid.
    public let columns: Int
    /// The recommended line height, in pixels.
    public let lineHeight: Float
    /// The point size the atlas was rendered at.
    public let pointSize: Float
    /// The font's ascent, in pixels. The baseline sits this far above the text origin.
    public let ascent: Float
    /// Where the baseline sits inside a glyph cell, measured from the bottom.
    ///
    /// The atlas lays every glyph out on a fixed grid, so the baseline is always at
    /// the same fraction of the cell. The overlay uses this to place a cell so its
    /// baseline lands on the text baseline.
    public let baselineRatio: Float = 0.72

    private static let firstCharacter: UInt32 = 32
    private static let lastCharacter: UInt32 = 126

    /// Builds an atlas for the printable ASCII range.
    ///
    /// - Returns: nil if the texture or the drawing context could not be created.
    public init?(
        device: MTLDevice,
        pointSize: Float = 34,
        cellSize: Int = 56,
        columns: Int = 8
    ) {
        let rowCount = Int((GlyphAtlas.lastCharacter - GlyphAtlas.firstCharacter) / UInt32(columns)) + 1
        let atlasWidth = cellSize * columns
        let atlasHeight = cellSize * rowCount

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm,
            width: atlasWidth,
            height: atlasHeight,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared

        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        self.texture = texture
        self.cellSize = cellSize
        self.columns = columns
        self.pointSize = pointSize

        let font = CTFontCreateWithName(
            "HelveticaNeue-Bold" as CFString,
            CGFloat(pointSize),
            nil
        )

        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        self.ascent = Float(ascent)
        self.lineHeight = Float(ascent - descent) * 1.25

        let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: atlasWidth * atlasHeight)
        defer { pixels.deallocate() }
        pixels.initialize(repeating: 0, count: atlasWidth * atlasHeight)

        guard let context = CGContext(
            data: pixels,
            width: atlasWidth,
            height: atlasHeight,
            bitsPerComponent: 8,
            bytesPerRow: atlasWidth,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }

        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: atlasWidth, height: atlasHeight))
        context.setFillColor(gray: 1, alpha: 1)

        // The baseline within a cell, in points from the bottom of the cell.
        let baseline = CGFloat(cellSize) * 0.72

        for code in GlyphAtlas.firstCharacter...GlyphAtlas.lastCharacter {
            guard let scalar = UnicodeScalar(code) else { continue }
            let character = Character(scalar)

            let index = Int(code - GlyphAtlas.firstCharacter)
            let column = index % columns
            let row = index / columns
            let cellX = CGFloat(column * cellSize)
            let cellY = CGFloat(row * cellSize)

            // Build an attributed line and draw it into the cell.
            //
            // The foreground colour must be given as an attribute: `CTLineDraw` uses
            // the attributed string's colour, *not* the context's fill colour, and
            // defaults to black. On a black atlas that produces an invisible mask.
            let string = String(character)
            let attributes: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1),
            ]
            let attributed = CFAttributedStringCreate(nil, string as CFString, attributes as CFDictionary)!
            let line = CTLineCreateWithAttributedString(attributed)

            context.textPosition = CGPoint(x: cellX, y: cellY + baseline)
            CTLineDraw(line, context)

            // The typographic width is the advance.
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let advance = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)

            let u0 = Float(cellX) / Float(atlasWidth)
            let u1 = Float(cellX + CGFloat(cellSize)) / Float(atlasWidth)

            // `v0` is the TOP of the cell in screen space. The CoreGraphics context
            // has its origin at the bottom-left, so the top of the cell is the
            // *higher* v coordinate in the texture.
            let v0 = Float(cellY + CGFloat(cellSize)) / Float(atlasHeight)
            let v1 = Float(cellY) / Float(atlasHeight)

            self.glyphs[character] = Glyph(
                uvRect: SIMD4(u0, v0, u1, v1),
                advance: Float(advance),
                bearingX: 0,
                bearingY: Float(ascent),
                size: SIMD2(Float(advance), Float(ascent - descent))
            )
        }

        // Upload the rasterised atlas.
        texture.replace(
            region: MTLRegionMake2D(0, 0, atlasWidth, atlasHeight),
            mipmapLevel: 0,
            withBytes: pixels,
            bytesPerRow: atlasWidth
        )
    }

    /// The number of glyphs in the atlas.
    public var glyphCount: Int { glyphs.count }

    /// The metrics for a character, or nil if the atlas does not contain it.
    public func glyph(for character: Character) -> Glyph? {
        glyphs[character]
    }

    /// The width of a string, in pixels.
    public func width(of text: String) -> Float {
        text.reduce(0) { $0 + (glyphs[$1]?.advance ?? 0) }
    }
}
