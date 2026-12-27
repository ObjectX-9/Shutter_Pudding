import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

struct CameraPhoto: Identifiable, Hashable, Sendable {
    let url: URL
    var resourceID: String? = nil

    var id: String { url.absoluteString + (resourceID.map { "#" + $0 } ?? "") }
    var filename: String { url.lastPathComponent }
    var format: String { url.pathExtension.uppercased() }
    var folder: String { url.deletingLastPathComponent().lastPathComponent }
    var isRAW: Bool { ["cr2", "cr3", "dng", "nef", "arw", "raf", "rw2"].contains(url.pathExtension.lowercased()) }

    var isVideo: Bool {
        if ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased()) { return true }
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }

    static let supportedExtensions: Set<String> = ["jpg", "jpeg", "hif", "heif", "heic", "cr2", "cr3", "dng", "mp4", "mov", "m4v", "tiff", "tif"]
}

struct CameraPhotoPage: Sendable {
    let photos: [CameraPhoto]
    let nextPage: Int?
}

struct CameraPhotoInfoField: Identifiable, Sendable {
    let title: String
    let value: String
    var id: String { title }
}

struct CameraPhotoInfoSection: Identifiable, Sendable {
    let title: String
    let fields: [CameraPhotoInfoField]
    var id: String { title }
}

struct CameraPhotoMetadata: Sendable {
    let sections: [CameraPhotoInfoSection]
    let summary: String
    let hasShootingParameters: Bool

    static func read(_ properties: [String: Any], photo: CameraPhoto, fileSize: Int64) -> Self {
        let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        let canon = properties[kCGImagePropertyMakerCanonDictionary as String] as? [String: Any] ?? [:]
        func text(_ dictionary: [String: Any], _ key: CFString) -> String? {
            guard let value = dictionary[key as String] else { return nil }
            if let value = value as? String, !value.isEmpty { return value }
            return (value as? NSNumber)?.stringValue
        }
        func number(_ dictionary: [String: Any], _ key: CFString) -> Double? {
            (dictionary[key as String] as? NSNumber)?.doubleValue
        }
        func field(_ title: String, _ value: String?) -> CameraPhotoInfoField? {
            guard let value, !value.isEmpty else { return nil }
            return CameraPhotoInfoField(title: title, value: value)
        }
        func decimal(_ value: Double) -> String { String(format: "%.1f", value) }
        let width = number(properties, kCGImagePropertyPixelWidth) ?? number(exif, kCGImagePropertyExifPixelXDimension)
        let height = number(properties, kCGImagePropertyPixelHeight) ?? number(exif, kCGImagePropertyExifPixelYDimension)
        let dimensions = width.flatMap { width in height.map { "\(Int(width)) × \(Int($0)) px" } }
        let megapixels = width.flatMap { width in height.map { "\(decimal(width * $0 / 1_000_000)) MP" } }
        let date = text(exif, kCGImagePropertyExifDateTimeOriginal).map { value in
            let parts = value.split(separator: " ", maxSplits: 1).map(String.init)
            return (parts.first ?? value).replacingOccurrences(of: ":", with: "/") + (parts.count > 1 ? " " + parts[1] : "")
        }
        let focal = number(exif, kCGImagePropertyExifFocalLength).map { "\(decimal($0)) mm" }
        let apertureNumber = number(exif, kCGImagePropertyExifFNumber)
            ?? number(exif, kCGImagePropertyExifApertureValue).map { pow(2, $0 / 2) }
        let aperture = apertureNumber.map { "f/\(decimal($0))" }
        let shutter = number(exif, kCGImagePropertyExifExposureTime).flatMap { seconds -> String? in
            guard seconds > 0 else { return nil }
            return seconds < 0.5 ? "1/\(Int((1 / seconds).rounded())) s" : "\(String(format: "%.3g", seconds)) s"
        }
        let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.stringValue
            ?? text(exif, kCGImagePropertyExifISOSpeed)
        let colorSpace = number(exif, kCGImagePropertyExifColorSpace).flatMap {
            [1: "sRGB", 2: "Adobe RGB", 65535: "未标定"][Int($0)]
        } ?? text(properties, kCGImagePropertyProfileName)
        let make = text(tiff, kCGImagePropertyTIFFMake)
        let model = text(tiff, kCGImagePropertyTIFFModel)
        let camera = model.map { model in
            if let make, !model.lowercased().hasPrefix(make.lowercased()) { return "\(make) \(model)" }
            return model
        } ?? make
        let lens = text(exif, kCGImagePropertyExifLensModel) ?? text(canon, kCGImagePropertyMakerCanonLensModel)
        let flash = number(exif, kCGImagePropertyExifFlash).map { Int($0) & 1 == 1 ? "已闪光" : "未闪光" }
        let program = number(exif, kCGImagePropertyExifExposureProgram).flatMap {
            [1: "手动", 2: "程序自动", 3: "光圈优先", 4: "快门优先", 5: "创意模式",
             6: "运动模式", 7: "人像模式", 8: "风景模式", 9: "B 门"][Int($0)]
        } ?? number(exif, kCGImagePropertyExifExposureMode).flatMap {
            [0: "自动", 1: "手动", 2: "自动包围曝光"][Int($0)]
        }
        let metering = number(exif, kCGImagePropertyExifMeteringMode).flatMap {
            [0: "未知", 1: "平均测光", 2: "中央重点平均测光", 3: "点测光",
             4: "多点测光", 5: "评价测光", 6: "局部测光", 255: "其他"][Int($0)]
        }
        let exposure = number(exif, kCGImagePropertyExifExposureBiasValue).map {
            let thirds = ($0 * 3).rounded()
            return abs($0 * 3 - thirds) < 0.01
                ? Recipe.exposureLabel(Int(thirds)) : String(format: "%+.2g EV", $0)
        }
        let whiteBalance = number(exif, kCGImagePropertyExifWhiteBalance).flatMap {
            [0: "自动", 1: "手动 / 自定义"][Int($0)]
        }
        let basic = [field("拍摄时间", date), field("尺寸", dimensions), field("像素", megapixels),
                     field("文件名", photo.filename), field("文件格式", photo.format),
                     field("文件大小", fileSize > 0 ? ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file) : nil),
                     field("颜色空间", colorSpace), field("编辑软件", text(tiff, kCGImagePropertyTIFFSoftware))].compactMap { $0 }
        let shooting = [field("焦距", focal), field("光圈", aperture), field("快门", shutter), field("ISO", iso)].compactMap { $0 }
        let device = [field("相机", camera), field("镜头", lens),
                      field("拍摄时固件", text(canon, kCGImagePropertyMakerCanonFirmware)), field("闪光灯", flash)].compactMap { $0 }
        let exposureFields = [field("曝光模式", program), field("测光模式", metering),
                              field("曝光补偿", exposure), field("白平衡模式", whiteBalance)].compactMap { $0 }
        let sections = [CameraPhotoInfoSection(title: "基本信息", fields: basic),
                        CameraPhotoInfoSection(title: "拍摄参数", fields: shooting),
                        CameraPhotoInfoSection(title: "设备信息", fields: device),
                        CameraPhotoInfoSection(title: "曝光参数", fields: exposureFields)].filter { !$0.fields.isEmpty }
        return Self(sections: sections,
                    summary: [focal, aperture, shutter, iso.map { "ISO \($0)" }].compactMap { $0 }.joined(separator: " · "),
                    hasShootingParameters: !shooting.isEmpty)
    }
}

struct CameraPhotoContent: @unchecked Sendable {
    let image: UIImage?
    let metadata: CameraPhotoMetadata

    static func read(file: URL, photo: CameraPhoto) -> Self {
        let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [String: Any] } ?? [:]
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        let image = source.flatMap { thumbnail($0, maxPixelSize: 3200) }
        return Self(image: image, metadata: .read(properties, photo: photo, fileSize: size))
    }

    static func preview(file: URL, maxPixelSize: Int = 3200) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return thumbnail(source, maxPixelSize: maxPixelSize)
    }

    static func thumbnail(data: Data, maxPixelSize: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return thumbnail(source, maxPixelSize: maxPixelSize)
    }

    private static func thumbnail(_ source: CGImageSource, maxPixelSize: Int) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                      kCGImageSourceCreateThumbnailWithTransform: true,
                                      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                                      kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

struct CameraContentError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}


extension CameraPhotoMetadata {
    static func publicParameters(file: URL) -> [String: String] {
        guard file.isFileURL, let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return [:] }
        let metadata = read(properties, photo: CameraPhoto(url: file), fileSize: 0)
        let allowed = ["相机": "机型", "镜头": "镜头", "焦距": "焦距", "光圈": "光圈", "快门": "快门", "ISO": "ISO", "曝光补偿": "曝光补偿", "白平衡模式": "白平衡"]
        return metadata.sections.flatMap(\.fields).reduce(into: [:]) { values, field in
            if let key = allowed[field.title] { values[key] = field.value }
        }
    }
}
