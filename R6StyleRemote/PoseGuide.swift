import SwiftUI
import Vision
import ImageIO

enum PoseGuideJoint: String, CaseIterable, Hashable, Codable, Sendable {
    case nose, neck, leftShoulder, rightShoulder, leftElbow, rightElbow, leftWrist, rightWrist
    case leftHip, rightHip, leftKnee, rightKnee, leftAnkle, rightAnkle

    static let sidePairs: [(PoseGuideJoint, PoseGuideJoint)] = [
        (.leftShoulder, .rightShoulder), (.leftElbow, .rightElbow), (.leftWrist, .rightWrist),
        (.leftHip, .rightHip), (.leftKnee, .rightKnee), (.leftAnkle, .rightAnkle)
    ]
}

struct PoseGuideConfiguration: Equatable, Sendable {
    var enabled = false
    var templateID = "standing-natural" {
        didSet { if templateID != oldValue { resetPlacement() } }
    }
    var compositionID = "center" {
        didSet { if compositionID != oldValue { resetPlacement() } }
    }
    var frameFormat = GuideFrameFormat.original {
        didSet { if frameFormat != oldValue { resetPlacement() } }
    }
    var center = CGPoint(x: 0.5, y: 0.5)
    var scale = 1.0
    var opacity = 0.7
    var mirrored = false
    var adjusting = false

    var template: PoseGuideTemplate {
        PoseGuideTemplate.all.first { $0.id == templateID } ?? PoseGuideTemplate.all[0]
    }

    var composition: CompositionGuideTemplate {
        CompositionGuideTemplate.all.first { $0.id == compositionID } ?? CompositionGuideTemplate.all[0]
    }

    mutating func selectTemplate(_ pose: PoseGuideTemplate) {
        templateID = pose.id
        compositionID = pose.suggestedCompositionID
        enabled = true
        resetPlacement()
    }

    mutating func resetPlacement() {
        center = composition.subjectCenter; scale = 1; mirrored = false; adjusting = false
    }
}

struct PoseGuideTemplate: Identifiable, Sendable {
    let id: String
    private let fallbackName: String
    let category: String
    private let fallbackInstruction: String
    private let fallbackJoints: [PoseGuideJoint: CGPoint]

    var name: String { PoseArtworkCatalog.entries[id]?.name ?? fallbackName }
    var instruction: String { PoseArtworkCatalog.entries[id]?.instruction ?? fallbackInstruction }
    var scene: String { PoseArtworkCatalog.entries[id]?.scene ?? "艺术中心" }
    var sceneIntent: String { PoseArtworkCatalog.entries[id]?.sceneIntent ?? "" }
    var suggestedCompositionID: String { PoseArtworkCatalog.entries[id]?.suggestedCompositionID ?? "center" }
    var order: Int { PoseArtworkCatalog.entries[id]?.order ?? 0 }

    var joints: [PoseGuideJoint: CGPoint] {
        if let geometry = PoseReferenceRegistry.shared.geometry(for: id), !geometry.joints.isEmpty { return geometry.joints }
        return fallbackJoints
    }

    static let categories = ["站姿", "坐姿", "半身"]
    static let scenes = ["艺术中心", "咖啡店", "餐厅", "街头", "公园", "旅行"]
    static var library: [PoseGuideTemplate] { all.sorted { $0.order < $1.order } }
    static let limbs: [(PoseGuideJoint, PoseGuideJoint)] = [
        (.neck, .leftShoulder), (.neck, .rightShoulder), (.leftShoulder, .rightShoulder),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
        (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.leftShoulder, .leftHip), (.rightShoulder, .rightHip), (.leftHip, .rightHip),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.rightHip, .rightKnee), (.rightKnee, .rightAnkle)
    ]
    private static let outlineLimbs: [(PoseGuideJoint, PoseGuideJoint)] = [
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist),
        (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle),
        (.rightHip, .rightKnee), (.rightKnee, .rightAnkle)
    ]

    static let all: [PoseGuideTemplate] = {
        typealias J = PoseGuideJoint
        func pose(_ id: String, _ name: String, _ category: String, _ instruction: String,
                  _ changes: [(J, CGFloat, CGFloat)] = []) -> PoseGuideTemplate {
            var points: [J: CGPoint] = [
                .nose: CGPoint(x: 0.5, y: 0.12), .neck: CGPoint(x: 0.5, y: 0.22),
                .leftShoulder: CGPoint(x: 0.4, y: 0.26), .rightShoulder: CGPoint(x: 0.6, y: 0.26),
                .leftElbow: CGPoint(x: 0.34, y: 0.43), .rightElbow: CGPoint(x: 0.66, y: 0.43),
                .leftWrist: CGPoint(x: 0.3, y: 0.59), .rightWrist: CGPoint(x: 0.7, y: 0.59),
                .leftHip: CGPoint(x: 0.43, y: 0.57), .rightHip: CGPoint(x: 0.57, y: 0.57),
                .leftKnee: CGPoint(x: 0.42, y: 0.75), .rightKnee: CGPoint(x: 0.58, y: 0.75),
                .leftAnkle: CGPoint(x: 0.41, y: 0.94), .rightAnkle: CGPoint(x: 0.59, y: 0.94)
            ]
            if category == "坐姿" {
                points.merge([
                    .nose: CGPoint(x: 0.5, y: 0.17), .neck: CGPoint(x: 0.5, y: 0.28),
                    .leftShoulder: CGPoint(x: 0.39, y: 0.31), .rightShoulder: CGPoint(x: 0.61, y: 0.31),
                    .leftElbow: CGPoint(x: 0.33, y: 0.47), .rightElbow: CGPoint(x: 0.67, y: 0.47),
                    .leftWrist: CGPoint(x: 0.38, y: 0.6), .rightWrist: CGPoint(x: 0.62, y: 0.6),
                    .leftHip: CGPoint(x: 0.42, y: 0.6), .rightHip: CGPoint(x: 0.58, y: 0.6),
                    .leftKnee: CGPoint(x: 0.31, y: 0.73), .rightKnee: CGPoint(x: 0.69, y: 0.73),
                    .leftAnkle: CGPoint(x: 0.3, y: 0.94), .rightAnkle: CGPoint(x: 0.7, y: 0.94)
                ]) { _, new in new }
            } else if category == "半身" {
                points = [
                    .nose: CGPoint(x: 0.5, y: 0.14), .neck: CGPoint(x: 0.5, y: 0.3),
                    .leftShoulder: CGPoint(x: 0.3, y: 0.34), .rightShoulder: CGPoint(x: 0.7, y: 0.34),
                    .leftElbow: CGPoint(x: 0.2, y: 0.62), .rightElbow: CGPoint(x: 0.8, y: 0.62),
                    .leftWrist: CGPoint(x: 0.3, y: 0.84), .rightWrist: CGPoint(x: 0.7, y: 0.84),
                    .leftHip: CGPoint(x: 0.34, y: 0.94), .rightHip: CGPoint(x: 0.66, y: 0.94)
                ]
            }
            for (joint, x, y) in changes { points[joint] = CGPoint(x: x, y: y) }
            return PoseGuideTemplate(id: id, fallbackName: name, category: category, fallbackInstruction: instruction, fallbackJoints: points)
        }
        let builtIn = [
            pose("standing-natural", "自然站立", "站姿", "双肩放松，双手自然垂下，双脚轻轻分开。"),
            pose("standing-hip", "单手叉腰", "站姿", "一只手扶腰，另一只手自然垂下。", [(.leftElbow, 0.25, 0.4), (.leftWrist, 0.43, 0.53)]),
            pose("standing-both-hips", "双手扶腰", "站姿", "双手轻扶腰部，手肘自然向两侧打开。", [(.leftElbow, 0.25, 0.4), (.leftWrist, 0.43, 0.53), (.rightElbow, 0.75, 0.4), (.rightWrist, 0.57, 0.53)]),
            pose("standing-wave", "抬手招呼", "站姿", "一只手抬到头旁，手掌放松。", [(.leftElbow, 0.25, 0.3), (.leftWrist, 0.24, 0.12)]),
            pose("standing-stretch", "向上伸展", "站姿", "双臂向上打开，肩膀放松，不要耸肩。", [(.leftElbow, 0.32, 0.14), (.leftWrist, 0.26, 0.03), (.rightElbow, 0.68, 0.14), (.rightWrist, 0.74, 0.03)]),
            pose("standing-hair", "轻扶头发", "站姿", "一只手轻放头侧，另一只手自然垂下。", [(.leftElbow, 0.24, 0.24), (.leftWrist, 0.43, 0.12)]),
            pose("standing-both-hair", "双手扶发", "站姿", "双手轻放头侧，手肘向外展开。", [(.leftElbow, 0.24, 0.23), (.leftWrist, 0.43, 0.12), (.rightElbow, 0.76, 0.23), (.rightWrist, 0.57, 0.12)]),
            pose("standing-open", "张开双臂", "站姿", "双臂向两侧打开，手肘微微弯曲。", [(.leftElbow, 0.24, 0.3), (.leftWrist, 0.07, 0.24), (.rightElbow, 0.76, 0.3), (.rightWrist, 0.93, 0.24)]),
            pose("standing-fold", "轻抱双臂", "站姿", "双臂在胸前轻轻交叠，保持肩部放松。", [(.leftElbow, 0.34, 0.45), (.leftWrist, 0.6, 0.36), (.rightElbow, 0.66, 0.45), (.rightWrist, 0.4, 0.36)]),
            pose("standing-step", "迈步瞬间", "站姿", "一只脚向前迈，双手随步伐自然摆动。", [(.leftWrist, 0.25, 0.55), (.rightWrist, 0.72, 0.62), (.leftKnee, 0.33, 0.75), (.leftAnkle, 0.25, 0.92), (.rightKnee, 0.61, 0.75), (.rightAnkle, 0.67, 0.94)]),
            pose("standing-cross", "交叉站姿", "站姿", "双脚轻轻交叉，把重心放在一条腿上。", [(.leftKnee, 0.5, 0.75), (.leftAnkle, 0.6, 0.94), (.rightKnee, 0.52, 0.75), (.rightAnkle, 0.44, 0.94)]),
            pose("standing-point", "指向远处", "站姿", "一只手臂向侧方伸出，手腕轻轻放松。", [(.rightElbow, 0.77, 0.29), (.rightWrist, 0.94, 0.23)]),
            pose("sitting-natural", "自然坐姿", "坐姿", "选择稳固座位，双手放在腿旁，肩膀放松。"),
            pose("sitting-together", "并膝坐姿", "坐姿", "双膝自然靠拢，双手轻放腿上。", [(.leftKnee, 0.47, 0.73), (.rightKnee, 0.55, 0.73), (.leftAnkle, 0.43, 0.94), (.rightAnkle, 0.55, 0.94)]),
            pose("sitting-cross", "交叠双腿", "坐姿", "坐稳后轻轻交叠双腿，双手自然放置。", [(.leftKnee, 0.6, 0.73), (.rightKnee, 0.52, 0.73), (.leftAnkle, 0.72, 0.92), (.rightAnkle, 0.43, 0.94)]),
            pose("sitting-cheek", "单手托腮", "坐姿", "一只手轻托脸侧，手肘自然弯曲。", [(.leftElbow, 0.28, 0.48), (.leftWrist, 0.43, 0.2)]),
            pose("sitting-hair", "坐姿扶发", "坐姿", "抬起一只手轻扶头发，另一只手放在腿上。", [(.rightElbow, 0.77, 0.32), (.rightWrist, 0.57, 0.16)]),
            pose("sitting-hands", "双手交握", "坐姿", "双手在腿前自然交握，双膝轻轻靠拢。", [(.leftWrist, 0.48, 0.65), (.rightWrist, 0.52, 0.65), (.leftKnee, 0.45, 0.74), (.rightKnee, 0.55, 0.74)]),
            pose("portrait-natural", "自然半身", "半身", "腰部以上入镜，双肩舒展，双手自然放置。"),
            pose("portrait-cheek", "半身托腮", "半身", "一只手轻托脸侧，另一只手自然放低。", [(.leftElbow, 0.16, 0.58), (.leftWrist, 0.41, 0.23)]),
            pose("portrait-hair", "半身扶发", "半身", "一只手轻扶头侧，手肘向外打开。", [(.rightElbow, 0.88, 0.3), (.rightWrist, 0.58, 0.12)]),
            pose("portrait-fold", "半身抱臂", "半身", "双臂在胸前自然交叠，肩膀放松。", [(.leftElbow, 0.22, 0.68), (.leftWrist, 0.68, 0.48), (.rightElbow, 0.78, 0.68), (.rightWrist, 0.32, 0.48)]),
            pose("portrait-heart", "胸前比心", "半身", "双手靠近胸前，手肘自然向外打开。", [(.leftElbow, 0.2, 0.58), (.leftWrist, 0.46, 0.44), (.rightElbow, 0.8, 0.58), (.rightWrist, 0.54, 0.44)]),
            pose("portrait-wave", "半身招手", "半身", "抬起一只手到脸旁，轻松地向镜头打招呼。", [(.leftElbow, 0.13, 0.42), (.leftWrist, 0.18, 0.15)]),
            pose("standing-front-hands", "身前交握", "站姿", "双手在身前自然交握，双肩轻轻放松。", [(.leftElbow, 0.35, 0.44), (.rightElbow, 0.65, 0.44), (.leftWrist, 0.48, 0.59), (.rightWrist, 0.52, 0.59)]),
            pose("standing-pocket", "轻扶口袋", "站姿", "一只手轻扶口袋边缘，另一只手自然放松。", [(.rightElbow, 0.7, 0.42), (.rightWrist, 0.58, 0.57)]),
            pose("standing-overhead", "头顶合手", "站姿", "双手在头顶上方靠近，手肘自然弯曲。", [(.leftElbow, 0.25, 0.13), (.rightElbow, 0.75, 0.13), (.leftWrist, 0.47, 0.02), (.rightWrist, 0.53, 0.02)]),
            pose("standing-chest", "轻扶胸前", "站姿", "一只手轻放胸前，另一只手自然垂下。", [(.leftElbow, 0.3, 0.43), (.leftWrist, 0.52, 0.32)]),
            pose("standing-relaxed-leg", "单腿放松", "站姿", "一条腿承重，另一条腿稍向侧方伸出。", [(.leftKnee, 0.35, 0.75), (.leftAnkle, 0.25, 0.93), (.rightKnee, 0.57, 0.76), (.rightAnkle, 0.57, 0.95)]),
            pose("standing-shoulder", "轻搭肩头", "站姿", "一只手轻搭另一侧肩头，手肘自然下垂。", [(.leftElbow, 0.36, 0.43), (.leftWrist, 0.59, 0.27)]),
            pose("sitting-knees", "双手扶膝", "坐姿", "双手轻放膝盖，保持上身舒展。", [(.leftElbow, 0.3, 0.51), (.rightElbow, 0.7, 0.51), (.leftWrist, 0.31, 0.7), (.rightWrist, 0.69, 0.7)]),
            pose("sitting-open", "坐姿展臂", "坐姿", "双手向两侧自然展开，肩膀保持放松。", [(.leftElbow, 0.24, 0.37), (.rightElbow, 0.76, 0.37), (.leftWrist, 0.1, 0.3), (.rightWrist, 0.9, 0.3)]),
            pose("sitting-support", "单手撑坐", "坐姿", "坐稳后，一只手轻撑座面，另一只手放在腿上。", [(.rightElbow, 0.73, 0.47), (.rightWrist, 0.78, 0.63)]),
            pose("sitting-ankles", "脚踝交叠", "坐姿", "双膝轻轻靠拢，脚踝自然交叠。", [(.leftKnee, 0.45, 0.74), (.rightKnee, 0.55, 0.74), (.leftAnkle, 0.56, 0.94), (.rightAnkle, 0.44, 0.94)]),
            pose("sitting-stretch", "坐姿伸展", "坐姿", "双臂轻轻抬起，身体保持坐稳。", [(.leftElbow, 0.29, 0.21), (.rightElbow, 0.71, 0.21), (.leftWrist, 0.3, 0.05), (.rightWrist, 0.7, 0.05)]),
            pose("sitting-wave", "坐姿招手", "坐姿", "一只手抬到脸旁，另一只手自然放在腿上。", [(.leftElbow, 0.25, 0.34), (.leftWrist, 0.24, 0.16)]),
            pose("portrait-both-cheeks", "双手托脸", "半身", "双手轻靠脸侧，手肘自然向下。", [(.leftElbow, 0.24, 0.6), (.rightElbow, 0.76, 0.6), (.leftWrist, 0.39, 0.23), (.rightWrist, 0.61, 0.23)]),
            pose("portrait-open", "半身展臂", "半身", "双手向两侧舒展，手肘稍稍弯曲。", [(.leftElbow, 0.16, 0.4), (.rightElbow, 0.84, 0.4), (.leftWrist, 0.04, 0.26), (.rightWrist, 0.96, 0.26)]),
            pose("portrait-chest", "手放胸前", "半身", "一只手轻放胸前，另一只手放松。", [(.leftElbow, 0.21, 0.63), (.leftWrist, 0.53, 0.42)]),
            pose("portrait-hands", "半身交握", "半身", "双手在身前轻轻交握，身体自然舒展。", [(.leftElbow, 0.24, 0.67), (.rightElbow, 0.76, 0.67), (.leftWrist, 0.47, 0.8), (.rightWrist, 0.53, 0.8)]),
            pose("portrait-shoulder", "半身搭肩", "半身", "一只手轻搭另一侧肩部，双肩保持放松。", [(.leftElbow, 0.28, 0.62), (.leftWrist, 0.68, 0.35)]),
            pose("portrait-collar", "轻理衣领", "半身", "双手轻放衣领附近，手肘向下自然打开。", [(.leftElbow, 0.2, 0.61), (.rightElbow, 0.8, 0.61), (.leftWrist, 0.41, 0.38), (.rightWrist, 0.59, 0.38)])
        ]
        let existingIDs = Set(builtIn.map(\.id))
        let additional = PoseArtworkCatalog.entries.values
            .filter { !existingIDs.contains($0.id) }
            .sorted { $0.order < $1.order }
            .map { pose($0.id, $0.name, $0.category ?? "站姿", $0.instruction) }
        return builtIn + additional
    }()

    var bounds: CGRect {
        if let geometry = PoseReferenceRegistry.shared.geometry(for: id), !geometry.joints.isEmpty { return geometry.bounds }
        var result = CGRect.null
        for (joint, point) in joints {
            let radius: CGFloat = joint == .nose ? 0.06 : 0.025
            result = result.union(CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
        }
        return result
    }

    static func unit(in size: CGSize, configuration: PoseGuideConfiguration) -> CGFloat {
        let frame = configuration.frameFormat.rect(in: size)
        let bounds = configuration.template.bounds
        let composition = configuration.composition
        let automatic = min(frame.height * composition.subjectHeight / bounds.height,
                            frame.width * composition.subjectWidth / bounds.width)
        return min(automatic * CGFloat(configuration.scale), frame.width * 0.94 / bounds.width, frame.height * 0.94 / bounds.height)
    }

    func artworkFrame(in size: CGSize, configuration: PoseGuideConfiguration) -> CGRect {
        let unit = Self.unit(in: size, configuration: configuration)
        let frame = configuration.frameFormat.rect(in: size)
        let bounds = self.bounds
        let halfWidth = bounds.width * unit / 2
        let halfHeight = bounds.height * unit / 2
        let center = CGPoint(x: min(frame.maxX - halfWidth, max(frame.minX + halfWidth, frame.minX + configuration.center.x * frame.width)),
                             y: min(frame.maxY - halfHeight, max(frame.minY + halfHeight, frame.minY + configuration.center.y * frame.height)))
        return CGRect(x: center.x - halfWidth, y: center.y - halfHeight, width: halfWidth * 2, height: halfHeight * 2)
    }

    func positioned(in size: CGSize, configuration: PoseGuideConfiguration) -> [PoseGuideJoint: CGPoint] {
        let unit = Self.unit(in: size, configuration: configuration)
        let bounds = self.bounds
        let rect = artworkFrame(in: size, configuration: configuration)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var points = joints.mapValues { point in
            CGPoint(x: center.x + (configuration.mirrored ? bounds.midX - point.x : point.x - bounds.midX) * unit,
                    y: center.y + (point.y - bounds.midY) * unit)
        }
        if configuration.mirrored {
            for (left, right) in PoseGuideJoint.sidePairs {
                let previous = points[left]; points[left] = points[right]; points[right] = previous
            }
        }
        return points
    }

    static func draw(in context: GraphicsContext, points: [PoseGuideJoint: CGPoint], color: Color, unit: CGFloat, outline: Bool) {
        if outline {
            if let ls = points[.leftShoulder], let rs = points[.rightShoulder],
               let lh = points[.leftHip], let rh = points[.rightHip] {
                var torso = Path(); torso.move(to: ls); torso.addLines([rs, rh, lh]); torso.closeSubpath()
                context.fill(torso, with: .color(color.opacity(0.12)))
                context.stroke(torso, with: .color(color), lineWidth: 1.5)
            }
            for (start, end) in outlineLimbs {
                guard let a = points[start], let b = points[end] else { continue }
                let length = hypot(b.x - a.x, b.y - a.y)
                let radius = unit * 0.023
                let capsule = Path(roundedRect: CGRect(x: -radius, y: -radius, width: length + radius * 2, height: radius * 2), cornerRadius: radius)
                    .applying(CGAffineTransform(translationX: a.x, y: a.y).rotated(by: atan2(b.y - a.y, b.x - a.x)))
                context.fill(capsule, with: .color(color.opacity(0.12)))
                context.stroke(capsule, with: .color(color), lineWidth: 1.4)
            }
            if let head = points[.nose] {
                let radius = unit * 0.06
                let circle = Path(ellipseIn: CGRect(x: head.x - radius, y: head.y - radius, width: radius * 2, height: radius * 2))
                context.fill(circle, with: .color(color.opacity(0.12)))
                context.stroke(circle, with: .color(color), lineWidth: 1.5)
            }
        } else {
            var path = Path()
            for (start, end) in limbs {
                guard let a = points[start], let b = points[end] else { continue }
                path.move(to: a); path.addLine(to: b)
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            for point in points.values {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5)), with: .color(color))
            }
        }
    }
}

struct PoseGuideObservation: Sendable {
    let joints: [PoseGuideJoint: CGPoint]
    let imageSize: CGSize
}

actor PoseGuideAnalyzer {
    func analyze(_ data: Data) throws -> PoseGuideObservation {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 640
              ] as CFDictionary) else { throw CameraError.message("无法读取姿势分析画面。") }
        let request = VNDetectHumanBodyPoseRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        let mapping: [(VNHumanBodyPoseObservation.JointName, PoseGuideJoint)] = [
            (.nose, .nose), (.neck, .neck), (.leftShoulder, .leftShoulder), (.rightShoulder, .rightShoulder),
            (.leftElbow, .leftElbow), (.rightElbow, .rightElbow), (.leftWrist, .leftWrist), (.rightWrist, .rightWrist),
            (.leftHip, .leftHip), (.rightHip, .rightHip), (.leftKnee, .leftKnee), (.rightKnee, .rightKnee),
            (.leftAnkle, .leftAnkle), (.rightAnkle, .rightAnkle)
        ]
        let people = (request.results ?? []).compactMap { observation -> [PoseGuideJoint: CGPoint]? in
            guard let recognized = try? observation.recognizedPoints(.all) else { return nil }
            var joints: [PoseGuideJoint: CGPoint] = [:]
            for (key, joint) in mapping {
                guard let point = recognized[key], point.confidence >= 0.35 else { continue }
                joints[joint] = CGPoint(x: point.location.x, y: 1 - point.location.y)
            }
            if let left = joints[.leftShoulder], let right = joints[.rightShoulder], left.x > right.x {
                for (left, right) in PoseGuideJoint.sidePairs {
                    let previous = joints[left]; joints[left] = joints[right]; joints[right] = previous
                }
            }
            return joints.count >= 6 ? joints : nil
        }
        func area(_ joints: [PoseGuideJoint: CGPoint]) -> CGFloat {
            let xs = joints.values.map(\.x), ys = joints.values.map(\.y)
            return ((xs.max() ?? 0) - (xs.min() ?? 0)) * ((ys.max() ?? 0) - (ys.min() ?? 0))
        }
        return PoseGuideObservation(joints: people.max { area($0) < area($1) } ?? [:],
                                    imageSize: CGSize(width: CGFloat(image.width), height: CGFloat(image.height)))
    }
}

struct PoseGuideFeedback {
    let score: Int?
    let message: String
    var close = false

    static func evaluate(_ configuration: PoseGuideConfiguration, observation: PoseGuideObservation?) -> PoseGuideFeedback {
        guard let observation, !observation.joints.isEmpty else {
            return .init(score: nil, message: "让人物进入画面，保持肩部和双手清晰可见。")
        }
        let template = configuration.template
        let target = template.positioned(in: observation.imageSize, configuration: configuration)
        let actual = observation.joints.mapValues { CGPoint(x: $0.x * observation.imageSize.width, y: $0.y * observation.imageSize.height) }
        func basis(_ points: [PoseGuideJoint: CGPoint]) -> (root: CGPoint, size: CGFloat)? {
            if let neck = points[.neck], let lh = points[.leftHip], let rh = points[.rightHip] {
                let root = CGPoint(x: (lh.x + rh.x) / 2, y: (lh.y + rh.y) / 2)
                return (root, hypot(neck.x - root.x, neck.y - root.y))
            }
            guard let left = points[.leftShoulder], let right = points[.rightShoulder] else { return nil }
            return (CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2), hypot(left.x - right.x, left.y - right.y))
        }
        let useShoulders = target[.neck] == nil || target[.leftHip] == nil || target[.rightHip] == nil
        var actualBasis = actual
        if useShoulders { actualBasis.removeValue(forKey: .leftHip); actualBasis.removeValue(forKey: .rightHip) }
        guard let actualBody = basis(actualBasis), let targetBody = basis(target) else {
            return .init(score: nil, message: "请让肩部到腰部完整入镜，或选择半身姿势。")
        }
        let visible = target.keys.filter { actual[$0] != nil }
        let requiredJoints: [PoseGuideJoint] = template.category == "半身" ? [.leftWrist, .rightWrist] : [.leftWrist, .rightWrist, .leftAnkle, .rightAnkle]
        let extremities = requiredJoints.filter { target[$0] != nil }
        guard Double(visible.count) >= Double(target.count) * 0.8, extremities.allSatisfy({ actual[$0] != nil }) else {
            return .init(score: nil, message: template.category == "半身" ? "请让双手和腰部清晰入镜。" : "请让双手和双脚完整入镜，避免遮挡。")
        }
        let root = actualBody.root, targetRoot = targetBody.root
        let bodySize = actualBody.size, targetSize = targetBody.size
        guard bodySize > 5, targetSize > 5 else { return .init(score: nil, message: "人物偏小，请靠近一些再试。") }
        var differences: [(joint: PoseGuideJoint, distance: CGFloat, dx: CGFloat, dy: CGFloat)] = []
        for joint in visible {
            guard let a = actual[joint], let t = target[joint] else { continue }
            let dx = (t.x - targetRoot.x) / targetSize - (a.x - root.x) / bodySize
            let dy = (t.y - targetRoot.y) / targetSize - (a.y - root.y) / bodySize
            differences.append((joint, hypot(dx, dy), dx, dy))
        }
        let shapeError = differences.reduce(CGFloat.zero) { $0 + $1.distance } / CGFloat(max(1, differences.count))
        let positionError = hypot(root.x - targetRoot.x, root.y - targetRoot.y) / targetSize
        let ratio = bodySize / targetSize
        let scaleError = CGFloat(abs(log(Double(ratio))))
        let score = max(0, min(100, Int((100 - (shapeError * 0.7 + positionError * 0.2 + scaleError * 0.1) * 100).rounded())))
        if positionError > 0.3 {
            return .init(score: score, message: "让人物靠近参考轮廓中心，也可拖动轮廓对齐人物。")
        }
        if ratio < 0.78 { return .init(score: score, message: "人物偏小，靠近一些或缩小参考轮廓。") }
        if ratio > 1.28 { return .init(score: score, message: "人物偏大，后退一些或放大参考轮廓。") }
        let movable: Set<PoseGuideJoint> = [.leftWrist, .rightWrist, .leftElbow, .rightElbow, .leftKnee, .rightKnee, .leftAnkle, .rightAnkle]
        if let worst = differences.filter({ movable.contains($0.joint) }).max(by: { $0.distance < $1.distance }), worst.distance > 0.3,
           let point = actual[worst.joint] {
            let side = point.x < root.x ? "画面左侧" : "画面右侧"
            let part: String
            switch worst.joint {
            case .leftWrist, .rightWrist: part = "手"
            case .leftElbow, .rightElbow: part = "手肘"
            case .leftKnee, .rightKnee: part = "膝盖"
            default: part = "脚"
            }
            let direction = abs(worst.dy) > abs(worst.dx) ? (worst.dy < 0 ? "抬高" : "放低") : (worst.dx < 0 ? "向画面左边移动" : "向画面右边移动")
            return .init(score: score, message: "把\(side)的\(part)\(direction)一点。")
        }
        return .init(score: score, message: score >= 85 ? "姿势接近参考，可以按快门拍摄。" : template.instruction, close: score >= 85)
    }
}

struct PoseGuideOverlay: View {
    @Binding var configuration: PoseGuideConfiguration
    let observation: PoseGuideObservation?
    @State private var dragOrigin: CGPoint?
    @State private var artwork: PoseArtwork?
    @State private var artworkID: String?
    @State private var artworkFailed = false

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let frame = configuration.frameFormat.rect(in: size)
                if frame != CGRect(origin: .zero, size: size) {
                    var mask = Path(CGRect(origin: .zero, size: size)); mask.addRect(frame)
                    context.fill(mask, with: .color(.black.opacity(0.5)), style: FillStyle(eoFill: true))
                }
                configuration.composition.draw(in: context, frame: frame)
                var figureContext = context
                figureContext.clip(to: Path(frame))
                if let artwork, artworkID == configuration.templateID {
                    let rect = configuration.template.artworkFrame(in: size, configuration: configuration)
                    figureContext.opacity *= configuration.opacity
                    if configuration.mirrored {
                        figureContext.translateBy(x: rect.midX * 2, y: 0)
                        figureContext.scaleBy(x: -1, y: 1)
                    }
                    figureContext.draw(Image(uiImage: artwork.lineArt), in: rect)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2).onChanged { value in
                if dragOrigin == nil { dragOrigin = configuration.center }
                let frame = configuration.frameFormat.rect(in: geometry.size)
                guard let origin = dragOrigin, frame.width > 0, frame.height > 0 else { return }
                configuration.center = CGPoint(x: min(0.95, max(0.05, origin.x + value.translation.width / frame.width)),
                                               y: min(0.95, max(0.05, origin.y + value.translation.height / frame.height)))
            }.onEnded { _ in dragOrigin = nil })
        }
        .overlay {
            if artwork == nil {
                HStack(spacing: 6) {
                    if !artworkFailed { ProgressView().tint(.white).controlSize(.small) }
                    Text(artworkFailed ? "姿势素材暂不可用" : "正在准备姿势线稿…").font(.caption2)
                }
                .foregroundStyle(.white).padding(8).background(.black.opacity(0.5), in: Capsule())
                .allowsHitTesting(false)
            }
        }
        .task(id: configuration.templateID) {
            let id = configuration.templateID
            artwork = nil; artworkID = nil; artworkFailed = false
            let result = await PoseArtworkCache.shared.artwork(for: id)
            guard !Task.isCancelled, id == configuration.templateID else { return }
            artwork = result; artworkID = id; artworkFailed = result == nil
        }
        .clipped()
        .allowsHitTesting(configuration.adjusting)
        .accessibilityLabel("\(configuration.composition.name)取景框，白色精细线稿为所选示例照片的参考姿势")
    }
}

struct PoseGuideControls: View {
    @ObservedObject var liveView: CameraLiveViewStore
    var compact = false
    @State private var librarySection: PoseGuideLibrarySection?

    private var feedback: PoseGuideFeedback {
        guard liveView.state == .playing, !liveView.isPaused else {
            return .init(score: nil, message: "当前为模拟布局，连接相机后显示实时动作提示。")
        }
        return .evaluate(liveView.poseGuide, observation: liveView.poseObservation)
    }

    private func libraryButton(_ section: PoseGuideLibrarySection, title: String, symbol: String) -> some View {
        Button { librarySection = section } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label(section.rawValue, systemImage: symbol).font(.caption.weight(.semibold))
                Text(title).font(.caption2).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 32 : 42, alignment: .leading)
        }
        .buttonStyle(.bordered)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            if compact {
                HStack {
                    Text("姿势与构图").font(.caption.weight(.semibold))
                    Spacer()
                    Menu {
                        Button("打开姿势库") { librarySection = .poses }
                        Button("构图：\(liveView.poseGuide.composition.name)") { librarySection = .compositions }
                        Picker("模拟画幅", selection: $liveView.poseGuide.frameFormat) {
                            ForEach(GuideFrameFormat.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Button("自动布局") { liveView.poseGuide.resetPlacement() }
                        Button(liveView.poseGuide.adjusting ? "完成移动" : "移动轮廓") { liveView.poseGuide.adjusting.toggle() }
                        Button("镜像轮廓") { liveView.poseGuide.mirrored.toggle() }
                        Button("放大轮廓") { liveView.poseGuide.scale = min(1.6, liveView.poseGuide.scale + 0.1) }
                        Button("缩小轮廓") { liveView.poseGuide.scale = max(0.6, liveView.poseGuide.scale - 0.1) }
                    } label: { Image(systemName: "slider.horizontal.3").padding(.horizontal, 8) }
                    Toggle("姿势与构图引导", isOn: $liveView.poseGuide.enabled).labelsHidden()
                }
            } else {
            Toggle(isOn: $liveView.poseGuide.enabled) {
                Label("姿势与构图引导", systemImage: "viewfinder")
                    .font(.subheadline.weight(.semibold))
            }
            HStack(spacing: 10) {
                libraryButton(.poses, title: liveView.poseGuide.template.name, symbol: "figure.stand")
                libraryButton(.compositions, title: liveView.poseGuide.composition.name, symbol: "square.grid.3x3")
            }
            }
            if liveView.poseGuide.enabled {
                PoseArtworkRibbon(configuration: $liveView.poseGuide, compact: compact)
                if !compact {
                    Text(liveView.poseGuide.composition.instruction).font(.caption).foregroundStyle(.secondary)
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: feedback.close ? "checkmark.circle.fill" : "figure.stand")
                        .foregroundStyle(feedback.close ? Color.green : Color.secondary)
                    Text(liveView.poseError ?? feedback.message).font(.caption)
                    Spacer(minLength: 0)
                    if let score = feedback.score { Text("接近度 \(score)%").font(.caption.monospacedDigit()) }
                }
                if !compact {
                HStack {
                    Picker("模拟画幅", selection: $liveView.poseGuide.frameFormat) {
                        ForEach(GuideFrameFormat.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.menu)
                    Spacer(minLength: 0)
                    Button { liveView.poseGuide.resetPlacement() } label: {
                        Label("自动布局", systemImage: "wand.and.stars")
                    }.font(.caption).buttonStyle(.bordered)
                }
                HStack(spacing: 12) {
                    Button { liveView.poseGuide.adjusting.toggle() } label: {
                        Label(liveView.poseGuide.adjusting ? "完成移动" : "移动轮廓", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                    }
                    Button { liveView.poseGuide.mirrored.toggle() } label: {
                        Label("镜像", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                    Spacer(minLength: 0)
                }.font(.caption).buttonStyle(.bordered)
                HStack {
                    Text("大小").font(.caption)
                    Slider(value: $liveView.poseGuide.scale, in: 0.6...1.6).accessibilityLabel("姿势轮廓大小")
                }
                if !compact {
                    HStack {
                        Text("透明度").font(.caption)
                        Slider(value: $liveView.poseGuide.opacity, in: 0.2...1).accessibilityLabel("姿势轮廓透明度")
                    }
                    Text(liveView.poseGuide.adjusting ? "在取景框内拖动轮廓，完成后点击「完成移动」。" : "选择姿势和构图后自动安排人物位置与大小；画幅和引导线用于拍摄参考。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                }
            }
        }
        .sheet(item: $librarySection) { section in
            PoseGuideLibraryView(liveView: liveView, section: section)
        }
    }
}
