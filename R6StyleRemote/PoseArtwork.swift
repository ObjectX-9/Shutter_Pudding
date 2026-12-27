import SwiftUI
import Vision
import CoreImage
import CoreVideo
import ImageIO

struct PoseArtworkDescriptor: Decodable, Sendable {
    let id: String
    let name: String
    let instruction: String
    let category: String?
    let path: String
    let photoRect: [CGFloat]
    let scene: String
    let sceneIntent: String
    let suggestedCompositionID: String
    let order: Int
    let revision: String
}

enum PoseArtworkCatalog {
    static let entries: [String: PoseArtworkDescriptor] = {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "PosePhotography"),
              let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([PoseArtworkDescriptor].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    }()
}

struct PoseReferenceGeometry: Codable, Sendable {
    let bounds: CGRect
    let joints: [PoseGuideJoint: CGPoint]
}

final class PoseReferenceRegistry: @unchecked Sendable {
    static let shared = PoseReferenceRegistry()
    private let lock = NSLock()
    private var values: [String: PoseReferenceGeometry] = [:]

    func geometry(for id: String) -> PoseReferenceGeometry? {
        lock.lock(); defer { lock.unlock() }
        return values[id]
    }

    func set(_ geometry: PoseReferenceGeometry, for id: String) {
        lock.lock(); defer { lock.unlock() }
        values[id] = geometry
    }
}

final class PoseArtwork: @unchecked Sendable {
    let lineArt: UIImage
    let geometry: PoseReferenceGeometry

    init(lineArt: UIImage, geometry: PoseReferenceGeometry) {
        self.lineArt = lineArt; self.geometry = geometry
    }
}

struct PoseReferencePhoto: @unchecked Sendable {
    let image: UIImage
}

actor PoseArtworkCache {
    static let shared = PoseArtworkCache()
    private let artworkCache = NSCache<NSString, PoseArtwork>()
    private let photoCache = NSCache<NSString, UIImage>()
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private lazy var context = CIContext(options: [.workingColorSpace: colorSpace, .outputColorSpace: colorSpace, .cacheIntermediates: false])

    init() {
        artworkCache.countLimit = 6; artworkCache.totalCostLimit = 40 * 1024 * 1024
        photoCache.countLimit = 8; photoCache.totalCostLimit = 30 * 1024 * 1024
    }

    private func source(_ id: String) -> CGImage? {
        guard let entry = PoseArtworkCatalog.entries[id], entry.photoRect.count == 4,
              let url = Bundle.main.resourceURL?.appendingPathComponent("PosePhotography", isDirectory: true).appendingPathComponent(entry.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary) else { return nil }
        let region = CGRect(x: entry.photoRect[0] * CGFloat(image.width), y: entry.photoRect[1] * CGFloat(image.height),
                            width: entry.photoRect[2] * CGFloat(image.width), height: entry.photoRect[3] * CGFloat(image.height))
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !region.isNull, region.width > 0, region.height > 0 else { return nil }
        return image.cropping(to: region)
    }

    func photo(for id: String) -> PoseReferencePhoto? {
        if let image = photoCache.object(forKey: id as NSString) { return .init(image: image) }
        guard let cg = source(id) else { return nil }
        let image = UIImage(cgImage: cg).preparingThumbnail(of: CGSize(width: 300, height: 450)) ?? UIImage(cgImage: cg)
        photoCache.setObject(image, forKey: id as NSString, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
        return .init(image: image)
    }

    private func cacheDirectory() -> URL? {
        guard let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let url = base.appendingPathComponent("PoseLineArt-v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func cacheKey(for id: String) -> String {
        id + "-" + (PoseArtworkCatalog.entries[id]?.revision ?? "original")
    }

    func artwork(for id: String) -> PoseArtwork? {
        guard !Task.isCancelled else { return nil }
        let cacheKey = cacheKey(for: id)
        if let cached = artworkCache.object(forKey: cacheKey as NSString) { return cached }
        let directory = cacheDirectory()
        if let directory,
           let image = UIImage(contentsOfFile: directory.appendingPathComponent(cacheKey + ".png").path),
           let data = try? Data(contentsOf: directory.appendingPathComponent(cacheKey + ".json")),
           let geometry = try? JSONDecoder().decode(PoseReferenceGeometry.self, from: data) {
            return remember(image, geometry: geometry, id: id)
        }
        guard let photo = source(id) else { return nil }
        do {
            let segmentation = VNGeneratePersonSegmentationRequest()
            segmentation.qualityLevel = .accurate
            segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
            let body = VNDetectHumanBodyPoseRequest()
            try VNImageRequestHandler(cgImage: photo, options: [:]).perform([segmentation, body])
            guard !Task.isCancelled else { return nil }
            guard let buffer = segmentation.results?.first?.pixelBuffer,
                  let crop = personBounds(buffer, imageSize: CGSize(width: CGFloat(photo.width), height: CGFloat(photo.height))) else { return nil }
            let original = CIImage(cgImage: photo)
            let maskImage = CIImage(cvPixelBuffer: buffer)
            let mask = maskImage.transformed(by: CGAffineTransform(scaleX: original.extent.width / maskImage.extent.width,
                                                                   y: original.extent.height / maskImage.extent.height))
                .cropped(to: original.extent)
            let black = CIImage(color: .black).cropped(to: original.extent)
            let smooth = original.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.08, "inputSharpness": 0.5])
            let details = smooth.applyingFilter("CILineOverlay", parameters: [
                "inputNRNoiseLevel": 0.08, "inputNRSharpness": 0.6,
                "inputEdgeIntensity": 1.0, "inputThreshold": 0.12, "inputContrast": 35.0
            ]).applyingFilter("CIColorInvert")
            let inside = mask.applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: 1.5])
            let innerLines = details.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: black, kCIInputMaskImageKey: inside
            ])
            let outside = mask.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 1.2])
            let silhouette = outside.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: inside])
            // MaskToAlpha produces white strokes with transparent interiors and background.
            let lines = silhouette.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: innerLines])
                .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 0.65])
                .applyingFilter("CIMaskToAlpha").cropped(to: original.extent)
            guard let rendered = context.createCGImage(lines, from: original.extent, format: .RGBA8, colorSpace: colorSpace),
                  let cropped = rendered.cropping(to: crop) else { return nil }
            let image = UIImage(cgImage: cropped)
            let geometry = referenceGeometry(body.results?.first, crop: crop, imageSize: original.extent.size)
            if let directory {
                try? image.pngData()?.write(to: directory.appendingPathComponent(cacheKey + ".png"), options: .atomic)
                if let data = try? JSONEncoder().encode(geometry) { try? data.write(to: directory.appendingPathComponent(cacheKey + ".json"), options: .atomic) }
            }
            return remember(image, geometry: geometry, id: id)
        } catch { return nil }
    }

    private func remember(_ image: UIImage, geometry: PoseReferenceGeometry, id: String) -> PoseArtwork {
        let artwork = PoseArtwork(lineArt: image, geometry: geometry)
        PoseReferenceRegistry.shared.set(geometry, for: id)
        artworkCache.setObject(artwork, forKey: cacheKey(for: id) as NSString, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
        return artwork
    }

    private func personBounds(_ buffer: CVPixelBuffer, imageSize: CGSize) -> CGRect? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in 0..<height {
            for x in 0..<width where bytes[y * rowBytes + x] >= 128 {
                minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let scaleX = imageSize.width / CGFloat(width), scaleY = imageSize.height / CGFloat(height)
        return CGRect(x: CGFloat(minX) * scaleX, y: CGFloat(minY) * scaleY,
                      width: CGFloat(maxX - minX + 1) * scaleX, height: CGFloat(maxY - minY + 1) * scaleY)
            .insetBy(dx: -5, dy: -5).integral.intersection(CGRect(origin: .zero, size: imageSize))
    }

    private func referenceGeometry(_ observation: VNHumanBodyPoseObservation?, crop: CGRect, imageSize: CGSize) -> PoseReferenceGeometry {
        let mapping: [(VNHumanBodyPoseObservation.JointName, PoseGuideJoint)] = [
            (.nose, .nose), (.neck, .neck), (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder),
            (.leftElbow, .leftElbow), (.rightElbow, .rightElbow), (.leftWrist, .leftWrist), (.rightWrist, .rightWrist),
            (.leftHip, .leftHip), (.rightHip, .rightHip), (.leftKnee, .leftKnee), (.rightKnee, .rightKnee),
            (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle)
        ]
        let recognized = try? observation?.recognizedPoints(.all)
        var joints: [PoseGuideJoint: CGPoint] = [:]
        for (key, joint) in mapping {
            guard let point = recognized?[key], point.confidence >= 0.3 else { continue }
            joints[joint] = CGPoint(x: (point.location.x * imageSize.width - crop.minX) / crop.height,
                                   y: ((1 - point.location.y) * imageSize.height - crop.minY) / crop.height)
        }
        if let left = joints[.leftShoulder], let right = joints[.rightShoulder], left.x > right.x {
            for (left, right) in PoseGuideJoint.sidePairs {
                let previous = joints[left]; joints[left] = joints[right]; joints[right] = previous
            }
        }
        return .init(bounds: CGRect(x: 0, y: 0, width: crop.width / crop.height, height: 1), joints: joints)
    }
}

struct PoseArtworkThumbnail: View {
    let poseID: String
    @State private var photo: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                AppStyle.inset
                if let photo {
                    Image(uiImage: photo).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                } else { ProgressView().controlSize(.small) }
            }
        }
        .clipped()
        .task(id: poseID) {
            photo = nil
            let id = poseID
            let result = await PoseArtworkCache.shared.photo(for: id)
            guard !Task.isCancelled, poseID == id else { return }
            photo = result?.image
        }
    }
}

struct PoseArtworkRibbon: View {
    @Binding var configuration: PoseGuideConfiguration
    var compact = false
    @State private var scene = "艺术中心"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("场景姿势").font(.caption.weight(.semibold))
                Spacer()
                Picker("拍摄场景", selection: $scene) {
                    ForEach(PoseGuideTemplate.scenes, id: \.self) { Text($0).tag($0) }
                }.pickerStyle(.menu).font(.caption)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 9) {
                    ForEach(PoseGuideTemplate.library.filter { $0.scene == scene }) { pose in
                        Button { configuration.selectTemplate(pose) } label: {
                            VStack(spacing: 5) {
                                PoseArtworkThumbnail(poseID: pose.id)
                                    .frame(width: compact ? 62 : 82, height: compact ? 88 : 118)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(configuration.templateID == pose.id ? Color.white : .clear, lineWidth: 2))
                                Text(pose.name).font(.caption2).lineLimit(1).frame(width: compact ? 62 : 82)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(pose.name)，\(pose.instruction)")
                        .accessibilityAddTraits(configuration.templateID == pose.id ? .isSelected : [])
                    }
                }
            }
            if !compact { Text("AI 生成姿势示例 · 选择照片后显示对应白色线稿").font(.caption2).foregroundStyle(.secondary) }
        }
        .onAppear { scene = configuration.template.scene }
        .onChange(of: configuration.templateID) { _, _ in scene = configuration.template.scene }
    }
}
