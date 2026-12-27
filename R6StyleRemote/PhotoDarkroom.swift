import SwiftUI
import PhotosUI
import CoreImage
import ImageIO
import CoreText
import UniformTypeIdentifiers

struct ImportedPhoto: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            try copyReceivedFile(received.file)
        }
        FileRepresentation(importedContentType: .movie) { received in
            try copyReceivedFile(received.file)
        }
    }
    private static func copyReceivedFile(_ source: URL) throws -> ImportedPhoto {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            var name = source.lastPathComponent
            if source.pathExtension.isEmpty || ["tmp", "dat"].contains(source.pathExtension.lowercased()),
               let image = CGImageSourceCreateWithURL(source as CFURL, nil), let identifier = CGImageSourceGetType(image),
               let ext = UTType(identifier as String)?.preferredFilenameExtension {
                name = source.deletingPathExtension().lastPathComponent + "." + ext
            }
            let target = directory.appendingPathComponent(name)
            try FileManager.default.copyItem(at: source, to: target)
            return ImportedPhoto(url: target)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}

struct PhotoEditSettings: Codable, Equatable, Sendable {
    var lutID = "original"
    var intensity = 1.0
    var exposure = 0.0
    var film = "无"
    var paper = "标准"
    var grain = 0.0
    var halation = 0.0
    var border = false
    var watermark = ""
    var outputFormat = "JPEG"
    var maximumDimension = 0
    var grainSeed: UInt64 = 782347
    var lutName: String?
    var lutInput: String?
    var pipelineVersion: Int? = 1
    var lutSignature: String?
    var adaptLUTForJPEG: Bool? = true
}

struct LocalPhotoRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let url: URL
    let importedAt: Date
    var originalURL: URL?
    var edit: PhotoEditSettings?
    var favorite = false
    var collection = ""
    var note = ""
    var recipeVersion: String?
    var courseID: String?
    var camera: String?
    var lens: String?
    var focalLength: Double?
    var capturedAt: String?
    var metadataSources: [String: String]?
    var recipeSnapshot: SavedCameraRecipe?
    var courseTitle: String?
    var firstImportedAt: Date?
    var courseSource: String?
    var contentChecksum: String?
    var cloudOrigin: String?
    var cloudBackupID: String?
    var cloudRevision: Int?

    var capturedDay: String? {
        guard let capturedAt, capturedAt.count >= 10 else { return nil }
        let value = String(capturedAt.prefix(10)).replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "/", with: "-")
        guard value.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else { return nil }
        let numbers = value.split(separator: "-").compactMap { Int($0) }
        guard numbers.count == 3, (1...9999).contains(numbers[0]) else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: numbers[0], month: numbers[1], day: numbers[2])
        guard let date = calendar.date(from: components) else { return nil }
        let checked = calendar.dateComponents([.year, .month, .day], from: date)
        return checked.year == numbers[0] && checked.month == numbers[1] && checked.day == numbers[2] ? value : nil
    }
}

@MainActor
final class LocalPhotoLibrary: ObservableObject {
    static let shared = LocalPhotoLibrary()
    @Published private(set) var records: [LocalPhotoRecord] = []
    @Published private(set) var error: String?
    private let folder: URL
    private let manifest: URL

    init() {
        folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhotoLibrary", isDirectory: true)
        manifest = folder.appendingPathComponent("library.json")
        if let data = try? Data(contentsOf: manifest), let saved = try? JSONDecoder().decode([LocalPhotoRecord].self, from: data) {
            records = saved
        }
    }

    var photos: [CameraPhoto] { records.filter { FileManager.default.fileExists(atPath: $0.url.path) }.map { CameraPhoto(url: $0.url) } }

    @discardableResult
    func register(_ url: URL, original: URL? = nil, edit: PhotoEditSettings? = nil) throws -> LocalPhotoRecord {
        if let existing = records.first(where: { $0.url == url }) { return existing }
        var record = LocalPhotoRecord(id: UUID(), url: url, importedAt: Date(), originalURL: original, edit: edit)
        let parent = original.flatMap { source in records.first { $0.url == source } }
        record.recipeVersion = parent?.recipeVersion; record.recipeSnapshot = parent?.recipeSnapshot
        if record.recipeSnapshot == nil, let version = record.recipeVersion {
            let library = CameraRecipeLibrary.shared
            record.recipeSnapshot = (library.recipes + library.versions + library.favorites).first { $0.versionID == version }
        }
        record.courseID = parent?.courseID; record.courseTitle = parent?.courseTitle; record.courseSource = parent?.courseSource; record.collection = parent?.collection ?? ""
        if let source = CGImageSourceCreateWithURL((original ?? url) as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] {
            let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
            record.camera = tiff[kCGImagePropertyTIFFModel as String] as? String
            record.lens = exif[kCGImagePropertyExifLensModel as String] as? String
            record.focalLength = (exif[kCGImagePropertyExifFocalLength as String] as? NSNumber)?.doubleValue
            record.capturedAt = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String
        }
        record.camera = record.camera ?? parent?.camera; record.lens = record.lens ?? parent?.lens
        record.focalLength = record.focalLength ?? parent?.focalLength; record.capturedAt = record.capturedAt ?? parent?.capturedAt
        if let focal = record.focalLength, !focal.isFinite || focal <= 0 { record.focalLength = nil }
        let provenance = original == nil ? "原文件读取" : "App 关联原片"
        record.metadataSources = [:]
        if record.camera != nil { record.metadataSources?["机型"] = provenance }
        if record.lens != nil { record.metadataSources?["镜头"] = provenance }
        if record.focalLength != nil { record.metadataSources?["焦距"] = provenance }
        if record.capturedAt != nil { record.metadataSources?["拍摄日期"] = provenance }
        records.insert(record, at: 0)
        do { try persist(); error = nil } catch { records.removeAll { $0.id == record.id }; self.error = error.localizedDescription; throw error }
        return record
    }

    func importFile(_ source: URL) throws -> URL {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        do { try register(target) } catch { try? FileManager.default.removeItem(at: directory); throw error }
        return target
    }

    func importFileAsync(_ source: URL) async throws -> URL {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = directory.appendingPathComponent(source.lastPathComponent)
        var committed = false
        defer { if !committed { try? FileManager.default.removeItem(at: directory) } }
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let bytes = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let free = try directory.deletingLastPathComponent().deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
            guard bytes > 0, free > 50_000_000, Int64(bytes) < free - 50_000_000 else { throw CameraError.message("空间不足或导入文件为空，原文件保留。") }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: target)
            guard (try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) == bytes else { throw CameraError.message("导入副本大小不一致，尚未加入素材库。") }
        }.value
        try Task.checkCancellation()
        try register(target); committed = true
        return target
    }

    @discardableResult func update(_ record: LocalPhotoRecord, preservingCloudVersion: Bool = false) -> Bool {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return false }
        let previous = records[index]
        var updated = record
        if !preservingCloudVersion { updated.cloudRevision = nil }
        records[index] = updated
        do { try persist(); error = nil; return true } catch { records[index] = previous; self.error = error.localizedDescription; return false }
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: manifest, options: .atomic)
    }
}

enum PhotoColorPipeline {
    static func apply(_ original: CIImage, lut: CameraLUT?, settings: PhotoEditSettings, isRenderedInput: Bool = false) throws -> CIImage {
        guard settings.pipelineVersion == nil || settings.pipelineVersion == 1 else { throw CameraError.message("此编辑使用的处理版本暂不可用，原片已保留。") }
        guard settings.intensity.isFinite, (0...1).contains(settings.intensity), settings.exposure.isFinite, (-3...3).contains(settings.exposure),
              settings.grain.isFinite, (0...1).contains(settings.grain), settings.halation.isFinite, (0...1).contains(settings.halation),
              (0...30000).contains(settings.maximumDimension), settings.watermark.count <= 100,
              ["无", "暖调负片", "清透正片", "银盐黑白"].contains(settings.film), ["标准", "柔和哑光"].contains(settings.paper),
              ["JPEG", "HEIF", "TIFF"].contains(settings.outputFormat) else { throw CameraError.message("编辑参数超出当前处理范围，请核对后导出。") }
        if settings.lutID != "original" && settings.intensity > 0 && lut == nil { throw CameraError.message("这份编辑所需的 LUT 尚未恢复，未改用其他效果导出。") }
        if let signature = settings.lutSignature, settings.intensity > 0, settings.lutID != "original", lut?.signature != signature {
            throw CameraError.message("当前 LUT 与这份编辑保存的资源版本不一致，请导入对应 LUT 或主动从原片新建编辑。")
        }
        var output = original.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: settings.exposure])
        if let lut, settings.intensity > 0 {
            var input = output
            if isRenderedInput, settings.adaptLUTForJPEG == true {
                input = try lut.preparingJPEGInput(input)
            }
            let scale = (0..<3).map { CGFloat(1 / (lut.domainMax[$0] - lut.domainMin[$0])) }
            let normalized = input.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: scale[0], y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: scale[1], z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: scale[2], w: 0),
                "inputBiasVector": CIVector(x: -CGFloat(lut.domainMin[0]) * scale[0], y: -CGFloat(lut.domainMin[1]) * scale[1], z: -CGFloat(lut.domainMin[2]) * scale[2], w: 0)
            ]).applyingFilter("CIColorClamp")
            guard let cube = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
                kCIInputImageKey: normalized, "inputCubeDimension": lut.dimension, "inputCubeData": lut.data,
                "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!
            ])?.outputImage else { throw CameraError.message("当前 LUT 无法渲染。") }
            output = output.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: cube, kCIInputTimeKey: settings.intensity])
        }
        switch settings.film {
        case "暖调负片":
            output = output.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.86, kCIInputContrastKey: 0.94])
                .applyingFilter("CITemperatureAndTint", parameters: ["inputNeutral": CIVector(x: 6500, y: 0), "inputTargetNeutral": CIVector(x: 6100, y: 4)])
        case "清透正片": output = output.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.12, kCIInputContrastKey: 1.08])
        case "银盐黑白": output = output.applyingFilter("CIPhotoEffectNoir")
        default: break
        }
        if settings.paper == "柔和哑光" {
            output = output.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 0.9, kCIInputBrightnessKey: 0.025])
        }
        if settings.halation > 0 {
            let highlights = output.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.8])
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1, original.extent.width / 600)])
                .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: settings.halation * 0.18, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0)])
            output = highlights.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: output]).cropped(to: original.extent)
        }
        if settings.grain > 0 {
            let size = 256
            var state = settings.grainSeed
            var pixels = [UInt8](repeating: 255, count: size * size * 4)
            for index in 0..<(size * size) {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let gray = UInt8((state >> 32) & 255)
                pixels[index * 4] = gray; pixels[index * 4 + 1] = gray; pixels[index * 4 + 2] = gray
            }
            let bytes = Data(pixels)
            if let provider = CGDataProvider(data: bytes as CFData), let cg = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
                let amount = settings.grain * 0.07
                let noise = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: original.extent.width / 1600, y: original.extent.width / 1600))
                    .applyingFilter("CIAffineTile")
                let grain = noise.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: amount, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: amount, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: amount, w: 0),
                    "inputBiasVector": CIVector(x: -amount / 2, y: -amount / 2, z: -amount / 2, w: 0)
                ]).cropped(to: original.extent)
                output = grain.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: output]).cropped(to: original.extent)
            }
        }
        if settings.border {
            let margin = max(1, original.extent.width * 0.035)
            let extent = original.extent.insetBy(dx: -margin, dy: -margin)
            output = output.composited(over: CIImage(color: CIColor(red: 0.97, green: 0.96, blue: 0.93)).cropped(to: extent))
        }
        if !settings.watermark.isEmpty {
            let fontSize = max(8, output.extent.width * 0.022)
            let font = CTFontCreateWithName("HelveticaNeue" as CFString, fontSize, nil)
            let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 0.9)]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(settings.watermark.prefix(100)), attributes: attributes) as CFAttributedString)
            let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
            let padding = fontSize * 0.5
            let width = Int(ceil(min(output.extent.width, bounds.width + padding * 2)))
            let height = Int(ceil(fontSize * 2))
            if width > 0, height > 0,
               let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                context.setFillColor(CGColor(gray: 0, alpha: 0.35)); context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
                context.textPosition = CGPoint(x: padding, y: fontSize * 0.5)
                CTLineDraw(line, context)
                if let cg = context.makeImage() {
                    let margin = output.extent.width * 0.025
                    let mark = CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: output.extent.maxX - CGFloat(width) - margin, y: output.extent.minY + margin))
                    output = mark.composited(over: output)
                }
            }
        }
        return output
    }
}

struct PhotoLUTThumbnailResult: Sendable {
    var frames: [String: CameraLUTRenderedFrame] = [:]
    var failedIDs: Set<String> = []
}

actor PhotoProcessor {
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private lazy var context = CIContext(options: [.workingColorSpace: space, .outputColorSpace: space, .cacheIntermediates: false])

    private func source(_ url: URL, preview: Bool, maxPixelSize: Int = 1600) throws -> CIImage {
        if CameraPhoto(url: url).isRAW {
            guard let raw = CIRAWFilter(imageURL: url, options: nil) else { throw CameraError.message("系统不支持此 RAW 的真实解码，请保留原片或使用相机 JPEG。") }
            raw.isDraftModeEnabled = false
            if preview { raw.scaleFactor = Float(min(1, CGFloat(maxPixelSize) / max(raw.nativeSize.width, raw.nativeSize.height))) }
            guard let output = raw.outputImage else { throw CameraError.message("RAW 解码失败；未使用嵌入预览代替原片冲洗。") }
            return output
        }
        if preview, let image = CameraPhotoContent.preview(file: url, maxPixelSize: maxPixelSize), let cg = image.cgImage {
            return CIImage(cgImage: cg)
        }
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { throw CameraError.message("无法解码所选照片。") }
        return image
    }

    func preview(_ url: URL, lut: CameraLUT?, settings: PhotoEditSettings) throws -> CameraLUTRenderedFrame {
        try Task.checkCancellation()
        let output = try PhotoColorPipeline.apply(source(url, preview: true), lut: lut, settings: settings,
                                                 isRenderedInput: !CameraPhoto(url: url).isRAW)
        guard let cg = context.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: space) else { throw CameraError.message("照片预览渲染失败。") }
        try Task.checkCancellation()
        return CameraLUTRenderedFrame(image: UIImage(cgImage: cg))
    }

    func lutThumbnails(_ url: URL, luts: [CameraLUT], settings: PhotoEditSettings) throws -> PhotoLUTThumbnailResult {
        try Task.checkCancellation()
        let input = try source(url, preview: true, maxPixelSize: 240)
        var result = PhotoLUTThumbnailResult()
        let variants: [CameraLUT?] = [nil] + luts.map { Optional.some($0) }
        for lut in variants {
            try Task.checkCancellation()
            let id = lut?.id ?? "original"
            do {
                var configuration = settings
                configuration.lutID = id; configuration.lutSignature = lut?.signature; configuration.lutName = lut?.name
                let output = try PhotoColorPipeline.apply(input, lut: lut, settings: configuration,
                                                         isRenderedInput: !CameraPhoto(url: url).isRAW)
                guard let image = context.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: space) else { throw CameraError.message("LUT 小预览生成失败。") }
                try Task.checkCancellation()
                result.frames[id] = CameraLUTRenderedFrame(image: UIImage(cgImage: image))
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                result.failedIDs.insert(id)
            }
        }
        return result
    }

    func export(_ url: URL, lut: CameraLUT?, settings: PhotoEditSettings) throws -> URL {
        try Task.checkCancellation()
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("PhotoEdits", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let free = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard free > 150_000_000 else { throw CameraError.message("手机空间不足，请清理空间后导出。") }
        let ext = ["JPEG": "jpg", "HEIF": "heic", "TIFF": "tiff"][settings.outputFormat] ?? "jpg"
        let target = directory.appendingPathComponent(UUID().uuidString + "." + ext)
        let temporary = directory.appendingPathComponent(UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        var output = try PhotoColorPipeline.apply(source(url, preview: false), lut: lut, settings: settings,
                                                 isRenderedInput: !CameraPhoto(url: url).isRAW)
        if settings.maximumDimension > 0 {
            let scale = min(1, CGFloat(settings.maximumDimension) / max(output.extent.width, output.extent.height))
            output = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let width = ceil(output.extent.width), height = ceil(output.extent.height)
        guard width.isFinite, height.isFinite, width > 0, height > 0, width * height < Double(Int64.max / 8) else {
            throw CameraError.message("导出尺寸无效，原文件保留。")
        }
        let required = max(Int64(150_000_000), Int64(width * height * 4) + 20_000_000)
        guard free > required else { throw CameraError.message("当前尺寸的处理副本所需空间不足，请降低导出尺寸或清理空间。") }
        try Task.checkCancellation()
        switch settings.outputFormat {
        case "HEIF": try context.writeHEIFRepresentation(of: output, to: temporary, format: .RGBA8, colorSpace: space, options: [:])
        case "TIFF": try context.writeTIFFRepresentation(of: output, to: temporary, format: .RGBA8, colorSpace: space, options: [:])
        default: try context.writeJPEGRepresentation(of: output, to: temporary, colorSpace: space, options: [:])
        }
        try Task.checkCancellation()
        guard (try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0,
              let encoded = CGImageSourceCreateWithURL(temporary as CFURL, nil), CGImageSourceGetStatus(encoded) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(encoded, 0, nil) as? [String: Any],
              let encodedWidth = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue,
              let encodedHeight = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue,
              abs(encodedWidth - width) <= 1, abs(encodedHeight - height) <= 1 else {
            throw CameraError.message("成片文件未完整写入或尺寸不一致，原文件保留。")
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temporary, to: target)
        return target
    }
}

struct PhotoDarkroomView: View {
    @ObserveInjection var inject

    var initialURL: URL? = nil
    var filmMode = false
    var initialEdit: PhotoEditSettings? = nil
    var embedded = false
    @StateObject private var luts = CameraLUTStore(namespace: "photo")
    @ObservedObject private var library = LocalPhotoLibrary.shared
    @State private var picker: PhotosPickerItem?
    @State private var showingPhotoPicker = false
    @State private var pendingPicker: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var sourceError: String?
    @State private var previewError: String?
    @State private var lutThumbnails: [String: UIImage] = [:]
    @State private var failedThumbnails: Set<String> = []
    @State private var thumbnailSource: URL?
    @State private var sourceURL: URL?
    @State private var settings = PhotoEditSettings()
    @State private var preview: UIImage?
    @State private var original: UIImage?
    @State private var compare = false
    @State private var importing = false
    @State private var busy = false
    @State private var actionTask: Task<Void, Never>?
    @State private var actionID = UUID()
    @State private var actionLabel = ""
    @State private var photosTransactionSubmitted = false
    @State private var savedPhotos: Set<URL> = []
    @State private var message: String?
    @State private var exportedURL: URL?
    @State private var previewBusy = false
    @State private var previewTicket = UUID()
    @State private var initialized = false
    @State private var displayedSource: URL?
    @State private var restoredLUTID: String?
    @State private var restoredLUTSignature: String?
    private let processor = PhotoProcessor()
    private let thumbnailProcessor = PhotoProcessor()
    private var sampleURL: URL? { Bundle.main.url(forResource: "LUTPreviewSample", withExtension: "png") }
    private var isSamplePhoto: Bool { sourceURL != nil && sourceURL == sampleURL }
    private var thumbnailID: String {
        (sourceURL?.absoluteString ?? "") + luts.libraryVersion.uuidString + String(luts.intensity) + String(describing: settings)
    }
    private var thumbnailSettings: PhotoEditSettings {
        var value = settings; value.intensity = luts.intensity; value.lutID = "original"; value.lutSignature = nil
        return value
    }

    private var editID: String { (sourceURL?.absoluteString ?? "") + String(describing: settings) + String(describing: luts.selection) }

    var body: some View {
        Group {
            if embedded { workspace }
            else { ScrollView { workspace.padding(.bottom, AppStyle.scrollBottomPadding) } }
        }
        .background(AppStyle.canvas)
        .navigationTitle(filmMode ? "胶片暗房" : "照片 LUT 调色")
        .task {
            guard !initialized else { return }
            if initialEdit == nil, sourceURL == nil { sourceURL = initialURL ?? (filmMode ? nil : sampleURL) }
            await luts.loadIfNeeded()
            guard !Task.isCancelled else { return }
            if let initialEdit {
                settings = initialEdit; restoredLUTID = initialEdit.lutID; restoredLUTSignature = initialEdit.lutSignature
                luts.selectedID = initialEdit.lutID; luts.intensity = initialEdit.intensity
            }
            if sourceURL == nil { sourceURL = initialURL ?? (filmMode ? nil : sampleURL) }
            initialized = true
        }
        .onChange(of: luts.selectedID) { _, value in if value != restoredLUTID { restoredLUTID = nil; restoredLUTSignature = nil } }
        .onChange(of: luts.selection) { _, _ in compare = false }
        .task(id: editID) {
            guard let sourceURL else { return }
            let ticket = UUID(); previewTicket = ticket; previewBusy = true; previewError = nil; exportedURL = nil
            if displayedSource != sourceURL { displayedSource = sourceURL; original = nil; preview = nil; compare = false }
            defer { if previewTicket == ticket { previewBusy = false } }
            do {
                let configuration = currentSettings
                let plain = try await processor.preview(sourceURL, lut: nil, settings: PhotoEditSettings())
                try Task.checkCancellation()
                guard previewTicket == ticket else { return }
                original = plain.image
                let result = try await processor.preview(sourceURL, lut: luts.selectedLUT, settings: configuration)
                try Task.checkCancellation()
                guard previewTicket == ticket else { return }
                preview = result.image; message = nil
            } catch { if !Task.isCancelled && previewTicket == ticket { preview = nil; previewError = error.localizedDescription; message = error.localizedDescription } }
        }
        .task(id: thumbnailID) {
            guard let file = sourceURL else { lutThumbnails = [:]; failedThumbnails = []; thumbnailSource = nil; return }
            do {
                let result = try await thumbnailProcessor.lutThumbnails(file, luts: luts.luts, settings: thumbnailSettings)
                try Task.checkCancellation()
                guard sourceURL == file else { return }
                thumbnailSource = file; lutThumbnails = result.frames.mapValues { $0.image }; failedThumbnails = result.failedIDs
            } catch {
                guard !Task.isCancelled, sourceURL == file else { return }
                thumbnailSource = file; lutThumbnails = [:]; failedThumbnails = Set(luts.luts.map(\.id) + ["original"])
            }
        }
        .photosPicker(isPresented: $showingPhotoPicker, selection: $picker, matching: .images, preferredItemEncoding: .current)
        .onChange(of: picker) { _, item in
            guard let item else { return }
            pendingPicker = item
            if !showingPhotoPicker { importPendingPhoto() }
        }
        .onChange(of: showingPhotoPicker) { _, showing in
            if !showing { importPendingPhoto() }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image, .rawImage]) { result in
            do {
                let url = try result.get()
                beginSourceImport { try await library.importFileAsync(url) }
            } catch { sourceError = error.localizedDescription; message = error.localizedDescription }
        }
        .onDisappear {
            if !showingPhotoPicker && !importing { actionTask?.cancel() }
        }
        .enableInjection()
    }

    @MainActor private func importPendingPhoto() {
        guard !busy, let item = pendingPicker else { return }
        pendingPicker = nil
        beginSourceImport {
            guard let imported = try await item.loadTransferable(type: ImportedPhoto.self) else {
                throw CameraError.message("系统未返回可导入的照片文件，请重选照片或通过「导入原文件」选择。")
            }
            defer { try? FileManager.default.removeItem(at: imported.url.deletingLastPathComponent()) }
            try Task.checkCancellation()
            return try await library.importFileAsync(imported.url)
        }
    }

    @MainActor private func beginSourceImport(_ operation: @escaping @MainActor () async throws -> URL) {
        guard !busy else { return }
        loadingPhoto = true; sourceError = nil
        beginAction("正在载入所选照片…") {
            defer { loadingPhoto = false }
            do {
                let file = try await operation()
                try Task.checkCancellation()
                previewBusy = true; compare = false
                sourceURL = file
                message = "原文件已保存在本地素材。"
            } catch {
                let detail = Task.isCancelled ? "已取消载入照片，原文件保留。" : error.localizedDescription
                sourceError = detail; message = detail
            }
        }
    }

    private var workspace: some View {
            VStack(spacing: 12) {
                previewPanel
                HStack(spacing: 12) {
                    Menu {
                        Button {
                            picker = nil; pendingPicker = nil; showingPhotoPicker = true
                        } label: { Label("手机相册", systemImage: "photo") }
                        Button { importing = true } label: { Label("导入原文件", systemImage: "folder") }
                        if !filmMode, !isSamplePhoto, let sampleURL {
                            Button {
                                sourceError = nil; previewError = nil; compare = false; sourceURL = sampleURL
                            } label: { Label("使用示例图", systemImage: "photo.on.rectangle") }
                        }
                    } label: {
                        Label("换照片", systemImage: "photo.badge.plus")
                            .font(.subheadline.weight(.medium)).lineLimit(1)
                            .frame(minHeight: 44)
                    }
                    Spacer(minLength: 0)
                    if sourceURL != nil {
                        Button { compare.toggle() } label: {
                            Label(compare ? "返回效果" : "对比原图", systemImage: "circle.lefthalf.filled")
                                .font(.subheadline.weight(.medium)).lineLimit(1)
                                .foregroundStyle(compare ? AppStyle.accent : Color.primary)
                                .padding(.horizontal, 12).frame(minHeight: 44)
                                .background(compare ? AppStyle.accent.opacity(0.1) : AppStyle.surface, in: Capsule())
                        }
                        .accessibilityAddTraits(compare ? .isSelected : [])
                    }
                }.buttonStyle(.plain).disabled(busy)
                if initialEdit != nil {
                    Text("已载入保存的编辑参数，继续处理仍生成独立的新副本。").font(.caption).foregroundStyle(.secondary)
                    Button("从原片重新开始本版本编辑") {
                        settings = PhotoEditSettings(); restoredLUTID = nil; restoredLUTSignature = nil; luts.selectedID = "original"; luts.intensity = 1
                    }.disabled(busy)
                }
                AppCard {
                    VStack(spacing: 14) {
                        CameraLUTControls(store: luts,
                            previewThumbnails: thumbnailSource == sourceURL ? lutThumbnails : [:],
                            failedPreviews: thumbnailSource == sourceURL ? failedThumbnails : [], showPreviews: sourceURL != nil)
                        LabeledContent("曝光", value: String(format: "%+.1f EV", settings.exposure))
                        Slider(value: $settings.exposure, in: -3...3, step: 0.1)
                        if filmMode {
                            Picker("胶片", selection: $settings.film) { ForEach(["无", "暖调负片", "清透正片", "银盐黑白"], id: \.self) { Text($0) } }
                            Picker("相纸", selection: $settings.paper) { ForEach(["标准", "柔和哑光"], id: \.self) { Text($0) } }
                            Text("颗粒"); Slider(value: $settings.grain, in: 0...1)
                            Text("光晕"); Slider(value: $settings.halation, in: 0...1)
                            Toggle("相纸边框", isOn: $settings.border)
                            Text("原创色彩与质感模拟；RAW 使用系统真实解码，支持范围取决于文件和 iOS。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        TextField("成片水印（可选，最多 100 字）", text: $settings.watermark).textFieldStyle(.roundedBorder)
                        Picker("导出格式", selection: $settings.outputFormat) { ForEach(["JPEG", "HEIF", "TIFF"], id: \.self) { Text($0) } }
                        Picker("导出长边", selection: $settings.maximumDimension) {
                            Text("原始尺寸").tag(0)
                            ForEach([2048, 4096, 6000], id: \.self) { Text("\($0) px").tag($0) }
                        }
                        Text("生成 sRGB 处理副本，原文件独立保留。LUT 输入需匹配照片的色彩；Log LUT 不适合直接处理普通 JPEG。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.disabled(busy)
                if let message { Text(message).font(.footnote).textSelection(.enabled) }
                if busy || previewBusy { ProgressView() }
                if busy {
                    Text(actionLabel).font(.caption).foregroundStyle(.secondary)
                    if !photosTransactionSubmitted {
                        Button("取消当前操作") { actionTask?.cancel(); message = "已请求取消，正在等待当前文件操作结束；原文件保留。" }
                    } else {
                        Text("保存请求已交给系统照片，完成结果以系统返回为准。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button("导出处理副本") { beginAction("正在生成处理副本…") { await export() } }
                    .buttonStyle(AppPrimaryButtonStyle()).disabled(sourceURL == nil || preview == nil || busy || previewBusy)
                if let exportedURL {
                    ShareLink(item: exportedURL) { Label("分享成片文件", systemImage: "square.and.arrow.up") }
                    Button(savedPhotos.contains(exportedURL) ? "已保存到系统照片" : "保存成片到系统照片") {
                        beginAction("正在保存到系统照片…") { await savePhotos(exportedURL) }
                    }.buttonStyle(.bordered).disabled(busy || savedPhotos.contains(exportedURL))
                }
            }.padding(embedded ? 0 : 16)
    }

    private var displayedPreview: UIImage? { compare || preview == nil ? original : preview }

    private var previewPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                if let image = displayedPreview {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if loadingPhoto {
                    ProgressView("正在载入所选照片…")
                } else if let sourceError {
                    ContentUnavailableView("照片载入失败", systemImage: "exclamationmark.triangle", description: Text(sourceError))
                } else if sourceURL == nil {
                    ContentUnavailableView("选择照片预览 LUT", systemImage: "photo", description: Text("先从手机相册或文件选择照片，再点下方 LUT 查看实时效果。"))
                } else if previewBusy {
                    ProgressView("正在生成 LUT 预览…")
                } else {
                    ContentUnavailableView("预览暂不可用", systemImage: "exclamationmark.triangle", description: Text(previewError ?? "请重新选择照片或 LUT。"))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: embedded ? 220 : 260)
            .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 16))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                if displayedPreview != nil && (loadingPhoto || previewBusy) {
                    ProgressView(loadingPhoto ? "正在载入所选照片…" : "正在更新 LUT 预览…")
                        .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            if sourceURL != nil {
                HStack(spacing: 8) {
                    Text(previewCaption).font(.caption.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    if isSamplePhoto { Text("示例照片").font(.caption2).foregroundStyle(.secondary) }
                }
            }
            if displayedPreview != nil, let sourceError { Text(sourceError).font(.footnote).foregroundStyle(.red) }
            if let previewError { Text("LUT 预览失败：" + previewError).font(.footnote).foregroundStyle(.red) }
        }
    }
    private var previewCaption: String {
        if loadingPhoto { return "正在载入照片" }
        if previewBusy { return "正在生成 LUT 预览" }
        if compare { return "原片" }
        if preview == nil { return "原片 · LUT 预览未生成" }
        return "LUT 预览 · " + (luts.selectedLUT?.displayName ?? "原画")
    }

    @MainActor private func beginAction(_ label: String, operation: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        let ticket = UUID(); actionID = ticket; actionLabel = label; busy = true
        actionTask = Task {
            defer { if actionID == ticket { busy = false; actionTask = nil; actionLabel = "" } }
            await operation()
        }
    }

    private var currentSettings: PhotoEditSettings {
        var value = settings; value.lutID = luts.selectedID; value.intensity = luts.intensity
        value.lutName = luts.selectedLUT?.displayName ?? settings.lutName; value.lutInput = luts.metadata[luts.selectedID]?.input ?? settings.lutInput
        value.lutSignature = restoredLUTID == luts.selectedID ? (restoredLUTSignature ?? luts.selectedLUT?.signature) : luts.selectedLUT?.signature
        return value
    }

    @MainActor private func export() async {
        guard let sourceURL else { return }
        do {
            let configuration = currentSettings
            let selectedLUT = luts.selectedLUT
            let originalURL: URL
            if isSamplePhoto { originalURL = try await library.importFileAsync(sourceURL) }
            else { originalURL = sourceURL }
            try Task.checkCancellation()
            let url = try await processor.export(originalURL, lut: selectedLUT, settings: configuration)
            var committed = false
            defer { if !committed { try? FileManager.default.removeItem(at: url) } }
            try Task.checkCancellation()
            try library.register(url, original: originalURL, edit: configuration)
            committed = true
            exportedURL = url; message = "处理副本已保存在本地素材。"
        } catch { message = Task.isCancelled ? "已取消生成处理副本，原文件保留。" : error.localizedDescription }
    }

    @MainActor private func savePhotos(_ url: URL) async {
        guard !savedPhotos.contains(url) else { return }
        defer { photosTransactionSubmitted = false }
        do {
            let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard permission == .authorized || permission == .limited else { throw CameraError.message("请在系统设置中允许添加照片，成片仍保留在本地。") }
            try Task.checkCancellation()
            guard FileManager.default.fileExists(atPath: url.path) else { throw CameraError.message("本地成片已不存在，请重新导出。") }
            photosTransactionSubmitted = true
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = url.lastPathComponent; options.shouldMoveFile = false
                request.addResource(with: .photo, fileURL: url, options: options)
            }
            savedPhotos.insert(url)
            message = "成片已保存到系统照片。"
        } catch { message = Task.isCancelled && !photosTransactionSubmitted ? "已取消保存请求，成片仍保留在本地。" : error.localizedDescription }
    }
}
