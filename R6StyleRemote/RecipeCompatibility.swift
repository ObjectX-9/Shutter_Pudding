import Foundation
import SwiftUI

struct RecipePlanField: Identifiable, Sendable {
    enum State: String, Sendable {
        case change = "将修改", unchanged = "已是目标值", keep = "保持当前值"
        case unsupported = "当前不可应用", omitted = "已接受保持当前值"
    }
    let key: String
    let parameter: CameraParameter?
    let before: JSONValue?
    let desired: JSONValue?
    let required: Bool
    let state: State
    let reason: String?
    var id: String { key }
    var title: String { parameter?.title ?? key }
    var currentLabel: String { before.map { parameter?.label(for: $0) ?? $0.displayText } ?? "未读取" }
    var desiredLabel: String { desired.map { parameter?.label(for: $0) ?? $0.displayText } ?? "保持当前值" }
}

struct RecipeApplicationPlan: Sendable {
    let fields: [RecipePlanField]
    let commands: [CameraParameter: JSONValue]
    let errors: [String]
    let omissions: [String: String]
    var canApply: Bool { errors.isEmpty && !commands.isEmpty }
}

extension SavedCameraRecipe {
    var supportedModels: [String] { cameraModels ?? ["EOS R6 Mark II"] }
    var displayBrand: String { brand ?? "佳能" }
    var displayColors: [String] { colorTags ?? [] }
    var kindLabel: String { (derivation == nil ? "" : "衍生 · ") + (slot == nil ? "机内参数配方" : "预装槽位方案") }
    var requiredKeys: Set<String> {
        let configured = configuredParameterKeys
        guard let requiredParameters else { return configured }
        var result = Set(requiredParameters)
        if kelvin != nil, !result.isDisjoint(with: [CameraParameter.whiteBalance.rawValue, CameraParameter.temperature.rawValue]) {
            result.formUnion([CameraParameter.whiteBalance.rawValue, CameraParameter.temperature.rawValue])
        }
        return result
    }
    var configuredParameterKeys: Set<String> {
        var keys = Set((additionalParameters ?? [:]).keys)
        keys.remove("manualSettings")
        if slot != nil || cameraStyle != nil { keys.insert(CameraParameter.style.rawValue) }
        if kelvin != nil { keys.formUnion([CameraParameter.whiteBalance.rawValue, CameraParameter.temperature.rawValue]) }
        if exposureThirds != nil { keys.insert(CameraParameter.exposure.rawValue) }
        return keys
    }
    var searchText: String {
        ([name, summary, source, scene, displayBrand, personalCategory ?? ""] + supportedModels + displayColors).joined(separator: " ")
    }

    func compatibilityErrors(model: String?, firmware: String?) -> [String] {
        guard let model else { return ["请先连接相机，读取机型、固件和当前模式能力。"] }
        func normalized(_ text: String) -> String {
            let value = text.lowercased().filter { $0.isLetter || $0.isNumber }
            if value.contains("eosr6markii") || value.contains("eosr6mark2") || value.contains("eosr6m2") { return "eosr6markii" }
            return value
        }
        var errors: [String] = []
        if !supportedModels.contains(where: { normalized($0) == normalized(model) }) {
            errors.append("配方适用机型为 \(supportedModels.joined(separator: "、"))；当前 \(model) 缺少映射记录，未发送写入。")
        }
        if let minimumFirmware, !minimumFirmware.isEmpty {
            guard let firmware else { return errors + ["未读取到固件版本，无法确认配方要求的 \(minimumFirmware) 或更新版本。"] }
            if firmware.compare(minimumFirmware, options: .numeric) == .orderedAscending { errors.append("配方要求固件 \(minimumFirmware) 或更新版本，当前为 \(firmware)。") }
        }
        return errors
    }

    func plan(for snapshot: CameraSnapshot, omitting requested: Set<String> = []) -> RecipeApplicationPlan {
        var values = additionalParameters ?? [:]
        var manual: [String] = []
        if case .object(let items)? = values.removeValue(forKey: "manualSettings") {
            manual = items.keys.sorted().compactMap { key in items[key]?.text.map { key + " · " + $0 } }
        }
        let allowsFallback = !manual.isEmpty
        var errors: [String] = validationErrors
        func assign(_ parameter: CameraParameter, _ value: JSONValue) {
            if values[parameter.rawValue] != nil { errors.append("\(parameter.title)存在重复定义，请先编辑配方核对。") }
            values[parameter.rawValue] = value
        }
        if slot != nil && cameraStyle != nil { errors.append("预装槽位与内置照片风格不能同时作为目标。") }
        if let slot { assign(.style, .string(slot.cameraValue)) }
        else if let cameraStyle { assign(.style, .string(cameraStyle)) }
        if let kelvin {
            assign(.whiteBalance, .string("colortemp"))
            assign(.temperature, snapshot.temperature.value.text == nil ? .number(Double(kelvin)) : .string(String(kelvin)))
        }
        if let exposureThirds {
            assign(.exposure, snapshot.exposure.exposureValue(thirds: exposureThirds) ?? .number(Double(exposureThirds) / 3))
        }
        let required = requiredKeys
        var omitted = requested
        if kelvin != nil, !omitted.isDisjoint(with: [CameraParameter.whiteBalance.rawValue, CameraParameter.temperature.rawValue]) {
            omitted.formUnion([CameraParameter.whiteBalance.rawValue, CameraParameter.temperature.rawValue])
        }
        for key in required where values[key] == nil { errors.append("必需字段 \(key) 未配置，尚未写入。") }
        var fields: [RecipePlanField] = []
        var commands: [CameraParameter: JSONValue] = [:]
        var differences: [String: String] = [:]
        let manualKelvin = kelvin != nil && (!snapshot.whiteBalance.supports(.string("colortemp"))
            || values[CameraParameter.temperature.rawValue].map { !snapshot.temperature.supports($0) } == true)
        let base = [CameraParameter.style.rawValue, CameraParameter.whiteBalance.rawValue, CameraParameter.temperature.rawValue, CameraParameter.exposure.rawValue]
        let ordered = base + values.keys.filter { !base.contains($0) }.sorted()
        for key in ordered {
            let parameter = CameraParameter(rawValue: key)
            let before = parameter.flatMap { snapshot.setting(for: $0)?.value }
            let mandatory = required.contains(key)
            guard var desired = values[key] else {
                fields.append(.init(key: key, parameter: parameter, before: before, desired: nil, required: false, state: .keep, reason: nil)); continue
            }
            if omitted.contains(key) && !mandatory {
                let note = "目标 \(parameter?.label(for: desired) ?? desired.displayText)；用户主动选择保持当前值。"
                differences[key] = note
                fields.append(.init(key: key, parameter: parameter, before: before, desired: desired, required: false, state: .omitted, reason: note)); continue
            }
            if omitted.contains(key) && mandatory { errors.append("\(parameter?.title ?? key)是必需字段，不能省略。") }
            if allowsFallback, !mandatory, let parameter {
                let setting = snapshot.setting(for: parameter)
                var instruction: String?
                if let styleID = parameter.pictureStyleID, case .object(let parts) = desired {
                    let style = commands[.style]?.text ?? snapshot.style.value.text
                    var writable: [String: JSONValue] = [:]
                    var remaining: [String: JSONValue] = [:]
                    for (name, value) in parts {
                        if style == styleID, setting?.mergingComponents(.object([name: value])) != nil {
                            writable[name] = value
                        } else { remaining[name] = value }
                    }
                    if !remaining.isEmpty {
                        let line = "拍摄 4 › 照片风格 › " + CameraParameter.style.label(for: .string(styleID))
                            + " · " + parameter.label(for: .object(remaining))
                        if writable.isEmpty { instruction = line }
                        else { manual.append(line); desired = .object(writable) }
                    }
                } else if manualKelvin && (parameter == .temperature || parameter == .whiteBalance) {
                    instruction = "拍摄 4 › 白平衡 · K 色温 \(kelvin ?? 0) K"
                } else if setting?.supports(desired) != true {
                    let path: String
                    switch parameter {
                    case .exposure: path = "拍摄 2 › 曝光补偿/AEB"
                    case .whiteBalanceShift: path = "拍摄 4 › 白平衡偏移/包围"
                    case .style, .whiteBalance: path = "拍摄 4 › " + parameter.title
                    default: path = parameter.title
                    }
                    instruction = path + " · " + parameter.label(for: desired)
                }
                if let instruction {
                    if !manual.contains(instruction) { manual.append(instruction) }
                    fields.append(.init(key: key, parameter: parameter, before: before, desired: desired,
                                        required: false, state: .unsupported, reason: "请在机身手动设置"))
                    continue
                }
            }
            if let styleID = parameter?.pictureStyleID {
                let selectedStyle = omitted.contains(CameraParameter.style.rawValue)
                    ? snapshot.style.value.text : slot?.cameraValue ?? cameraStyle ?? snapshot.style.value.text
                guard styleID == selectedStyle,
                      let setting = parameter.flatMap({ snapshot.setting(for: $0) }),
                      let merged = setting.mergingComponents(desired) else {
                    let reason = "风格细节与本次照片风格不匹配，或机身未提供所需字段及范围。"
                    fields.append(.init(key: key, parameter: parameter, before: before, desired: desired,
                                        required: mandatory, state: .unsupported, reason: reason))
                    errors.append((parameter?.title ?? key) + "不可应用；" + reason)
                    continue
                }
                desired = merged
            }
            guard let parameter, let setting = snapshot.setting(for: parameter), setting.supports(desired) else {
                let reason = parameter == nil ? "当前客户端没有此参数的适配实现。" : "当前模式或镜头未提供这个值；不会自动切换模式或 ISO。"
                fields.append(.init(key: key, parameter: parameter, before: before, desired: desired, required: mandatory, state: .unsupported, reason: reason))
                errors.append("\(parameter?.title ?? key)不可应用" + (mandatory ? "（必需）" : "，请明确选择保持当前值后再应用调整版。")); continue
            }
            commands[parameter] = desired
            fields.append(.init(key: key, parameter: parameter, before: before, desired: desired, required: mandatory,
                                state: before == desired ? .unchanged : .change, reason: nil))
        }
        if values.isEmpty { errors.append("配方所有字段均保持当前值，没有待应用参数。") }
        if !manual.isEmpty { differences["手动设置"] = manual.joined(separator: "\n") }
        if commands.isEmpty && errors.isEmpty { errors.append(manual.isEmpty ? "本次没有需要确认的参数；未发送写入。" : "当前没有可自动应用的参数，请按清单手动设置。") }
        return .init(fields: fields, commands: commands, errors: errors, omissions: differences)
    }

    func hasSameVersionContent(as other: SavedCameraRecipe) -> Bool {
        var lhs = self, rhs = other
        lhs.favorite = false; rhs.favorite = false
        lhs.lastUsedAt = nil; rhs.lastUsedAt = nil
        lhs.updatedAt = .distantPast; rhs.updatedAt = .distantPast
        lhs.sourceReference = nil; rhs.sourceReference = nil
        return lhs == rhs
    }
}

extension CameraParameter {
    var unit: String? {
        switch self {
        case .temperature: return "K"
        case .exposure: return "EV"
        case .aperture: return "f 值"
        case .shutterSpeed: return "秒 / 机身快门值"
        case .iso: return "ISO"
        case .whiteBalanceShift: return "机身 BA / GM 坐标"
        default: return nil
        }
    }
}

extension SavedCameraRecipe {
    var validationErrors: [String] {
        var errors: [String] = []
        if !(1...1_000_000).contains(version) { errors.append("配方版本编号无效。") }
        if let derivation {
            if !(1...1_000_000).contains(derivation.sourceVersion) || derivation.sourceName.count > 100 || derivation.targetModel.isEmpty || derivation.targetModel.count > 100 || derivation.sourceModels.count > 20 || derivation.sourceModels.contains(where: { $0.count > 100 }) || (derivation.targetFirmware?.count ?? 0) > 100 || (derivation.targetMode?.count ?? 0) > 1000 || derivation.notes.count > 1000 || derivation.differences.count > 32 || derivation.differences.contains(where: { $0.key.count > 80 || $0.value.count > 1500 }) || derivation.sourceValues.count > 32 || derivation.mappedValues.count > 32 || derivation.sourceRequiredKeys.count > 32 {
                errors.append("衍生来源、目标或差异记录无效。")
            }
            if let data = try? JSONEncoder().encode(derivation), data.count <= 200_000 {} else { errors.append("衍生映射记录过大或包含无效数值。") }
        }
        if let reference = sourceReference {
            let url = URLComponents(string: reference.server)
            if url?.scheme != "https" || url?.host == nil || url?.user != nil || url?.password != nil || url?.query != nil || url?.fragment != nil || reference.server.count > 2000 || UUID(uuidString: reference.postID) == nil || !(1...1_000_000).contains(reference.postVersion) || !["unchecked", "available", "unavailable", "pending"].contains(reference.status) {
                errors.append("社区来源记录无效，请核对服务地址与来源作品版本。")
            }
        }
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 100 { errors.append("配方名称需为 1–100 字。") }
        if summary.count > 4000 || source.count > 300 { errors.append("配方说明或来源过长。") }
        if let kelvin, kelvin <= 0 { errors.append("色温必须为正整数，范围与步长以相机返回为准。") }
        if let cameraModels, cameraModels.isEmpty || cameraModels.count > 20 || cameraModels.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || $0.count > 100 }) { errors.append("请填写至少一个有效的声明机型。") }
        if let colorTags, colorTags.count > 20 || colorTags.contains(where: { $0.count > 80 }) { errors.append("色彩标签过多或过长。") }
        if let minimumFirmware, !minimumFirmware.isEmpty, minimumFirmware.range(of: "^[0-9]+(?:\\.[0-9]+){0,3}$", options: .regularExpression) == nil { errors.append("最低固件请使用数字版本，如 1.7.0。") }
        if let brand, brand.count > 80 { errors.append("品牌名称过长。") }
        if let personalCategory, personalCategory.count > 80 { errors.append("个人分类过长。") }
        if let styleResourceName, styleResourceName.count > 200 { errors.append("风格资源名称过长。") }
        if let cameraStyle, cameraStyle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || cameraStyle.count > 80 { errors.append("照片风格协议值无效。") }
        if slot != nil && cameraStyle != nil { errors.append("照片风格只能选择内置风格或预装槽位其中一种。") }
        if let additionalParameters {
            if additionalParameters.count > 25 || additionalParameters.keys.contains(where: { $0.isEmpty || $0.count > 80 }) { errors.append("附加参数数量或名称无效。") }
            if additionalParameters.values.contains(where: { if case .string(let text) = $0 { return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }; return false }) { errors.append("附加参数的目标值不能为空；不设置时请移除该项。") }
            var base: Set<String> = []
            if slot != nil || cameraStyle != nil { base.insert(CameraParameter.style.rawValue) }
            if kelvin != nil { base.formUnion([CameraParameter.whiteBalance.rawValue, CameraParameter.temperature.rawValue]) }
            if exposureThirds != nil { base.insert(CameraParameter.exposure.rawValue) }
            if !base.isDisjoint(with: additionalParameters.keys) { errors.append("附加参数与照片风格、色温或曝光存在重复定义。") }
            if let shift = additionalParameters[CameraParameter.whiteBalanceShift.rawValue] {
                if case .object(let coordinates) = shift, Set(coordinates.keys) == Set(["ba", "mg"]), coordinates.values.allSatisfy({ value in
                    guard case .number(let number) = value else { return false }
                    return number.isFinite && number.rounded() == number
                }) {} else { errors.append("白平衡偏移需包含 ba、mg 两个整数坐标；应用时再检查机身范围与步长。") }
            }
            for parameter in CameraParameter.allCases where parameter.pictureStyleID != nil {
                guard let value = additionalParameters[parameter.rawValue] else { continue }
                guard case .object(let fields) = value, !fields.isEmpty,
                      Set(fields.keys).isSubset(of: Set(CameraParameter.pictureStyleFields)) else {
                    errors.append(parameter.title + "需包含有效的风格细节字段。")
                    continue
                }
                for (key, value) in fields {
                    if ["filtereffect", "toningeffect"].contains(key) {
                        if value.text?.isEmpty != false { errors.append(CameraParameter.pictureStyleFieldTitle(key) + "需为机身返回的选项。") }
                    } else if case .number(let number) = value, number.isFinite, number.rounded() == number {} else {
                        errors.append(CameraParameter.pictureStyleFieldTitle(key) + "需为整数。")
                    }
                }
            }
            if let data = try? JSONEncoder().encode(additionalParameters) {
                if data.count > 200_000 { errors.append("附加参数数据过大。") }
            } else { errors.append("附加参数包含无法保存的数值或格式。") }
        }
        if let requiredParameters, requiredParameters.count > 25 || !Set(requiredParameters).isSubset(of: configuredParameterKeys) { errors.append("必需字段必须存在于本配方已配置的项目中。") }
        return errors
    }
}


extension SavedCameraRecipe {
    var publicSnapshot: SavedCameraRecipe {
        var value = self
        value.favorite = false; value.lastUsedAt = nil; value.personalCategory = nil; value.slotEvidence = ""
        value.source = "作者自报；未经官方机身验证"
        value.sourceReference = nil
        return value
    }
    var declaredValues: [String: JSONValue] {
        var values = additionalParameters ?? [:]
        values.removeValue(forKey: "manualSettings")
        if let slot { values[CameraParameter.style.rawValue] = .string(slot.cameraValue) }
        else if let cameraStyle { values[CameraParameter.style.rawValue] = .string(cameraStyle) }
        if let kelvin {
            values[CameraParameter.whiteBalance.rawValue] = .string("colortemp")
            values[CameraParameter.temperature.rawValue] = .number(Double(kelvin))
        }
        if let exposureThirds { values[CameraParameter.exposure.rawValue] = .number(Double(exposureThirds) / 3) }
        return values
    }
}


struct RecipeDerivationRecord: Codable, Equatable, Sendable {
    let sourceRecipeID: UUID
    let sourceVersion: Int
    let sourceName: String
    let sourceModels: [String]
    let sourceValues: [String: JSONValue]
    let sourceRequiredKeys: [String]
    let mappedValues: [String: JSONValue]
    let targetModel: String
    let targetFirmware: String?
    let targetMode: String?
    let createdAt: Date
    let differences: [String: String]
    let notes: String
}

struct RecipeDerivationSummary: View {
    @ObserveInjection var inject

    let record: RecipeDerivationRecord
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            sourceInformation
            differences
            parameterSnapshots
            if !record.notes.isEmpty { Text(record.notes).font(.footnote) }
            Text("这是作者保存的参数映射记录，非独立实测或等效色彩证明。后续编辑后的参数以当前版本声明为准。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .enableInjection()
    }
    private var sourceInformation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(record.sourceName) · V\(record.sourceVersion)").font(.headline)
            Text("来源 ID：" + record.sourceRecipeID.uuidString).font(.caption)
            Text("来源声明机型：" + record.sourceModels.joined(separator: "、")).font(.caption)
            Text("目标：\(record.targetModel) / 映射时固件：\(record.targetFirmware ?? "未读取")").font(.caption)
            if let mode = record.targetMode, !mode.isEmpty { Text("映射时模式：" + mode).font(.caption) }
            Text("建立时间：" + record.createdAt.formatted()).font(.caption)
        }
    }
    private var differences: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(record.differences.keys.sorted(), id: \.self) { key in
                let title = CameraParameter(rawValue: key)?.title ?? key
                let detail = record.differences[key] ?? ""
                Text("\(title)：\(detail)").font(.caption)
            }
            if record.differences.isEmpty { Text("建立时参数保持同值；不同机型的色彩仍可能不同。").font(.caption) }
        }
    }
    private var parameterSnapshots: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup("建立映射时的完整来源参数") {
                ForEach(record.sourceValues.keys.sorted(), id: \.self) { key in
                    Text(parameterText(key, source: true)).font(.caption)
                }
            }
            DisclosureGroup("建立映射时的完整目标参数") {
                ForEach(record.mappedValues.keys.sorted(), id: \.self) { key in
                    Text(parameterText(key, source: false)).font(.caption)
                }
            }
        }
    }
    private func parameterText(_ key: String, source: Bool) -> String {
        let parameter = CameraParameter(rawValue: key)
        let value = (source ? record.sourceValues[key] : record.mappedValues[key]) ?? .null
        var title = parameter?.title ?? key
        if source { title += record.sourceRequiredKeys.contains(key) ? "（源配方必需）" : "（源配方可选）" }
        let label = parameter?.label(for: value) ?? value.displayText
        return title + "：" + label
    }
}

struct RecipeDerivationView: View {
    @ObserveInjection var inject

    let source: SavedCameraRecipe
    @ObservedObject var camera: CameraStore
    @ObservedObject private var library = CameraRecipeLibrary.shared
    @State private var selected: [String: JSONValue] = [:]
    @State private var name = ""
    @State private var notes = ""
    @State private var resourceName = ""
    @State private var accepted = false
    @State private var message: String?
    @State private var saved: SavedCameraRecipe?
    @State private var recipeID = UUID()
    private var keys: [String] {
        var result = Set(source.declaredValues.keys)
        if result.contains(CameraParameter.temperature.rawValue) { result.insert(CameraParameter.whiteBalance.rawValue) }
        return result.sorted()
    }
    private func value(_ key: String) -> JSONValue? {
        source.declaredValues[key] ?? (key == CameraParameter.whiteBalance.rawValue && source.declaredValues[CameraParameter.temperature.rawValue] != nil ? .string("colortemp") : nil)
    }
    private func options(_ key: String) -> [JSONValue] {
        guard let parameter = CameraParameter(rawValue: key), let setting = camera.snapshot?.setting(for: parameter),
              camera.capabilities.contains(where: { $0.id == parameter.resource && $0.canWrite }) else { return [] }
        var values = setting.selectableValues
        if setting.value != .null, !values.contains(setting.value), setting.supports(setting.value) { values.append(setting.value) }
        return values
    }
    var body: some View {
        Form {
            Section("来源与目标") {
                Text(source.name + " · V\(source.version)")
                Text("来源机型：" + source.supportedModels.joined(separator: "、")).font(.caption)
                LabeledContent("目标机型", value: camera.cameraName ?? "请先连接目标相机")
                LabeledContent("目标固件（设备返回）", value: camera.firmware ?? "未读取")
                if !camera.isConnected { Button("连接目标相机") { PhotographyNavigation.open("connection") } }
                else { Button("重新读取目标能力") { camera.refresh() }.disabled(camera.isBusy) }
                Text("按目标机身当前可写能力选择参数。省略源配方的必需字段也会明确记录为衍生差异；不能据此认定完整复现原配方。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("衍生配方") {
                TextField("名称", text: $name)
                TextField("映射与试拍说明（最多 1000 字）", text: $notes, axis: .vertical)
                TextField("若选择用户定义槽位：所需风格资源名称", text: $resourceName)
                Text("用户定义槽位必须另行准备并在应用页核对；这里不上传、覆盖或证明槽位文件内容。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("逐项映射") {
                ForEach(keys, id: \.self) { key in mappingRow(key) }
            }
            Section("保存与下一步") {
                Toggle("已理解参数差异，按近似衍生版本保存，不承诺等效色彩", isOn: $accepted)
                Button("保存衍生配方与独立映射记录") { save() }
                    .disabled(!accepted || !camera.isConnected || camera.isBusy || selected.isEmpty || saved != nil)
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if let saved { NavigationLink("查看已保存版本、兼容检查与主动应用") { SavedCameraRecipeDetail(recipe: saved, camera: camera) } }
            }
        }.navigationTitle("机型参数映射")
            .task(id: camera.albumSessionID) { initialize() }
            .onChange(of: selected) { _, _ in accepted = false; saved = nil }
            .onChange(of: name) { _, _ in saved = nil }
            .onChange(of: notes) { _, _ in saved = nil }
            .onChange(of: resourceName) { _, _ in accepted = false; saved = nil }
        .enableInjection()
    }
    private func label(_ key: String, _ value: JSONValue?) -> String {
        guard let value else { return "不映射，保持目标相机当前值" }
        return CameraParameter(rawValue: key)?.label(for: value) ?? String(value.displayText.prefix(250))
    }
    private func mappingRow(_ key: String) -> some View {
        let choices = options(key)
        return VStack(alignment: .leading, spacing: 9) {
            Text((CameraParameter(rawValue: key)?.title ?? key) + (source.requiredKeys.contains(key) ? " · 源配方必需" : " · 源配方可选 / 前置条件")).font(.headline)
            Text("来源：" + label(key, value(key))).font(.caption)
            Text("目标：" + label(key, selected[key])).font(.caption)
            Menu("选择目标值") {
                Button("不映射，保留当前值并记录差异") { selected.removeValue(forKey: key) }
                ForEach(choices.indices, id: \.self) { index in
                    Button(label(key, choices[index])) { selected[key] = choices[index] }
                }
            }.disabled(!camera.isConnected || camera.isBusy)
            if key == CameraParameter.whiteBalanceShift.rawValue, selected[key] != nil {
                WBShiftValueEditor(value: Binding(get: { selected[key] ?? .object(["ba": .number(0), "mg": .number(0)]) }, set: { selected[key] = $0 }), setting: camera.snapshot?.setting(for: .whiteBalanceShift))
            }
            if choices.isEmpty { Text("当前目标未提供可写选项；未知字段和不可写项不能推定对应关系。").font(.caption).foregroundStyle(.secondary) }
        }.padding(.vertical, 4)
    }
    private func initialize() {
        saved = nil; accepted = false; selected = [:]
        name = String((source.name + " · 衍生版").prefix(100))
        resourceName = source.styleResourceName ?? source.slot?.fileName ?? ""
        guard let snapshot = camera.snapshot else { return }
        let plan = source.plan(for: snapshot)
        for key in keys {
            let desired = plan.fields.first(where: { $0.key == key })?.desired ?? value(key)
            guard let desired else { continue }
            let choices = options(key)
            if key == CameraParameter.whiteBalanceShift.rawValue,
               camera.capabilities.contains(where: { $0.id == CameraParameter.whiteBalanceShift.resource && $0.canWrite }),
               snapshot.setting(for: .whiteBalanceShift)?.supports(desired) == true { selected[key] = desired }
            else if choices.contains(desired) { selected[key] = desired }
            else if let parameter = CameraParameter(rawValue: key), let match = choices.first(where: {
                if parameter == .exposure { return CameraSetting.exposureNumber($0) == CameraSetting.exposureNumber(desired) }
                if parameter == .temperature { return $0.number == desired.number }
                return false
            }) { selected[key] = match }
        }
    }
    private func same(_ key: String, _ lhs: JSONValue, _ rhs: JSONValue) -> Bool {
        if key == CameraParameter.exposure.rawValue, let a = CameraSetting.exposureNumber(lhs), let b = CameraSetting.exposureNumber(rhs) { return abs(a - b) < 0.001 }
        if key == CameraParameter.temperature.rawValue, let a = lhs.number, let b = rhs.number { return abs(a - b) < 0.001 }
        return lhs == rhs
    }
    private func save() {
        guard accepted, camera.isConnected, !camera.isBusy, let model = camera.cameraName, let snapshot = camera.snapshot else { return }
        do {
            guard !selected.isEmpty else { throw CameraError.message("请至少选择一个映射目标。") }
            for (key, target) in selected {
                guard let parameter = CameraParameter(rawValue: key), let setting = snapshot.setting(for: parameter), setting.supports(target),
                      camera.capabilities.contains(where: { $0.id == parameter.resource && $0.canWrite }) else { throw CameraError.message("目标能力已变化，请重新核对 " + key + "。") }
            }
            var result = SavedCameraRecipe(id: recipeID, version: 1, name: name.trimmingCharacters(in: .whitespacesAndNewlines), summary: source.summary, scene: source.scene,
                source: String(("衍生自：" + source.name + " · " + source.versionID).prefix(300)), favorite: false, updatedAt: Date(), slotEvidence: "")
            result.brand = "佳能"; result.cameraModels = [model]; result.colorTags = source.colorTags
            result.sourceReference = source.sourceReference
            var additional = selected
            if let style = additional.removeValue(forKey: CameraParameter.style.rawValue) {
                guard let text = style.text else { throw CameraError.message("照片风格目标必须是机身返回的协议标识。") }
                if let slot = StyleSlot.allCases.first(where: { $0.cameraValue == text }) {
                    let file = resourceName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !file.isEmpty else { throw CameraError.message("请填写目标槽位需要的风格资源名称，再到应用页核对。") }
                    result.slot = slot; result.styleResourceName = file
                } else {
                    guard !text.hasPrefix("userdef") else { throw CameraError.message("此用户定义槽位尚无本客户端映射。") }
                    result.cameraStyle = text
                }
            }
            if let temperature = additional[CameraParameter.temperature.rawValue] {
                guard additional[CameraParameter.whiteBalance.rawValue]?.text == "colortemp", let number = temperature.number,
                      let kelvin = Int(exactly: number), kelvin > 0 else {
                    throw CameraError.message("映射色温时需同时选择 K 白平衡，以及机身当前支持的正整数色温。")
                }
                result.kelvin = kelvin
                additional.removeValue(forKey: CameraParameter.whiteBalance.rawValue); additional.removeValue(forKey: CameraParameter.temperature.rawValue)
            }
            if let exposure = additional[CameraParameter.exposure.rawValue], let number = CameraSetting.exposureNumber(exposure), number.isFinite {
                let thirds = (number * 3).rounded()
                if abs(number * 3 - thirds) < 0.001, let value = Int(exactly: thirds) { result.exposureThirds = value; additional.removeValue(forKey: CameraParameter.exposure.rawValue) }
            }
            result.additionalParameters = additional.isEmpty ? nil : additional
            let required = source.requiredKeys.intersection(Set(selected.keys))
            result.requiredParameters = required == Set(selected.keys) ? nil : required.sorted()
            var differences: [String: String] = [:]
            for key in Set(source.declaredValues.keys).union(selected.keys).sorted() {
                if let original = source.declaredValues[key], let target = selected[key], same(key, original, target) { continue }
                differences[key] = String(("来源 " + label(key, source.declaredValues[key]) + " → 衍生 " + label(key, selected[key])).prefix(1500))
            }
            let mode = ["shooting/settings/shootingmodedial", "shooting/settings/shootingmode"].compactMap { camera.telemetry[$0]?["value"]?.displayText }.joined(separator: " · ")
            result.derivation = RecipeDerivationRecord(sourceRecipeID: source.id, sourceVersion: source.version, sourceName: source.name,
                sourceModels: source.supportedModels, sourceValues: source.declaredValues, sourceRequiredKeys: source.requiredKeys.sorted(), mappedValues: selected,
                targetModel: model, targetFirmware: camera.firmware, targetMode: mode.isEmpty ? nil : String(mode.prefix(1000)), createdAt: Date(), differences: differences, notes: notes)
            guard result.validationErrors.isEmpty else { throw CameraError.message(result.validationErrors.joined(separator: "\n")) }
            guard library.retainVersion(source), library.save(result) else { throw CameraError.message(library.error ?? "衍生版本未能保存。") }
            saved = library.recipes.first { $0.id == recipeID }
            message = "衍生配方和来源版本已保存在本机；未向相机写入任何参数。"
        } catch { message = error.localizedDescription }
    }
}


struct WBShiftValueEditor: View {
    @ObserveInjection var inject

    @Binding var value: JSONValue
    let setting: CameraSetting?
    private func number(_ key: String) -> Binding<Int> {
        Binding(get: {
            guard let raw = value[key]?.number, raw.isFinite, abs(raw) < 1_000_000 else { return 0 }
            return Int(raw)
        }, set: { number in
            var fields: [String: JSONValue]
            if case .object(let existing) = value { fields = existing } else { fields = [:] }
            fields[key] = .number(Double(number)); value = .object(fields)
        })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(["ba", "mg"], id: \.self) { key in
                let title = key == "ba" ? "BA · 蓝 / 琥珀轴" : "GM · 绿 / 品红轴（mg）"
                if let component = setting?.componentSettings[key], !component.selectableValues.isEmpty {
                    Menu(title + "：" + (value[key]?.displayText ?? "未设置")) {
                        ForEach(component.selectableValues.indices, id: \.self) { index in
                            let option = component.selectableValues[index]
                            Button(option.displayText) {
                                var fields: [String: JSONValue]
                                if case .object(let existing) = value { fields = existing } else { fields = [:] }
                                fields[key] = option; value = .object(fields)
                            }
                        }
                    }
                    Text("设备范围：" + component.ability.displayText).font(.caption).foregroundStyle(.secondary)
                } else { TextField(title + "整数坐标", value: number(key), format: .number).keyboardType(.numbersAndPunctuation) }
            }
            Text("坐标使用机身原始 BA / GM 数值；正负方向对照本人机身网格。不是手机后期的色温 / tint 数值；未取得范围时，填写仅作为声明，应用前仍须通过设备能力检查。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .enableInjection()
    }
}

struct CameraWhiteBalanceShiftView: View {
    @ObserveInjection var inject

    @ObservedObject var camera: CameraStore
    @ObservedObject private var capture: CameraCaptureStore
    @State private var draft: JSONValue = .object(["ba": .number(0), "mg": .number(0)])
    @State private var baseline: JSONValue?
    init(camera: CameraStore) { self.camera = camera; capture = camera.capture }
    private var setting: CameraSetting? { camera.snapshot?.setting(for: .whiteBalanceShift) }
    private var canApply: Bool {
        guard case .object(let coordinates) = draft, Set(coordinates.keys) == Set(["ba", "mg"]), coordinates.values.allSatisfy({ value in
            guard case .number(let number) = value else { return false }
            return number.isFinite && number.rounded() == number
        }) else { return false }
        return camera.isConnected && !camera.isBusy && !capture.isBusy && !capture.recordingMayBeActive
            && setting?.supports(draft) == true && camera.capabilities.contains { $0.id == CameraParameter.whiteBalanceShift.resource && $0.canWrite }
    }
    var body: some View {
        Form {
            Section("设备当前值") {
                Text(setting.map { CameraParameter.whiteBalanceShift.label(for: $0.value) } ?? "未读取当前偏移")
                Button("重新读取机身设置") { camera.refresh() }.disabled(!camera.isConnected || camera.isBusy)
            }
            Section("本次偏移草案") {
                WBShiftValueEditor(value: $draft, setting: setting).disabled(camera.isBusy || capture.isBusy)
                if let baseline, let current = setting?.value, baseline != current, current != draft {
                    Text("机身值在编辑期间已变化，请对照当前值。使用最新值会放弃手机草案。").font(.caption).foregroundStyle(.secondary)
                }
                Button("放弃草案并使用最新机身值") { if let setting { draft = setting.value; baseline = setting.value } }.disabled(setting == nil || camera.isBusy)
                Button("应用 BA / GM 草案并读回") { camera.set(.whiteBalanceShift, value: draft) }.disabled(!canApply || setting?.value == draft)
                Text(camera.notice).font(.footnote).foregroundStyle(.secondary)
                Text("仅在主动应用后写入 BA / GM；色温、白平衡模式与其他参数保持当前值。相机忙碌或录像状态不明时限制冲突操作。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.navigationTitle("白平衡偏移")
            .task(id: camera.albumSessionID) { if let setting { draft = setting.value; baseline = setting.value } }
            .onChange(of: setting?.value) { _, value in
                guard let value else { return }
                if baseline == nil || baseline == draft || value == draft { draft = value; baseline = value }
            }
        .enableInjection()
    }
}
