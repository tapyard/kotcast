import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import Library

@Suite struct CoverDataTests {
  private func picture(_ type: String, progressive: Bool = false) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    for index in 0..<64 {
      context.setFillColor(CGColor(red: Double(index * 37 % 64) / 64, green: Double(index) / 64, blue: 0.5, alpha: 1))
      context.fill(CGRect(x: index * 13 % 64, y: index, width: 20, height: 3))
    }
    let data = NSMutableData()
    let output = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
    let options = [kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: progressive]] as CFDictionary
    CGImageDestinationAddImage(output, try #require(context.makeImage()), options)
    #expect(CGImageDestinationFinalize(output))
    return data as Data
  }

  @Test(arguments: [("public.jpeg", false), ("public.jpeg", true), ("public.png", false)])
  func aCutPictureIsNotComplete(type: String, progressive: Bool) throws {
    let whole = try picture(type, progressive: progressive)
    #expect(CoverData.isComplete(whole))
    #expect(CoverData.isComplete(whole + Data(count: 30)))
    let mark = type == "public.png" ? 8 : 2
    for count in stride(from: 8, through: whole.count - mark, by: 7) + [whole.count - mark] {
      #expect(!CoverData.isComplete(whole.prefix(count)), "\(count) of \(whole.count)")
    }
  }

  @Test func theEndOfAPictureInsideDoesNotCount() throws {
    let whole = try picture("public.jpeg")
    let inner = Data([0xFF, 0xE1, 0, 8, 0xFF, 0xD8, 1, 2, 0xFF, 0xD9])
    let nested = whole.prefix(2) + inner + whole.dropFirst(2)
    #expect(CoverData.isComplete(nested))
    #expect(!CoverData.isComplete(nested.dropLast(40)))
  }

  @Test func otherFormatsPass() {
    #expect(CoverData.isComplete(Data("GIF89a".utf8)) && CoverData.isComplete(Data("RIFF".utf8)))
  }
}
