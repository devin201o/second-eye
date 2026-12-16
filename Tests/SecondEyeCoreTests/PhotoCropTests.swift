import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SecondEyeCore

/// A photo stored sideways like the iPhone does: 800x600 pixels, displayed as 600x800.
/// Displayed, it is gray with a red block at the top right.
private func sidewaysPhoto() -> Data {
    // EXIF 6 turns the stored image clockwise, so stored top-left is displayed top-right.
    let stored = image { $0.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 0.25, height: 0.25)) }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, stored, [kCGImagePropertyOrientation: 6,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [125]]] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return data as Data
}

private func redShare(_ data: Data) -> Double {
    let source = CGImageSourceCreateWithData(data as CFData, nil)!
    let scene = Scene(image: CGImageSourceCreateImageAtIndex(source, 0, nil)!)
    return scene.rgb[0].mean(in: full) - scene.rgb[1].mean(in: full)
}

@Test func cropFollowsTheDisplayedPhoto() throws {
    let photo = sidewaysPhoto()
    let red = try cropPhoto(photo, to: CGRect(x: 0.75, y: 0, width: 0.25, height: 0.25))
    #expect(red.width == 150 && red.height == 200)
    #expect(redShare(red.data) > 0.8)
    #expect(redShare(try cropPhoto(photo, to: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)).data) < 0.1)
}

@Test func cropKeepsMetadataAndTurns() throws {
    let turned = try cropPhoto(sidewaysPhoto(), to: CGRect(x: 0.75, y: 0, width: 0.25, height: 0.25), turned: 90)
    #expect(turned.width == 200 && turned.height == 150)
    let source = CGImageSourceCreateWithData(turned.data as CFData, nil)!
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [String: Any]
    #expect((properties[kCGImagePropertyOrientation as String] as? Int ?? 1) == 1)
    let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
    #expect((exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [Int]) == [125])
}

@Test func badPhotoDataThrows() {
    #expect(throws: PhotoCropError.self) { try cropPhoto(Data([1, 2, 3]), to: full) }
}
