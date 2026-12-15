import AppKit
import ImageIO
import XCTest
@testable import HSShot

final class MediaToolsTests: XCTestCase {
    func testCSSColorsAndClipboardClassification() throws {
        let swatches = [
            "#34a": "#3344AA", "#f00a": "#FF0000AA", "#34A0FF": "#34A0FF",
            "RGBA(52, 160, 255, 0.5)": "#34A0FF80", "rgb(52 160 255 / 25%)": "#34A0FF40",
            "rgb(0% 100% 0%)": "#00FF00", "hsl(-120deg 100% 50%)": "#0000FF",
            "hsla(480,100%,50%,1)": "#00FF00", "oklch(62.7955% 0.257683 29.2339)": "#FF0000",
            "oklab(0.627955 0.224863 0.125846 / 0.4)": "#FF000066"
        ]
        for (text, expected) in swatches {
            XCTAssertEqual(try XCTUnwrap(MediaColor(text)).hex, expected, text)
            XCTAssertEqual(ClipItem.classify(text), .color, text)
        }
        for invalid in ["password", "#ABCDEFx", "#12345", "rgb(2,3)", "rgb(5 12 20/)", "rgb(123 123 123 123)",
                        "rgba(40,0,90,2)", "hsl(50 100 0%)", "oklab(nan 0 0)", "oklch(30% inf 0)", "rgb(1e999 0 0)"] {
            XCTAssertNil(MediaColor(invalid), invalid)
        }
    }

    func testRoundTripIncludingAlphaAndGrays() throws {
        for hex in ["#000000", "#141414", "#FFFFFF", "#FF0000", "#A1B2C37E", "#34549900", "#FFAA23", "#0102FA"] {
            let color = try XCTUnwrap(MediaColor(hex))
            for output in [color.hex, color.rgb, color.hsl, color.oklch] {
                XCTAssertEqual(MediaColor(output)?.hex, hex, output)
            }
            XCTAssertEqual(MediaColor(color.nsColor)?.hex, hex)
        }
    }

    func testPixelDimensionsAndFileValidation() throws {
        let image = try fixture()
        XCTAssertEqual(image.size.scaled(width: 16), MediaSize(width: 16, height: 12))
        XCTAssertEqual(image.size.scaled(height: 6), MediaSize(width: 8, height: 6))
        for invalid in [MediaSize(width: 0, height: 1), MediaSize(width: Int.max, height: 1),
                        MediaSize(width: -1, height: 1), MediaSize(width: 8192, height: 8192)] {
            XCTAssertFalse(invalid.valid)
            XCTAssertThrowsError(try image.converted(to: .png, size: invalid, quality: 80))
        }
        XCTAssertThrowsError(try MediaImage(Data()))
        XCTAssertThrowsError(try MediaImage(Data("input".utf8)))
    }

    func testPNGPreservesAlphaAndJPEGFlattensAgainstWhite() throws {
        let input = try fixture()
        for format in [MediaFormat.png, .jpeg] {
            let output = try input.converted(to: format, size: input.size, quality: 100)
            let decoded = try decode(output.data)
            let pixel = try sample(decoded)
            if format == .png {
                XCTAssertLessThan(pixel[3], 5)
            } else {
                XCTAssertGreaterThan(pixel.min() ?? 0, 245)
            }
        }
    }

    func testResizesAndConvertsToEachAvailableFormat() throws {
        let input = try fixture()
        let target = MediaSize(width: 47, height: 21)
        for format in MediaFormat.allCases {
            guard format.native || format.localEncoder != nil else {
                XCTAssertThrowsError(try input.converted(to: format, size: target, quality: 80))
                continue
            }
            let output = try input.converted(to: format, size: target, quality: 80)
            XCTAssertEqual(output.size, target)
            let decoded = try decode(output.data)
            XCTAssertEqual(decoded.width, target.width)
            XCTAssertEqual(decoded.height, target.height)
            let thumb = try output.thumbnail(maximum: 12)
            // ImageIO may round down to whole source samples for some codecs.
            XCTAssertLessThanOrEqual(max(thumb.width, thumb.height), 12)
            XCTAssertGreaterThan(thumb.width, thumb.height)
            let copy = try output.converted(to: .png, size: output.size, quality: 100)
            XCTAssertTrue(copy.data.starts(with: [137, 80, 78, 71]))
        }
    }

    func testRotatedInputIsRenderedUprightWithoutMetadata() throws {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        let image = try decode(fixture().data)
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "synthetic author"]
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let source = try MediaImage(data as Data)
        XCTAssertEqual(source.size, MediaSize(width: 48, height: 64))
        let result = try source.converted(to: .png, size: source.size, quality: 100)
        let decoded = try decode(result.data)
        XCTAssertEqual(decoded.width, 48)
        XCTAssertEqual(decoded.height, 64)
        XCTAssertNil(result.data.range(of: Data("synthetic author".utf8)))
    }

    func testOptionalEncodersProduceDecodableImages() throws {
        let input = try fixture()
        for format in [MediaFormat.webp, .avif] where format.localEncoder != nil {
            let bytes = try MediaImage.encodeLocally(input.data, format: format, quality: 88)
            let decoded = try decode(bytes)
            XCTAssertEqual(decoded.width, input.size.width)
            XCTAssertEqual(decoded.height, input.size.height)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, format.type.identifier)
        }
    }

    private func fixture() throws -> MediaImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 64 * 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 16, y: 16, width: 32, height: 16))
        let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
        return try MediaImage(XCTUnwrap(rep.representation(using: .png, properties: [:])))
    }

    private func decode(_ data: Data) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func sample(_ image: CGImage) throws -> [UInt8] {
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let buffer = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: buffer, count: 4))
    }
}
