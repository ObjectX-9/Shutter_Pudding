import SwiftUI
import CoreImage
import UniformTypeIdentifiers
import CryptoKit

enum CameraLUTCategory: String, CaseIterable, Identifiable {
    case all = "全部"
    case portrait = "人像柔和"
    case cinematic = "电影色调"
    case fresh = "清新通透"
    case vintage = "复古褪色"
    case cool = "清冷氛围"
    case vivid = "风光鲜彩"
    case colorNegative = "彩色负片"
    case slide = "反转片"
    case blackAndWhite = "黑白"
    case instant = "拍立得"
    case creative = "创意风格"
    case basic = "基础调色"
    case log = "Log 专用"
    case imported = "我的导入"

    var id: String { rawValue }
}

private struct ImportedLUTStyle: Decodable {
    let name: String
    let category: String
    let originalName: String
    let source: String
    let input: String
}

private struct RicohFujiLUTEntry: Decodable, Identifiable {
    let id: String
    let name: String
    let category: String
    let path: String
    let source: String
    let input: String
    let license: String
    let noticeFiles: [String]
}

struct CameraLUT: Identifiable, Sendable {
    let id: String
    let name: String
    let dimension: Int
    let data: Data
    let domainMin: [Float]
    let domainMax: [Float]
    let isBuiltIn: Bool
    var isSlay: Bool { isBuiltIn && id.hasPrefix("builtin.slay.") }
    var isRawTherapee: Bool { isBuiltIn && id.hasPrefix("builtin.rawtherapee.") }
    fileprivate var ricohFujiEntry: RicohFujiLUTEntry? {
        guard isBuiltIn, id.hasPrefix("builtin.ricohfuji.") else { return nil }
        return Self.ricohFujiEntries.first { $0.id == id }
    }
    private static let importedStyles: [String: ImportedLUTStyle] = {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let data = try? Data(contentsOf: base.appendingPathComponent("MonitorLUTs", isDirectory: true)
                .appendingPathComponent("styles.json")),
              let styles = try? JSONDecoder().decode([String: ImportedLUTStyle].self, from: data) else { return [:] }
        return styles
    }()

    var displayName: String { builtInStyle?.name ?? Self.importedStyles[id]?.name ?? name }
    var category: CameraLUTCategory {
        builtInStyle?.category ?? Self.importedStyles[id].flatMap { CameraLUTCategory(rawValue: $0.category) }
            ?? (isBuiltIn ? .basic : .imported)
    }

    static var importedMetadata: [String: CameraLUTMetadata] {
        importedStyles.mapValues { CameraLUTMetadata(source: "原名：\($0.originalName) · \($0.source)", input: $0.input) }
    }

    private var builtInStyle: (name: String, category: CameraLUTCategory)? {
        guard isBuiltIn else { return nil }
        if let entry = ricohFujiEntry {
            return (entry.name, CameraLUTCategory(rawValue: entry.category) ?? .creative)
        }
        switch id {
        case "builtin.0": return ("暖调", .basic)
        case "builtin.1": return ("清冷", .basic)
        case "builtin.2": return ("经典黑白", .blackAndWhite)
        case "builtin.slay.slay-01-amber": return ("琥珀暖阳", .vintage)
        case "builtin.slay.slay-02-fade": return ("褪色胶片", .vintage)
        case "builtin.slay.slay-03-neon": return ("霓虹夜色", .cinematic)
        case "builtin.slay.slay-04-film": return ("经典电影", .cinematic)
        case "builtin.slay.slay-05-portrait": return ("柔和人像", .portrait)
        case "builtin.rawtherapee.rt-portra-400": return ("柯达人像 400", .portrait)
        case "builtin.rawtherapee.rt-ektar-100": return ("柯达鲜彩 100", .colorNegative)
        case "builtin.rawtherapee.rt-fuji-400h": return ("富士柔肤 400H", .portrait)
        case "builtin.rawtherapee.rt-superia-400": return ("富士日常 400", .colorNegative)
        case "builtin.rawtherapee.rt-velvia-50": return ("富士浓彩 50", .slide)
        case "builtin.rawtherapee.rt-provia-100f": return ("富士标准反转 100F", .slide)
        case "builtin.rawtherapee.rt-kodachrome-64": return ("柯达经典反转 64", .slide)
        case "builtin.rawtherapee.rt-hp5-plus-400": return ("伊尔福纪实 400", .blackAndWhite)
        case "builtin.rawtherapee.rt-tri-x-400": return ("柯达街拍黑白 400", .blackAndWhite)
        case "builtin.rawtherapee.rt-polaroid-669": return ("宝丽来拍立得 669", .instant)
        default: return nil
        }
    }

    var signature: String {
        var contents = Data()
        for number in [UInt32(dimension)] + (domainMin + domainMax).map(\.bitPattern) {
            var value = number.bigEndian
            withUnsafeBytes(of: &value) { contents.append(contentsOf: $0) }
        }
        contents.append(data)
        return SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined()
    }

    static let presets: [CameraLUT] = ["暖调", "清冷", "黑白"].enumerated().map { index, name in
        let dimension = 17
        var values: [Float] = []
        values.reserveCapacity(dimension * dimension * dimension * 4)
        // .cube and Core Image both use red-fastest, then green, then blue ordering.
        for blue in 0..<dimension {
            for green in 0..<dimension {
                for red in 0..<dimension {
                    let r = Float(red) / Float(dimension - 1)
                    let g = Float(green) / Float(dimension - 1)
                    let b = Float(blue) / Float(dimension - 1)
                    switch index {
                    case 0: values += [min(1, r * 1.04 + 0.02), min(1, g * 1.01), b * 0.94, 1]
                    case 1: values += [r * 0.94, min(1, g * 1.01), min(1, b * 1.05 + 0.015), 1]
                    default:
                        let gray = r * 0.299 + g * 0.587 + b * 0.114
                        values += [gray, gray, gray, 1]
                    }
                }
            }
        }
        return CameraLUT(id: "builtin.\(index)", name: name, dimension: dimension,
                         data: values.withUnsafeBytes { Data($0) }, domainMin: [0, 0, 0],
                         domainMax: [1, 1, 1], isBuiltIn: true)
    } + slayPresets + filmPresets + ricohFujiPresets

    private static let slayPresets: [CameraLUT] = [
        "slay-01-amber", "slay-02-fade", "slay-03-neon", "slay-04-film", "slay-05-portrait"
    ].compactMap { name in
        guard let url = Bundle.main.url(forResource: name, withExtension: "cube", subdirectory: "SlayLUTs"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? parse(data, id: "builtin.slay.\(name)", fallbackName: name, isBuiltIn: true)
    }

    static var slayMetadata: [String: CameraLUTMetadata] {
        Dictionary(uniqueKeysWithValues: slayPresets.map {
            ($0.id, CameraLUTMetadata(source: "LUTs: slay (CC BY 4.0) · slaycamera.com",
                                     input: "作者未明确标注输入色域 / 曲线，请核对素材"))
        })
    }

    private static let filmPresets: [CameraLUT] = [
        "rt-portra-400", "rt-ektar-100", "rt-fuji-400h", "rt-superia-400", "rt-velvia-50",
        "rt-provia-100f", "rt-kodachrome-64", "rt-hp5-plus-400", "rt-tri-x-400", "rt-polaroid-669"
    ].compactMap { name in
        guard let url = Bundle.main.url(forResource: name, withExtension: "cube", subdirectory: "FilmLUTs"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? parse(data, id: "builtin.rawtherapee.\(name)", fallbackName: name, isBuiltIn: true)
    }

    static var filmMetadata: [String: CameraLUTMetadata] {
        Dictionary(uniqueKeysWithValues: filmPresets.map {
            ($0.id, CameraLUTMetadata(source: "RawTherapee · Pat David, Pavlov Dmitry, Michael Ezra et al. · CC BY-SA 4.0 · NicePhoto 重采样",
                                     input: "sRGB → sRGB"))
        })
    }

    private static let ricohFujiEntries: [RicohFujiLUTEntry] = {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "RicohFujiLUTs"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([RicohFujiLUTEntry].self, from: data) else { return [] }
        return entries
    }()

    private static let ricohFujiPresets: [CameraLUT] = ricohFujiEntries.compactMap { entry in
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("RicohFujiLUTs", isDirectory: true)
            .appendingPathComponent(entry.path),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? parse(data, id: entry.id, fallbackName: entry.name, isBuiltIn: true)
    }

    static var ricohFujiMetadata: [String: CameraLUTMetadata] {
        Dictionary(uniqueKeysWithValues: ricohFujiEntries.map {
            ($0.id, CameraLUTMetadata(source: $0.source, input: $0.input))
        })
    }

    private static let jpegInputCompensation: (dimension: Int, data: Data)? = {
        guard let reference = ricohFujiPresets.first(where: {
            $0.id == "builtin.ricohfuji.abpy.provia_srgb"
        }) else { return nil }
        let size = reference.dimension
        let values = reference.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        // PROVIA's neutral axis approximates a standard JPEG tone curve, not the sRGB transfer function.
        var curve = (0..<size).map { index -> Float in
            let offset = (index + size * (index + size * index)) * 4
            return values[offset] * 0.2126 + values[offset + 1] * 0.7152 + values[offset + 2] * 0.0722
        }
        let black = curve[0]
        let span = curve[size - 1] - black
        guard span > 0.0001 else { return nil }
        for index in curve.indices {
            curve[index] = max(index == 0 ? 0 : curve[index - 1], min(1, (curve[index] - black) / span))
        }
        curve[0] = 0
        curve[size - 1] = 1
        let inverse = (0..<size).map { index -> Float in
            if index == 0 { return 0 }
            if index == size - 1 { return 1 }
            let value = Float(index) / Float(size - 1)
            var lower = 0
            var upper = size - 1
            while upper - lower > 1 {
                let middle = (lower + upper) / 2
                if curve[middle] < value { lower = middle } else { upper = middle }
            }
            let distance = curve[upper] - curve[lower]
            let fraction = distance > 0.000001 ? (value - curve[lower]) / distance : 0
            return (Float(lower) + fraction) / Float(size - 1)
        }
        var cube: [Float] = []
        cube.reserveCapacity(size * size * size * 4)
        for blue in 0..<size {
            for green in 0..<size {
                for red in 0..<size {
                    cube.append(contentsOf: [inverse[red], inverse[green], inverse[blue], 1])
                }
            }
        }
        return (size, cube.withUnsafeBytes { Data($0) })
    }()

    func preparingJPEGInput(_ image: CIImage) throws -> CIImage {
        guard isBuiltIn, id.hasPrefix("builtin.ricohfuji.abpy.") else { return image }
        guard let compensation = Self.jpegInputCompensation,
              let output = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
                kCIInputImageKey: image,
                "inputCubeDimension": compensation.dimension,
                "inputCubeData": compensation.data,
                "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!
              ])?.outputImage else { throw CameraError.message("无法准备富士 LUT 的 JPEG 影调适配。") }
        return output
    }

    static func parse(_ source: Data, id: String, fallbackName: String, isBuiltIn: Bool = false) throws -> CameraLUT {
        guard source.count <= 20 * 1024 * 1024,
              var text = String(data: source, encoding: .utf8) else {
            throw CameraError.message("请选择不超过 20 MB 的 UTF-8 .cube 文件。")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let cacheDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("MonitorLUTs", isDirectory: true)
        if isBuiltIn, let cacheDirectory,
           let cached = CameraLUTStorage.cachedLUT(id: id, source: source, in: cacheDirectory, isBuiltIn: true) {
            return cached
        }
        var title = fallbackName
        var dimension: Int?
        var minimum: [Float] = [0, 0, 0]
        var maximum: [Float] = [1, 1, 1]
        var hasDomain = false
        var hasRange = false
        var values: [Float] = []
        var rowCount = 0
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if index % 4096 == 0 { try Task.checkCancellation() }
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let command = line.split(whereSeparator: \.isWhitespace).first?.uppercased() ?? ""
            if command == "TITLE" {
                let body = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if body.hasPrefix("\"") {
                    guard let end = body.dropFirst().firstIndex(of: "\"") else {
                        throw CameraError.message("LUT 第 \(index + 1) 行的标题缺少引号。")
                    }
                    title = String(body[body.index(after: body.startIndex)..<end])
                } else {
                    title = String(body.split(separator: "#", maxSplits: 1).first ?? "")
                }
                continue
            }
            let tokens = (line.split(separator: "#", maxSplits: 1).first ?? "").split(whereSeparator: \.isWhitespace)
            func numbers(_ count: Int) throws -> [Float] {
                let result = tokens.dropFirst().compactMap { Float($0) }
                guard tokens.count == count + 1, result.count == count, result.allSatisfy({ $0.isFinite }) else {
                    throw CameraError.message("LUT 第 \(index + 1) 行包含无效数值。")
                }
                return result
            }
            switch command {
            case "LUT_3D_SIZE":
                guard dimension == nil, rowCount == 0, tokens.count == 2,
                      let size = Int(tokens[1]), (2...65).contains(size) else {
                    throw CameraError.message("支持尺寸为 2–65 的纯 3D .cube LUT。")
                }
                dimension = size
                values.reserveCapacity(size * size * size * 4)
            case "DOMAIN_MIN", "DOMAIN_MAX":
                guard rowCount == 0, !hasRange else {
                    throw CameraError.message("LUT 的输入范围定义冲突或位置错误。")
                }
                let vector = try numbers(3)
                if command == "DOMAIN_MIN" { minimum = vector } else { maximum = vector }
                hasDomain = true
            case "LUT_3D_INPUT_RANGE":
                guard rowCount == 0, !hasDomain, !hasRange else {
                    throw CameraError.message("LUT 的输入范围重复或冲突。")
                }
                let range = try numbers(2)
                minimum = Array(repeating: range[0], count: 3)
                maximum = Array(repeating: range[1], count: 3)
                hasRange = true
            case "LUT_1D_SIZE", "LUT_1D_INPUT_RANGE":
                throw CameraError.message("暂不支持 1D LUT 或带 1D shaper 的组合 LUT，请导出纯 3D .cube。")
            default:
                guard let size = dimension, tokens.count == 3, rowCount < size * size * size else {
                    throw CameraError.message("LUT 第 \(index + 1) 行格式错误，或颜色行数与尺寸不符。")
                }
                let rgb = tokens.compactMap { Float($0) }
                guard rgb.count == 3, rgb.allSatisfy({ $0.isFinite && abs($0) <= 65504 }) else {
                    throw CameraError.message("LUT 第 \(index + 1) 行包含不支持的颜色数值。")
                }
                values.append(contentsOf: rgb)
                values.append(1)
                rowCount += 1
            }
        }
        guard let size = dimension, rowCount == size * size * size else {
            throw CameraError.message("LUT 的颜色数据不完整，无法导入。")
        }
        for channel in 0..<3 {
            let span = maximum[channel] - minimum[channel]
            guard span.isFinite, span > 0, (1 / span).isFinite,
                  (minimum[channel] / span).isFinite else {
                throw CameraError.message("LUT 的输入范围无效。")
            }
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lut = CameraLUT(id: id, name: String((name.isEmpty ? fallbackName : name).prefix(100)),
                            dimension: size, data: values.withUnsafeBytes { Data($0) },
                            domainMin: minimum, domainMax: maximum, isBuiltIn: isBuiltIn)
        if isBuiltIn, let cacheDirectory { try? CameraLUTStorage.cache(lut, source: source, in: cacheDirectory) }
        return lut
    }
}

struct CameraLUTConfiguration: Sendable {
    let lut: CameraLUT?
    let intensity: Double
    static let original = CameraLUTConfiguration(lut: nil, intensity: 1)
}

struct CameraLUTSelection: Equatable {
    let id: String
    let intensity: Double
    let libraryVersion: UUID
}

struct CameraLUTRenderedFrame: @unchecked Sendable {
    let image: UIImage
}

actor CameraLUTRenderer {
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private lazy var context = CIContext(options: [.workingColorSpace: colorSpace,
                                                   .outputColorSpace: colorSpace,
                                                   .cacheIntermediates: false])
    private var cachedID: String?
    private var cubeFilter: CIFilter?

    func render(_ data: Data, configuration: CameraLUTConfiguration) throws -> CameraLUTRenderedFrame {
        try Task.checkCancellation()
        guard let lut = configuration.lut, configuration.intensity > 0 else {
            guard let image = UIImage(data: data)?.preparingForDisplay() else {
                throw CameraError.message("无法解码取景画面。")
            }
            return CameraLUTRenderedFrame(image: image)
        }
        guard let original = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            throw CameraError.message("无法解码取景画面。")
        }
        if cachedID != lut.id || cubeFilter == nil {
            guard let filter = CIFilter(name: "CIColorCubeWithColorSpace") else {
                throw CameraError.message("当前设备无法应用 3D LUT。")
            }
            filter.setValue(lut.dimension, forKey: "inputCubeDimension")
            filter.setValue(lut.data, forKey: "inputCubeData")
            filter.setValue(colorSpace, forKey: "inputColorSpace")
            cubeFilter = filter
            cachedID = lut.id
        }
        var input = try lut.preparingJPEGInput(original)
        if lut.domainMin != [0, 0, 0] || lut.domainMax != [1, 1, 1] {
            let scale = (0..<3).map { CGFloat(1 / (lut.domainMax[$0] - lut.domainMin[$0])) }
            let bias = (0..<3).map { -CGFloat(lut.domainMin[$0]) * scale[$0] }
            input = input.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: scale[0], y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: scale[1], z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: scale[2], w: 0),
                "inputBiasVector": CIVector(x: bias[0], y: bias[1], z: bias[2], w: 0)
            ])
        }
        input = input.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ])
        guard let filter = cubeFilter else { throw CameraError.message("LUT 尚未准备好。") }
        filter.setValue(input, forKey: kCIInputImageKey)
        defer { filter.setValue(nil, forKey: kCIInputImageKey) }
        guard var output = filter.outputImage else { throw CameraError.message("无法应用当前 LUT。") }
        if configuration.intensity < 1 {
            output = original.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: output, kCIInputTimeKey: configuration.intensity
            ])
        }
        guard let image = context.createCGImage(output, from: original.extent, format: .RGBA8, colorSpace: colorSpace) else {
            throw CameraError.message("LUT 画面渲染失败。")
        }
        try Task.checkCancellation()
        return CameraLUTRenderedFrame(image: UIImage(cgImage: image))
    }
}

private actor CameraLUTStorage {
    private struct Record: Codable {
        let id: String
        let name: String
    }

    private struct ParsedRecord: Codable {
        let sourceSHA256: String
        let dataSHA256: String
        let name: String
        let dimension: Int
        let domainMin: [Float]
        let domainMax: [Float]
    }

    fileprivate nonisolated static func cachedLUT(id: String, source: Data, in directory: URL, isBuiltIn: Bool = false) -> CameraLUT? {
        let folder = directory.appendingPathComponent("ParsedLUTs", isDirectory: true)
        guard let metadata = try? Data(contentsOf: folder.appendingPathComponent(id + ".json")),
              let parsed = try? JSONDecoder().decode(ParsedRecord.self, from: metadata),
              (2...65).contains(parsed.dimension), parsed.domainMin.count == 3, parsed.domainMax.count == 3,
              (0..<3).allSatisfy({
                  let span = parsed.domainMax[$0] - parsed.domainMin[$0]
                  return parsed.domainMin[$0].isFinite && span.isFinite && span > 0 &&
                      (1 / span).isFinite && (parsed.domainMin[$0] / span).isFinite
              }),
              parsed.sourceSHA256 == SHA256.hash(data: source).map({ String(format: "%02x", $0) }).joined(),
              let data = try? Data(contentsOf: folder.appendingPathComponent(id + ".rgba"), options: .mappedIfSafe),
              data.count == parsed.dimension * parsed.dimension * parsed.dimension * 4 * MemoryLayout<Float>.size,
              parsed.dataSHA256 == SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() else { return nil }
        return CameraLUT(id: id, name: parsed.name, dimension: parsed.dimension, data: data,
                         domainMin: parsed.domainMin, domainMax: parsed.domainMax, isBuiltIn: isBuiltIn)
    }

    fileprivate nonisolated static func cache(_ lut: CameraLUT, source: Data, in directory: URL) throws {
        let folder = directory.appendingPathComponent("ParsedLUTs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = ParsedRecord(
            sourceSHA256: SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined(),
            dataSHA256: SHA256.hash(data: lut.data).map { String(format: "%02x", $0) }.joined(),
            name: lut.name, dimension: lut.dimension, domainMin: lut.domainMin, domainMax: lut.domainMax)
        try lut.data.write(to: folder.appendingPathComponent(lut.id + ".rgba"), options: .atomic)
        try JSONEncoder().encode(record).write(to: folder.appendingPathComponent(lut.id + ".json"), options: .atomic)
    }

    private func folder() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        let folder = base.appendingPathComponent("MonitorLUTs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func records(in folder: URL) throws -> [Record] {
        let index = folder.appendingPathComponent("index.json")
        guard FileManager.default.fileExists(atPath: index.path) else { return [] }
        let records = try JSONDecoder().decode([Record].self, from: Data(contentsOf: index))
        guard records.allSatisfy({ UUID(uuidString: $0.id) != nil }) else {
            throw CameraError.message("LUT 库索引无法读取，请重新导入文件。")
        }
        return records
    }

    private func readCube(_ url: URL) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber, size.int64Value <= 20 * 1024 * 1024 else {
            throw CameraError.message("请选择不超过 20 MB 的 .cube 文件。")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= 20 * 1024 * 1024 else { throw CameraError.message("LUT 文件超过 20 MB。") }
        return data
    }

    func load() throws -> (luts: [CameraLUT], failed: Int) {
        let directory = try folder()
        var luts: [CameraLUT] = []
        var failed = 0
        for record in try records(in: directory) {
            try Task.checkCancellation()
            do {
                let data = try readCube(directory.appendingPathComponent(record.id + ".cube"))
                if let cached = Self.cachedLUT(id: record.id, source: data, in: directory) {
                    luts.append(cached)
                } else {
                    let lut = try CameraLUT.parse(data, id: record.id, fallbackName: record.name)
                    try? Self.cache(lut, source: data, in: directory)
                    luts.append(lut)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { failed += 1 }
        }
        return (luts, failed)
    }

    func resourceURL(_ id: String) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw CameraError.message("此 LUT 没有独立的用户资源文件。") }
        let url = try folder().appendingPathComponent(id + ".cube")
        guard FileManager.default.fileExists(atPath: url.path) else { throw CameraError.message("LUT 原始资源文件已不可用。") }
        return url
    }

    func importCube(from source: URL, expectedSignature: String? = nil, fallbackName: String? = nil) throws -> CameraLUT {
        guard source.pathExtension.lowercased() == "cube" else {
            throw CameraError.message("请选择 .cube 格式的 3D LUT 文件。")
        }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let data = try readCube(source)
        let lut = try CameraLUT.parse(data, id: UUID().uuidString,
                                      fallbackName: fallbackName ?? source.deletingPathExtension().lastPathComponent)
        if let expectedSignature, lut.signature != expectedSignature { throw CameraError.message("备份的 LUT 处理数据与编辑版本不一致，未导入。") }
        try Task.checkCancellation()
        let directory = try folder()
        var index = try records(in: directory)
        let destination = directory.appendingPathComponent(lut.id + ".cube")
        try data.write(to: destination, options: .atomic)
        do {
            index.append(Record(id: lut.id, name: lut.name))
            try JSONEncoder().encode(index).write(to: directory.appendingPathComponent("index.json"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        try? Self.cache(lut, source: data, in: directory)
        return lut
    }
}

struct CameraLUTMetadata: Codable, Sendable {
    var source: String
    var input: String
}

@MainActor
final class CameraLUTStore: ObservableObject {
    @Published private(set) var luts: [CameraLUT] = []
    private static let builtIns = Task.detached(priority: .userInitiated) {
        let luts = CameraLUT.presets
        let metadata = CameraLUT.slayMetadata.merging(CameraLUT.filmMetadata) { _, film in film }
            .merging(CameraLUT.ricohFujiMetadata) { _, ricohFuji in ricohFuji }
        return (luts: luts, metadata: metadata)
    }
    @Published private(set) var isLoading = false
    @Published private(set) var isImporting = false
    @Published private(set) var message: String?
    @Published private(set) var messageIsError = false
    @Published private(set) var libraryVersion = UUID()
    @Published private(set) var metadata: [String: CameraLUTMetadata] = [:]
    private let namespace: String
    var isMonitor: Bool { namespace == "monitor" || namespace.hasPrefix("monitor.") || namespace.hasPrefix("multi.") }
    @Published var selectedID: String {
        didSet { UserDefaults.standard.set(selectedID, forKey: "camera.\(namespace).lut") }
    }
    @Published var intensity: Double {
        didSet { UserDefaults.standard.set(intensity, forKey: "camera.\(namespace).lutIntensity") }
    }
    private let storage = CameraLUTStorage()
    private var hasLoaded = false

    init(namespace: String = "monitor") {
        self.namespace = namespace
        selectedID = UserDefaults.standard.string(forKey: "camera.\(namespace).lut") ?? "original"
        let saved = UserDefaults.standard.object(forKey: "camera.\(namespace).lutIntensity") as? Double ?? 1
        intensity = saved.isFinite ? min(1, max(0, saved)) : 1
        let savedMetadata = UserDefaults.standard.data(forKey: "camera.lutMetadata")
            .flatMap { try? JSONDecoder().decode([String: CameraLUTMetadata].self, from: $0) } ?? [:]
        metadata = savedMetadata
    }

    func setMetadata(source: String? = nil, input: String? = nil) {
        var value = metadata[selectedID] ?? CameraLUTMetadata(source: selectedLUT?.isBuiltIn == true ? "App 原创内置" : "用户导入", input: selectedLUT?.isBuiltIn == true ? "sRGB 标准照片" : "未知，请依据 LUT 作者说明核对")
        if let source { value.source = source }; if let input { value.input = input }
        metadata[selectedID] = value
        if let data = try? JSONEncoder().encode(metadata) { UserDefaults.standard.set(data, forKey: "camera.lutMetadata") }
    }

    func resourceURL(_ id: String) async throws -> URL? {
        await loadIfNeeded()
        guard let lut = luts.first(where: { $0.id == id }) else { throw CameraError.message("编辑引用的 LUT 资源不存在。") }
        if lut.isBuiltIn { return nil }
        return try await storage.resourceURL(id)
    }
    func restoreResource(_ url: URL, reference: PrivateLUTResource) async throws -> CameraLUT {
        await loadIfNeeded()
        if let existing = luts.first(where: { $0.signature == reference.signature }) { return existing }
        let imported = try await storage.importCube(from: url, expectedSignature: reference.signature, fallbackName: reference.name)
        luts.append(imported); libraryVersion = UUID()
        metadata[imported.id] = .init(source: reference.source, input: reference.input)
        let encoded = try JSONEncoder().encode(metadata); UserDefaults.standard.set(encoded, forKey: "camera.lutMetadata")
        return imported
    }

    func reload() async {
        hasLoaded = false
        let savedMetadata = UserDefaults.standard.data(forKey: "camera.lutMetadata").flatMap { try? JSONDecoder().decode([String: CameraLUTMetadata].self, from: $0) } ?? [:]
        metadata = savedMetadata
        await loadIfNeeded()
    }

    var selectedLUT: CameraLUT? { luts.first { $0.id == selectedID } }
    var selection: CameraLUTSelection {
        CameraLUTSelection(id: selectedID, intensity: intensity, libraryVersion: libraryVersion)
    }
    var configuration: CameraLUTConfiguration {
        CameraLUTConfiguration(lut: selectedLUT, intensity: intensity)
    }

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let builtIns = await Self.builtIns.value
            luts = builtIns.luts
            metadata = CameraLUT.importedMetadata.merging(builtIns.metadata) { _, builtIn in builtIn }
                .merging(metadata) { _, saved in saved }
            let result = try await storage.load()
            try Task.checkCancellation()
            luts = (builtIns.luts + result.luts).sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
            if selectedID != "original" && selectedLUT == nil { selectedID = "original" }
            libraryVersion = UUID()
            hasLoaded = true
            if result.failed > 0 {
                showError("有 \(result.failed) 个 LUT 无法读取，请重新导入对应文件。")
            }
        } catch {
            if !Task.isCancelled && !(error is CancellationError) { showError(error.localizedDescription) }
        }
    }

    func importCube(from url: URL) async {
        guard !isLoading, !isImporting else { return }
        isImporting = true
        message = nil
        defer { isImporting = false }
        do {
            let lut = try await storage.importCube(from: url)
            try Task.checkCancellation()
            luts.append(lut)
            selectedID = lut.id
            libraryVersion = UUID()
            setMetadata(source: url.lastPathComponent, input: "未知，请依据 LUT 作者说明核对")
            NotificationCenter.default.post(name: .init("camera.lutsChanged"), object: nil)
            messageIsError = false
            message = "已导入 \(lut.displayName)"
        } catch {
            if !Task.isCancelled && !(error is CancellationError) { showError(error.localizedDescription) }
        }
    }

    func showError(_ message: String) {
        messageIsError = true
        self.message = message
    }
}

private struct SlayLUTLicenseView: View {
    @ObserveInjection var inject

    @Environment(\.dismiss) private var dismiss

    private var licenseText: String {
        guard let url = Bundle.main.url(forResource: "LICENSE", withExtension: nil, subdirectory: "SlayLUTs"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "无法读取随附许可。" }
        return text
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("LUTs: slay (CC BY 4.0)").font(.headline)
                    Link("作者：slay · slaycamera.com", destination: URL(string: "https://www.slaycamera.com")!)
                    Link("原始 LUT 仓库", destination: URL(string: "https://github.com/slaycamera/luts")!)
                    Text("Amber、Fade、Neon、Film、Portrait 均保留原始 LUT，未作修改。")
                    Text(licenseText).font(.footnote).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationTitle("LUT 署名与许可")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .enableInjection()
    }
}

private struct FilmLUTLicenseView: View {
    @ObserveInjection var inject

    @Environment(\.dismiss) private var dismiss

    private func resourceText(_ name: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "FilmLUTs"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "无法读取随附许可与署名。" }
        return text
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("RawTherapee Film Simulation").font(.headline)
                    Text("Pat David, Pavlov Dmitry, Michael Ezra et al. · CC BY-SA 4.0")
                    Link("资源与修改来源", destination: URL(string: "https://huggingface.co/Norton0924/OpenSourceLuts/tree/484c3c1")!)
                    Link("CC BY-SA 4.0", destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!)
                    Text(resourceText("NOTICE")).font(.footnote).textSelection(.enabled)
                    Text(resourceText("LICENSE")).font(.footnote).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationTitle("胶片 LUT 署名与许可")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .enableInjection()
    }
}

private struct RicohFujiLUTLicenseView: View {
    @Environment(\.dismiss) private var dismiss
    let entry: RicohFujiLUTEntry

    private func resourceText(_ path: String) -> String {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("RicohFujiLUTs", isDirectory: true)
            .appendingPathComponent(path),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "无法读取随附许可与署名。" }
        return text
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(entry.name).font(.headline)
                    Text(entry.source)
                    Text(entry.license)
                    Text(entry.input).font(.footnote).foregroundStyle(.secondary)
                    Text("社区风格模拟；保留原始 LUT，未作修改。")
                    ForEach(entry.noticeFiles, id: \.self) { path in
                        Text(resourceText(path)).font(.footnote).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationTitle("理光与富士 LUT 署名与许可")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct CameraLUTControls: View {
    @ObserveInjection var inject

    @ObservedObject var store: CameraLUTStore
    var previewThumbnails: [String: UIImage] = [:]
    var failedPreviews: Set<String> = []
    var showPreviews = false
    @State private var showingImporter = false
    @State private var showingSlayLicense = false
    @State private var showingFilmLicense = false
    @State private var showingRicohFujiLicense = false
    @State private var selectedCategory: CameraLUTCategory = .all

    private var categories: [CameraLUTCategory] {
        CameraLUTCategory.allCases.filter { category in
            category == .all || (category == .imported
                ? store.luts.contains { !$0.isBuiltIn }
                : store.luts.contains { $0.category == category })
        }
    }

    private var visibleLUTs: [CameraLUT] {
        store.luts.filter {
            selectedCategory == .all || (selectedCategory == .imported ? !$0.isBuiltIn : $0.category == selectedCategory)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(store.isMonitor ? "监看 LUT" : "照片 LUT", systemImage: "camera.filters").font(.subheadline.weight(.semibold))
                Spacer()
                if store.isLoading || store.isImporting { ProgressView().controlSize(.small) }
                Button { showingImporter = true } label: {
                    Label("导入", systemImage: "plus").font(.subheadline).frame(minHeight: 44)
                }
                .disabled(store.isLoading || store.isImporting)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(categories) { category in
                        Button { selectedCategory = category } label: {
                            Text(category.rawValue)
                                .font(.caption.weight(selectedCategory == category ? .semibold : .medium))
                                .padding(.horizontal, 14).frame(minHeight: 44)
                                .foregroundStyle(selectedCategory == category ? AppStyle.accent : Color.secondary)
                                .background(selectedCategory == category ? AppStyle.accent.opacity(0.08) : AppStyle.inset.opacity(0.55),
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(selectedCategory == category ? AppStyle.accent.opacity(0.5) : Color.primary.opacity(0.06), lineWidth: 1)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selectedCategory == category ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 3)
                .padding(.vertical, 2)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    effectButton("原画", id: "original")
                    ForEach(visibleLUTs) { lut in effectButton(lut.displayName, id: lut.id) }
                }
                .padding(.horizontal, 3)
                .padding(.vertical, 6)
            }.frame(height: showPreviews ? 190 : 52)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("效果强度").font(.caption.weight(.semibold))
                        Text(store.selectedLUT?.displayName ?? "原画 · 无需调节")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(store.selectedLUT == nil ? "—" : "\(Int((store.intensity * 100).rounded()))%")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(store.selectedLUT == nil ? Color.secondary : AppStyle.accent)
                        .frame(minWidth: 52, minHeight: 32)
                        .padding(.horizontal, 6)
                        .background(store.selectedLUT == nil ? AppStyle.inset : AppStyle.accent.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                Slider(value: $store.intensity, in: 0...1, step: 0.01)
                    .tint(AppStyle.accent)
                    .disabled(store.selectedLUT == nil)
                    .accessibilityLabel("LUT 强度")
                HStack {
                    Text("原始色彩")
                    Spacer()
                    Text("完整效果")
                }.font(.caption2).foregroundStyle(.secondary)
            }
            .padding(14)
            .background(AppStyle.inset.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            }
            Text(store.isMonitor ? "仅作用于手机预览。请选用与当前相机画面匹配的 LUT。" : "用于照片预览与处理副本；原片保留。请确认 LUT 输入匹配照片。")
                .font(.caption2).foregroundStyle(.secondary)
            if store.selectedLUT != nil {
                if store.selectedLUT?.isSlay == true {
                    HStack {
                        Text("LUTs: slay (CC BY 4.0)").font(.caption)
                        Spacer()
                        Button("署名与许可") { showingSlayLicense = true }.font(.caption)
                    }
                }
                if store.selectedLUT?.isRawTherapee == true {
                    HStack {
                        Text("RawTherapee · CC BY-SA 4.0").font(.caption)
                        Spacer()
                        Button("署名与许可") { showingFilmLicense = true }.font(.caption)
                    }
                }
                    if let entry = store.selectedLUT?.ricohFujiEntry {
                        HStack {
                            Text(entry.source).font(.caption)
                            Spacer()
                            Button("署名与许可") { showingRicohFujiLicense = true }.font(.caption)
                        }
                    }
                TextField("LUT 来源", text: Binding(get: { store.metadata[store.selectedID]?.source ?? (store.selectedLUT?.isBuiltIn == true ? "App 原创内置" : "用户导入") }, set: { store.setMetadata(source: $0) }))
                    .font(.caption).textFieldStyle(.roundedBorder)
                TextField("输入色域 / 曲线（请按作者说明填写）", text: Binding(get: { store.metadata[store.selectedID]?.input ?? (store.selectedLUT?.isBuiltIn == true ? "sRGB 标准照片" : "未知") }, set: { store.setMetadata(input: $0) }))
                    .font(.caption).textFieldStyle(.roundedBorder)
            }
            if let message = store.message {
                Label(message, systemImage: store.messageIsError ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(store.messageIsError ? Color.red : Color.secondary)
            }
        }
        .onChange(of: store.selectedID) { _, id in
            if selectedCategory != .all, let lut = store.luts.first(where: { $0.id == id }),
               lut.category != selectedCategory, !(selectedCategory == .imported && !lut.isBuiltIn) {
                selectedCategory = lut.category
            }
        }
        .sheet(isPresented: $showingSlayLicense) { SlayLUTLicenseView() }
        .sheet(isPresented: $showingFilmLicense) { FilmLUTLicenseView() }
            .sheet(isPresented: $showingRicohFujiLicense) {
                if let entry = store.selectedLUT?.ricohFujiEntry { RicohFujiLUTLicenseView(entry: entry) }
            }
        .fileImporter(isPresented: $showingImporter,
                      allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data, .data],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { Task { await store.importCube(from: url) } }
            case .failure(let error):
                let nsError = error as NSError
                if nsError.domain != NSCocoaErrorDomain || nsError.code != NSUserCancelledError {
                    store.showError(error.localizedDescription)
                }
            }
        }
        .enableInjection()
    }

    private func effectButton(_ title: String, id: String) -> some View {
        let isSelected = store.selectedID == id
        let subtitle = id == "original" ? "原始色彩" : store.luts.first(where: { $0.id == id })?.category.rawValue ?? "我的导入"
        return Button { store.selectedID = id } label: {
            if showPreviews {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack {
                        AppStyle.inset
                        if let image = previewThumbnails[id] {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else if failedPreviews.contains(id) {
                            VStack(spacing: 8) {
                                Image(systemName: "photo.badge.exclamationmark").font(.title3)
                                Text("预览失败").font(.caption2)
                            }.foregroundStyle(.secondary)
                        } else {
                            VStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text("生成预览").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(width: 120, height: 106).clipped()

                    VStack(alignment: .leading, spacing: 5) {
                        Text(title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
                        HStack(spacing: 4) {
                            Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(AppStyle.accent)
                                .opacity(isSelected ? 1 : 0)
                                .accessibilityHidden(true)
                        }
                    }.padding(10)
                }
                .frame(width: 120)
                .background(isSelected ? AppStyle.accent.opacity(0.08) : AppStyle.inset.opacity(0.55))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(isSelected ? AppStyle.accent : Color.primary.opacity(0.06), lineWidth: isSelected ? 1.5 : 0.5)
                    }
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .foregroundStyle(store.selectedID == id ? AppStyle.surface : Color.primary)
                    .background(store.selectedID == id ? Color.primary : AppStyle.inset, in: Capsule())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(failedPreviews.contains(id) ? "小预览生成失败，点击可查看大图的具体提示" : "切换此 LUT 效果")
        .accessibilityAddTraits(store.selectedID == id ? .isSelected : [])
    }

}
