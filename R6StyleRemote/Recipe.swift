import Foundation

enum StyleSlot: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case nc, cc, ricoh

    var id: String { rawValue }

    var cameraValue: String {
        switch self {
        case .nc: return "userdef1"
        case .cc: return "userdef2"
        case .ricoh: return "userdef3"
        }
    }

    var title: String {
        switch self {
        case .nc: return "富士 NC"
        case .cc: return "富士 CC"
        case .ricoh: return "理光正片"
        }
    }

    var subtitle: String {
        switch self {
        case .nc: return "街头 · 复古 · 光影"
        case .cc: return "旅行 · 建筑 · 日常"
        case .ricoh: return "风景 · 自然 · 鲜明色彩"
        }
    }

    var fileName: String {
        switch self {
        case .nc: return "Classic.Neg.V3"
        case .cc: return "LikeCC_Jun2024"
        case .ricoh: return "LikeGRPositive_Nov2024"
        }
    }

    var slotNumber: Int {
        switch self {
        case .nc: return 1
        case .cc: return 2
        case .ricoh: return 3
        }
    }
}

struct Recipe: Identifiable, Codable, Equatable, Sendable {
    let id: StyleSlot
    var kelvin: Int
    var exposureThirds: Int

    static let defaults: [Recipe] = [
        Recipe(id: .nc, kelvin: 5500, exposureThirds: -1),
        Recipe(id: .cc, kelvin: 5600, exposureThirds: 0),
        Recipe(id: .ricoh, kelvin: 5200, exposureThirds: 0)
    ]

    static func exposureLabel(_ thirds: Int) -> String {
        guard thirds != Int.min else { return "无效 EV" }
        guard thirds != 0 else { return "0 EV" }
        let sign = thirds < 0 ? "−" : "+"
        let whole = abs(thirds) / 3
        let remainder = abs(thirds) % 3
        let fraction = remainder == 1 ? "1/3" : "2/3"
        if remainder == 0 { return "\(sign)\(whole) EV" }
        if whole == 0 { return "\(sign)\(fraction) EV" }
        return "\(sign)\(whole) \(fraction) EV"
    }
}

struct ComparisonRecipe: Identifiable, Sendable {
    let id: String
    let title: String
    let style: String
    let kelvin: Int

    static let presets = [
        ComparisonRecipe(id: "mono", title: "黑白对照", style: "monochrome", kelvin: 5200),
        ComparisonRecipe(id: "cool", title: "冷蓝对照", style: "landscape", kelvin: 3000),
        ComparisonRecipe(id: "warm", title: "暖黄对照", style: "portrait", kelvin: 8000)
    ]
}

enum JSONValue: Codable, Equatable, Sendable {
    case object([String: JSONValue])
    case array([JSONValue])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else { self = .array(try container.decode([JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    subscript(_ key: String) -> JSONValue? {
        guard case .object(let value) = self else { return nil }
        return value[key]
    }

    var text: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var number: Double? {
        switch self {
        case .number(let value): return value
        case .string(let value): return Double(value)
        default: return nil
        }
    }

    var boolean: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var array: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }
}

enum CameraParameter: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case aperture = "av"
    case shutterSpeed = "tv"
    case iso
    case exposure
    case whiteBalance = "wb"
    case whiteBalanceShift = "wbshift"
    case temperature = "colortemperature"
    case style = "picturestyle"
    case styleAuto = "picturestyle/auto"
    case styleStandard = "picturestyle/standard"
    case stylePortrait = "picturestyle/portrait"
    case styleLandscape = "picturestyle/landscape"
    case styleFineDetail = "picturestyle/finedetail"
    case styleNeutral = "picturestyle/neutral"
    case styleFaithful = "picturestyle/faithful"
    case styleMonochrome = "picturestyle/monochrome"
    case styleUser1 = "picturestyle/userdef1"
    case styleUser2 = "picturestyle/userdef2"
    case styleUser3 = "picturestyle/userdef3"
    case afOperation = "afoperation"
    case afMethod = "afmethod"
    case metering
    case drive
    case shutterMode = "shuttermode"
    case aspectRatio = "stillimageaspectratio"
    case colorSpace = "colorspace"
    case movieQuality = "moviequality"
    case soundRecording = "soundrecording"
    case soundLevel = "soundrecording/level"
    case windFilter = "soundrecording/windfilter"
    case attenuator = "soundrecording/attenuator"

    var id: String { rawValue }
    var resource: String { "shooting/settings/\(rawValue)" }

    var pictureStyleID: String? {
        rawValue.hasPrefix("picturestyle/") ? String(rawValue.dropFirst("picturestyle/".count)) : nil
    }

    static let pictureStyleFields = ["contrast", "saturation", "colortone", "sharpness_strength",
                                     "sharpness_fineness", "sharpness_threshold", "filtereffect", "toningeffect"]

    static func pictureStyleFieldTitle(_ key: String) -> String {
        ["contrast": "对比度", "saturation": "饱和度", "colortone": "色调",
         "sharpness_strength": "锐度 · 强度", "sharpness_fineness": "锐度 · 精细度",
         "sharpness_threshold": "锐度 · 临界值", "filtereffect": "黑白滤镜",
         "toningeffect": "黑白调色", "basepicturestyle": "基础照片风格"][key] ?? key
    }

    static func pictureStyleFieldLabel(_ key: String, value: JSONValue) -> String {
        guard ["filtereffect", "toningeffect"].contains(key), let text = value.text else { return value.displayText }
        return ["none": "无", "yellow": "黄色", "orange": "橙色", "red": "红色",
                "green": "绿色", "sepia": "褐色", "blue": "蓝色", "purple": "紫色"][text] ?? text
    }

    var title: String {
        switch self {
        case .aperture: return "光圈"
        case .shutterSpeed: return "快门速度"
        case .iso: return "ISO"
        case .exposure: return "曝光补偿"
        case .whiteBalance: return "白平衡"
        case .whiteBalanceShift: return "白平衡偏移"
        case .temperature: return "色温"
        case .style: return "照片风格"
        case .styleAuto, .styleStandard, .stylePortrait, .styleLandscape, .styleFineDetail,
             .styleNeutral, .styleFaithful, .styleMonochrome, .styleUser1, .styleUser2, .styleUser3:
            return CameraParameter.style.label(for: .string(pictureStyleID ?? "")) + " · 风格细节"
        case .afOperation: return "对焦模式"
        case .afMethod: return "对焦区域"
        case .metering: return "测光模式"
        case .drive: return "驱动模式"
        case .shutterMode: return "快门方式"
        case .aspectRatio: return "照片比例"
        case .colorSpace: return "色彩空间"
        case .movieQuality: return "视频画质"
        case .soundRecording: return "录音模式"
        case .soundLevel: return "录音电平"
        case .windFilter: return "风声抑制"
        case .attenuator: return "录音衰减器"
        }
    }

    func label(for value: JSONValue) -> String {
        if pictureStyleID != nil, case .object(let fields) = value {
            return fields.keys.sorted().map {
                Self.pictureStyleFieldTitle($0) + " " + Self.pictureStyleFieldLabel($0, value: fields[$0] ?? .null)
            }.joined(separator: " · ")
        }
        if self == .whiteBalanceShift {
            return "BA " + (value["ba"]?.displayText ?? "未知") + " · GM " + (value["mg"]?.displayText ?? "未知")
        }
        let text: String
        switch value {
        case .string(let string): text = string
        case .number(let number): text = String(format: "%g", number)
        case .bool(let enabled): return enabled ? "开启" : "关闭"
        default: return value.displayText
        }
        let key = text.lowercased()
        switch self {
        case .aperture:
            return key == "auto" ? "自动" : text.hasPrefix("f/") ? text : "f/\(text)"
        case .iso:
            return key == "auto" ? "自动" : text
        case .temperature:
            return "\(text) K"
        case .exposure:
            guard let number = CameraSetting.exposureNumber(value) else { return text }
            let thirds = (number * 3).rounded()
            return abs(number * 3 - thirds) < 0.03
                ? Recipe.exposureLabel(Int(thirds)) : String(format: "%+.1f EV", number)
        case .style:
            if let slot = StyleSlot.allCases.first(where: { $0.cameraValue == text }) { return slot.title }
            return ["auto": "自动", "standard": "标准", "portrait": "人像", "landscape": "风光",
                    "finedetail": "精致细节", "neutral": "中性", "faithful": "可靠设置",
                    "monochrome": "黑白"][key] ?? text
        case .whiteBalance:
            return ["auto": "自动", "awbwhite": "自动 · 白色优先", "daylight": "日光",
                    "shade": "阴影", "cloudy": "阴天", "tungsten": "钨丝灯",
                    "whitefluorescent": "荧光灯", "flash": "闪光灯", "custom": "自定义",
                    "colortemp": "K 色温"][key] ?? text
        case .afOperation:
            return ["oneshot": "单次自动对焦", "servo": "伺服自动对焦", "aiservo": "伺服自动对焦",
                    "aifocus": "人工智能自动对焦", "mf": "手动对焦", "manual": "手动对焦"][key] ?? text
        case .afMethod:
            return ["face+tracking": "人脸追踪", "spot": "定点自动对焦", "1point": "单点自动对焦",
                    "expand": "扩展对焦区域", "zone": "区域自动对焦", "wholearea": "全区域自动对焦"][key] ?? text
        case .metering:
            return ["evaluative": "评价测光", "partial": "局部测光", "spot": "点测光",
                    "centerweightedaverage": "中央重点平均测光"][key] ?? text
        case .drive:
            return ["single": "单张拍摄", "continuous": "连续拍摄", "highspeed": "高速连拍",
                    "highspeedcontinuous": "高速连拍", "highspeedcontinuous+": "高速连拍 +",
                    "lowspeedcontinuous": "低速连拍", "selftimer10sec": "10 秒自拍",
                    "selftimer2sec": "2 秒自拍"][key] ?? text
        case .shutterMode:
            return ["mechanical": "机械快门", "electronicfirstcurtain": "电子前帘",
                    "elecfirstcurtain": "电子前帘", "electronic": "电子快门"][key] ?? text
        case .colorSpace:
            return ["srgb": "sRGB", "adobergb": "Adobe RGB"][key] ?? text
        case .soundRecording:
            return ["auto": "自动录音", "manual": "手动录音", "off": "关闭", "disable": "关闭"][key] ?? text
        case .windFilter, .attenuator:
            return ["on": "开启", "off": "关闭", "enable": "开启", "disable": "关闭", "auto": "自动"][key] ?? text
        case .shutterSpeed, .aspectRatio, .movieQuality, .soundLevel, .whiteBalanceShift,
             .styleAuto, .styleStandard, .stylePortrait, .styleLandscape, .styleFineDetail,
             .styleNeutral, .styleFaithful, .styleMonochrome, .styleUser1, .styleUser2, .styleUser3:
            return text
        }
    }
}

struct CameraSetting: Sendable {
    let value: JSONValue
    let ability: JSONValue

    static let unavailable = CameraSetting()

    private init() {
        value = .null
        ability = .null
    }

    init(_ json: JSONValue) throws {
        guard let value = json["value"] else {
            throw CameraError.message("相机返回的设置格式无法识别。")
        }
        self.value = value
        ability = json["ability"] ?? .null
    }

    var selectableValues: [JSONValue] {
        if let values = ability.array {
            return values.filter {
                switch $0 {
                case .string(let text): return !text.isEmpty
                case .number(let number): return number.isFinite
                case .bool: return true
                case .object(let fields): return !fields.isEmpty
                default: return false
                }
            }
        }
        guard let minimum = ability["min"]?.number, minimum.isFinite,
              let maximum = ability["max"]?.number, maximum.isFinite, maximum >= minimum,
              let step = ability["step"]?.number, step.isFinite, step > 0 else { return [] }
        let count = (maximum - minimum) / step
        guard count.isFinite, count <= 200 else { return [] }
        return (0...Int(count.rounded(.down))).map { index in
            let number = minimum + Double(index) * step
            return value.text == nil ? .number(number) : .string(String(format: "%g", number))
        }
    }

    var componentSettings: [String: CameraSetting] {
        guard case .object(let fields) = value, case .object(let ranges) = ability else { return [:] }
        return fields.reduce(into: [:]) { result, field in
            result[field.key] = try? CameraSetting(.object(["value": field.value, "ability": ranges[field.key] ?? .null]))
        }
    }
    var hasEditableComponents: Bool {
        componentSettings.values.contains { component in component.selectableValues.contains { $0 != component.value } }
    }

    func supports(_ desired: JSONValue) -> Bool {
        if case .object(let target) = desired, case .object(let original) = value, case .object = ability {
            guard Set(target.keys) == Set(original.keys), !target.isEmpty else { return false }
            let components = componentSettings
            return target.allSatisfy { key, value in value == original[key] || components[key]?.supports(value) == true }
        }
        if let values = ability.array { return values.contains(desired) }
        if let minimum = ability["min"]?.number,
           let maximum = ability["max"]?.number,
           let number = desired.number {
            guard number.isFinite, minimum.isFinite, maximum.isFinite, minimum <= maximum, number >= minimum, number <= maximum else { return false }
            if let step = ability["step"]?.number {
                guard step.isFinite, step > 0 else { return false }
                let offset = (number - minimum) / step
                return abs(offset - offset.rounded()) < 0.001
            }
            return true
        }
        return value == desired
    }

    func mergingComponents(_ desired: JSONValue) -> JSONValue? {
        guard case .object(let target) = desired, !target.isEmpty,
              case .object(var fields) = value,
              Set(target.keys).isSubset(of: Set(fields.keys)) else { return nil }
        for (key, value) in target { fields[key] = value }
        let merged = JSONValue.object(fields)
        return supports(merged) ? merged : nil
    }

    func exposureValue(thirds: Int) -> JSONValue? {
        let target = Double(thirds) / 3
        return selectableValues.first {
            guard let number = Self.exposureNumber($0) else { return false }
            return abs(number - target) < 0.02
        }
    }

    static func exposureNumber(_ value: JSONValue) -> Double? {
        if case .number(let number) = value { return number }
        guard let text = value.text else { return nil }
        let cleaned = text.replacingOccurrences(of: "EV", with: "")
            .replacingOccurrences(of: "−", with: "-")
            .trimmingCharacters(in: .whitespaces)
        if let number = Double(cleaned) { return number }
        let sign: Double = cleaned.hasPrefix("-") ? -1 : 1
        let unsigned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
        let parts = unsigned.split(whereSeparator: { $0 == "_" || $0 == " " })
        guard !parts.isEmpty, parts.count <= 2 else { return nil }
        func fraction(_ part: Substring) -> Double? {
            let values = part.split(separator: "/")
            if values.count == 1 { return Double(part) }
            guard values.count == 2, let numerator = Double(values[0]),
                  let denominator = Double(values[1]), denominator != 0 else { return nil }
            return numerator / denominator
        }
        guard let first = fraction(parts[0]) else { return nil }
        if parts.count == 1 { return sign * first }
        guard let second = fraction(parts[1]) else { return nil }
        return sign * (first + second)
    }
}

struct CameraSnapshot: Sendable {
    let parameters: [CameraParameter: CameraSetting]
    var style: CameraSetting { parameters[.style] ?? .unavailable }
    var whiteBalance: CameraSetting { parameters[.whiteBalance] ?? .unavailable }
    var temperature: CameraSetting { parameters[.temperature] ?? .unavailable }
    var exposure: CameraSetting { parameters[.exposure] ?? .unavailable }

    func setting(for parameter: CameraParameter) -> CameraSetting? {
        parameters[parameter]
    }

    var styleLabel: String {
        let slot = StyleSlot.allCases.first { $0.cameraValue == style.value.text }
        return slot?.title ?? ["monochrome": "黑白", "landscape": "风光", "portrait": "人像"][style.value.text ?? ""] ?? style.value.text ?? "未知"
    }

    var whiteBalanceLabel: String {
        if whiteBalance.value.text == "colortemp", let kelvin = temperature.value.number {
            return "\(Int(kelvin)) K"
        }
        let labels = ["auto": "自动", "awbwhite": "自动 · 白色优先", "daylight": "日光",
                      "shade": "阴影", "cloudy": "阴天", "tungsten": "钨丝灯",
                      "whitefluorescent": "荧光灯", "flash": "闪光灯", "custom": "自定义"]
        return labels[whiteBalance.value.text ?? ""] ?? whiteBalance.value.text ?? "未知"
    }

    var exposureLabel: String {
        guard let number = CameraSetting.exposureNumber(exposure.value) else {
            return exposure.value.text ?? "未知"
        }
        return Recipe.exposureLabel(Int((number * 3).rounded()))
    }

    var exposureIsLocked: Bool { parameters[.exposure] != nil && (exposure.ability.array?.count ?? 0) <= 1 }
}

enum CameraError: LocalizedError {
    case message(String)
    case connectionLost(String)

    var errorDescription: String? {
        switch self { case .message(let text), .connectionLost(let text): return text }
    }
}
