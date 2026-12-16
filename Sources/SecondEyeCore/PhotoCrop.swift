import CoreImage
import Foundation
import ImageIO

public enum PhotoCropError: Error { case unreadable, cannotEncode }

/// Cuts a box out of a full-size photo and returns a new HEIC with the camera metadata kept.
/// `rect` is normalized with a top-left origin, relative to the photo as it is displayed.
/// `turned` is an extra clockwise rotation in degrees for the saved crop (0, 90, 180, 270).
// ponytail: the HDR gain map is dropped, so crops look less bright than full photos on HDR
// screens. Crop the gain map too if that becomes noticeable.
public func cropPhoto(_ data: Data, to rect: CGRect, turned: Int = 0) throws -> (data: Data, width: Int, height: Int) {
    guard let photo = CIImage(data: data, options: [.applyOrientationProperty: true]) else { throw PhotoCropError.unreadable }
    let full = photo.extent
    // Core Image has its origin at the bottom left.
    let area = CGRect(x: full.minX + rect.minX * full.width, y: full.minY + (1 - rect.maxY) * full.height,
                      width: rect.width * full.width, height: rect.height * full.height).integral.intersection(full)
    guard !area.isEmpty else { throw PhotoCropError.unreadable }

    let orientation: CGImagePropertyOrientation = [90: .right, 180: .down, 270: .left][turned] ?? .up
    var crop = photo.cropped(to: area).oriented(orientation)
    var properties = photo.properties
    properties[kCGImagePropertyOrientation as String] = 1  // the pixels are upright now
    crop = crop.settingProperties(properties)

    let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
    guard let result = CIContext().heifRepresentation(
        of: crop, format: .RGBA8, colorSpace: photo.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!,
        options: [quality: 0.9]) else { throw PhotoCropError.cannotEncode }
    return (result, Int(crop.extent.width), Int(crop.extent.height))
}
