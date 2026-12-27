import SwiftUI

enum GuideFrameFormat: String, CaseIterable, Identifiable, Sendable {
    case original = "原画幅"
    case landscape = "横幅 3:2"
    case portrait = "竖幅 2:3"
    case square = "方形 1:1"
    case story = "竖屏 9:16"
    case cinema = "宽幅 16:9"

    var id: String { rawValue }
    var ratio: CGFloat? {
        switch self {
        case .original: return nil
        case .landscape: return 3.0 / 2
        case .portrait: return 2.0 / 3
        case .square: return 1
        case .story: return 9.0 / 16
        case .cinema: return 16.0 / 9
        }
    }

    func rect(in size: CGSize) -> CGRect {
        guard let ratio, size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: size) }
        let width = min(size.width, size.height * ratio)
        let height = width / ratio
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }
}

struct CompositionGuideTemplate: Identifiable, Sendable {
    let id: String
    let name: String
    let category: String
    let instruction: String
    let subjectCenter: CGPoint
    let subjectHeight: CGFloat
    let subjectWidth: CGFloat

    static let categories = ["人像", "环境", "几何"]
    static let all: [CompositionGuideTemplate] = [
        .init(id: "center", name: "居中人像", category: "人像", instruction: "人物居中，头顶和脚下保留呼吸空间。", subjectCenter: CGPoint(x: 0.5, y: 0.5), subjectHeight: 0.82, subjectWidth: 0.64),
        .init(id: "thirds-left", name: "左侧三分", category: "人像", instruction: "人物放在左侧三分线，右侧留出环境与视线空间。", subjectCenter: CGPoint(x: 1.0 / 3, y: 0.52), subjectHeight: 0.8, subjectWidth: 0.44),
        .init(id: "thirds-right", name: "右侧三分", category: "人像", instruction: "人物放在右侧三分线，左侧留出环境与视线空间。", subjectCenter: CGPoint(x: 2.0 / 3, y: 0.52), subjectHeight: 0.8, subjectWidth: 0.44),
        .init(id: "golden-left", name: "左黄金分割", category: "人像", instruction: "人物靠近左侧黄金分割线，保持画面疏密平衡。", subjectCenter: CGPoint(x: 0.382, y: 0.52), subjectHeight: 0.78, subjectWidth: 0.46),
        .init(id: "golden-right", name: "右黄金分割", category: "人像", instruction: "人物靠近右侧黄金分割线，让环境自然延伸。", subjectCenter: CGPoint(x: 0.618, y: 0.52), subjectHeight: 0.78, subjectWidth: 0.46),
        .init(id: "environment-left", name: "左侧环境人像", category: "环境", instruction: "人物缩小放在左下区域，让建筑或风景成为画面的一部分。", subjectCenter: CGPoint(x: 0.28, y: 0.65), subjectHeight: 0.5, subjectWidth: 0.3),
        .init(id: "environment-right", name: "右侧环境人像", category: "环境", instruction: "人物缩小放在右下区域，保留大面积环境。", subjectCenter: CGPoint(x: 0.72, y: 0.65), subjectHeight: 0.5, subjectWidth: 0.3),
        .init(id: "negative-space", name: "顶部留白", category: "环境", instruction: "人物安排在下方，上部留给天空、墙面或文字空间。", subjectCenter: CGPoint(x: 0.5, y: 0.7), subjectHeight: 0.44, subjectWidth: 0.4),
        .init(id: "small-subject", name: "大景小人", category: "环境", instruction: "人物在大场景中占较小比例，突出环境尺度。", subjectCenter: CGPoint(x: 0.62, y: 0.76), subjectHeight: 0.28, subjectWidth: 0.24),
        .init(id: "horizon-low", name: "天空三分之二", category: "环境", instruction: "地平线放在下三分线，人物在左下区域。", subjectCenter: CGPoint(x: 0.33, y: 0.7), subjectHeight: 0.46, subjectWidth: 0.34),
        .init(id: "horizon-high", name: "地景三分之二", category: "环境", instruction: "地平线放在上三分线，保留地面、道路或前景层次。", subjectCenter: CGPoint(x: 0.66, y: 0.59), subjectHeight: 0.62, subjectWidth: 0.36),
        .init(id: "symmetry", name: "中轴对称", category: "几何", instruction: "人物与建筑中轴对齐，左右保持对称。", subjectCenter: CGPoint(x: 0.5, y: 0.53), subjectHeight: 0.78, subjectWidth: 0.5),
        .init(id: "diagonal", name: "对角线", category: "几何", instruction: "沿画面对角线安排道路、栏杆或身体动势。", subjectCenter: CGPoint(x: 0.3, y: 0.65), subjectHeight: 0.54, subjectWidth: 0.36),
        .init(id: "leading-lines", name: "引导线", category: "几何", instruction: "让道路或建筑边缘向人物附近汇聚。", subjectCenter: CGPoint(x: 0.5, y: 0.58), subjectHeight: 0.64, subjectWidth: 0.44),
        .init(id: "frame", name: "框中框", category: "几何", instruction: "寻找门窗、树枝或拱门，把人物安排在内部框景中。", subjectCenter: CGPoint(x: 0.5, y: 0.52), subjectHeight: 0.64, subjectWidth: 0.46),
        .init(id: "triangle", name: "三角构图", category: "几何", instruction: "利用手臂、双腿与环境形成稳定的三角关系。", subjectCenter: CGPoint(x: 0.5, y: 0.54), subjectHeight: 0.68, subjectWidth: 0.52)
    ]

    func draw(in context: GraphicsContext, frame: CGRect) {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: frame.minX + x * frame.width, y: frame.minY + y * frame.height)
        }
        var guides = Path()
        func line(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            guides.move(to: point(x1, y1)); guides.addLine(to: point(x2, y2))
        }
        switch id {
        case "thirds-left", "thirds-right":
            for f in [CGFloat(1.0 / 3), CGFloat(2.0 / 3)] { line(f, 0, f, 1); line(0, f, 1, f) }
        case "golden-left", "golden-right":
            for f in [CGFloat(0.382), CGFloat(0.618)] { line(f, 0, f, 1); line(0, f, 1, f) }
        case "environment-left", "environment-right":
            line(subjectCenter.x, 0.28, subjectCenter.x, 0.95); line(0, 0.65, 1, 0.65)
        case "negative-space": line(0, 0.45, 1, 0.45); line(0.5, 0.45, 0.5, 1)
        case "small-subject": line(0, 0.62, 1, 0.62); line(0.62, 0.62, 0.62, 1)
        case "horizon-low": line(0, 2.0 / 3, 1, 2.0 / 3); line(1.0 / 3, 0, 1.0 / 3, 1)
        case "horizon-high": line(0, 1.0 / 3, 1, 1.0 / 3); line(2.0 / 3, 0, 2.0 / 3, 1)
        case "symmetry":
            line(0.5, 0, 0.5, 1); line(0.15, 1, 0.3, 0); line(0.85, 1, 0.7, 0)
        case "diagonal": line(0, 1, 1, 0); line(0, 0.7, 0.7, 0)
        case "leading-lines": line(0, 1, 0.5, 0.5); line(1, 1, 0.5, 0.5); line(0.2, 1, 0.5, 0.5); line(0.8, 1, 0.5, 0.5)
        case "frame": guides.addRect(CGRect(x: frame.minX + frame.width * 0.16, y: frame.minY + frame.height * 0.12, width: frame.width * 0.68, height: frame.height * 0.76))
        case "triangle": guides.move(to: point(0.5, 0.12)); guides.addLines([point(0.13, 0.9), point(0.87, 0.9)]); guides.closeSubpath()
        default: line(0.5, 0, 0.5, 1); line(0.38, 0.5, 0.62, 0.5)
        }
        context.stroke(guides, with: .color(.white.opacity(0.42)), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
        let corner = min(frame.width, frame.height) * 0.07
        var corners = Path()
        for (x, y, dx, dy) in [(frame.minX, frame.minY, CGFloat(1), CGFloat(1)),
                               (frame.maxX, frame.minY, -1, 1), (frame.minX, frame.maxY, 1, -1), (frame.maxX, frame.maxY, -1, -1)] {
            corners.move(to: CGPoint(x: x, y: y + dy * corner))
            corners.addLine(to: CGPoint(x: x, y: y)); corners.addLine(to: CGPoint(x: x + dx * corner, y: y))
        }
        context.stroke(corners, with: .color(.white.opacity(0.9)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }
}

struct PhotoGuideViewfinder: View {
    @Binding var configuration: PoseGuideConfiguration
    var image: UIImage?
    var showsChrome = true

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                } else {
                    LinearGradient(colors: [Color(red: 0.2, green: 0.27, blue: 0.29), Color(red: 0.36, green: 0.4, blue: 0.37)], startPoint: .top, endPoint: .bottom)
                    Canvas { context, size in
                        let horizon: CGFloat = configuration.compositionID == "horizon-high" ? 1.0 / 3 : 2.0 / 3
                        let ground = CGRect(x: 0, y: size.height * horizon, width: size.width, height: size.height * (1 - horizon))
                        context.fill(Path(ground), with: .color(.black.opacity(0.16)))
                        var line = Path(); line.move(to: CGPoint(x: 0, y: ground.minY)); line.addLine(to: CGPoint(x: size.width, y: ground.minY))
                        context.stroke(line, with: .color(.white.opacity(0.1)), lineWidth: 1)
                    }
                }
                PoseGuideOverlay(configuration: $configuration, observation: nil)
                if showsChrome {
                    VStack {
                        HStack {
                            Label(image == nil ? "模拟取景" : "布局预览", systemImage: "viewfinder")
                            Spacer()
                            Text(configuration.frameFormat.rawValue)
                        }
                        Spacer()
                        Text("\(configuration.template.name) · \(configuration.composition.name)")
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.9))
                    .padding(12).allowsHitTesting(false)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .aspectRatio(image.map { $0.size.width / max(1, $0.size.height) } ?? 3.0 / 2.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 1))
    }
}

enum PoseGuideLibrarySection: String, CaseIterable, Identifiable {
    case poses = "姿势库"
    case compositions = "构图库"
    var id: String { rawValue }
}

struct PoseGuideLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var liveView: CameraLiveViewStore
    @State private var section: PoseGuideLibrarySection
    @State private var poseScene: String
    @State private var compositionCategory: String

    init(liveView: CameraLiveViewStore, section: PoseGuideLibrarySection) {
        self.liveView = liveView
        _section = State(initialValue: section)
        _poseScene = State(initialValue: liveView.poseGuide.template.scene)
        _compositionCategory = State(initialValue: liveView.poseGuide.composition.category)
    }

    private var previewImage: UIImage? {
        liveView.state == .playing && !liveView.isPaused ? liveView.image : nil
    }

    private func previewConfiguration(pose: PoseGuideTemplate? = nil, composition: CompositionGuideTemplate? = nil) -> PoseGuideConfiguration {
        var value = liveView.poseGuide
        if let pose { value.selectTemplate(pose) }
        if let composition { value.compositionID = composition.id }
        value.resetPlacement(); value.adjusting = false
        return value
    }

    private func card(_ title: String, subtitle: String, selected: Bool, configuration: PoseGuideConfiguration, photograph: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if photograph {
                PoseArtworkThumbnail(poseID: configuration.templateID)
                    .frame(height: 142).clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                PhotoGuideViewfinder(configuration: .constant(configuration), showsChrome: false)
                    .frame(height: 96).frame(maxWidth: .infinity)
                    .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
            Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(8)
        .background(AppStyle.inset, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? AppStyle.accent : .clear, lineWidth: 2))
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                PhotoGuideViewfinder(configuration: $liveView.poseGuide, image: previewImage)
                    .frame(height: 230).frame(maxWidth: .infinity)
                    .padding(.horizontal)
                HStack(spacing: 12) {
                    Picker("模拟画幅", selection: $liveView.poseGuide.frameFormat) {
                        ForEach(GuideFrameFormat.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.menu)
                    Spacer()
                    Button { liveView.poseGuide.resetPlacement() } label: { Label("自动布局", systemImage: "wand.and.stars") }
                        .font(.caption.weight(.medium)).buttonStyle(.bordered)
                }.padding(.horizontal)
                Text(section == .poses ? liveView.poseGuide.template.instruction : liveView.poseGuide.composition.instruction)
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
                Picker("素材库", selection: $section) {
                    ForEach(PoseGuideLibrarySection.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).padding(.horizontal)
                ScrollView {
                    VStack(spacing: 14) {
                        if section == .poses {
                            Picker("拍摄场景", selection: $poseScene) {
                                ForEach(PoseGuideTemplate.scenes, id: \.self) { Text($0).tag($0) }
                            }.pickerStyle(.menu)
                            Text(PoseGuideTemplate.library.first { $0.scene == poseScene }?.sceneIntent ?? "")
                                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 10)], spacing: 10) {
                                ForEach(PoseGuideTemplate.library.filter { $0.scene == poseScene }) { pose in
                                    Button {
                                        liveView.poseGuide.selectTemplate(pose)
                                    } label: {
                                        card(pose.name, subtitle: pose.category, selected: liveView.poseGuide.templateID == pose.id,
                                             configuration: previewConfiguration(pose: pose), photograph: true)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(pose.name)，\(pose.instruction)")
                                    .accessibilityAddTraits(liveView.poseGuide.templateID == pose.id ? .isSelected : [])
                                }
                            }
                        } else {
                            Picker("构图分类", selection: $compositionCategory) {
                                ForEach(CompositionGuideTemplate.categories, id: \.self) { Text($0).tag($0) }
                            }.pickerStyle(.segmented)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 10)], spacing: 10) {
                                ForEach(CompositionGuideTemplate.all.filter { $0.category == compositionCategory }) { composition in
                                    Button {
                                        liveView.poseGuide.compositionID = composition.id; liveView.poseGuide.enabled = true
                                    } label: {
                                        card(composition.name, subtitle: composition.category, selected: liveView.poseGuide.compositionID == composition.id,
                                             configuration: previewConfiguration(composition: composition))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(composition.name)，\(composition.instruction)")
                                    .accessibilityAddTraits(liveView.poseGuide.compositionID == composition.id ? .isSelected : [])
                                }
                            }
                        }
                    }.padding(.horizontal).padding(.bottom, 16)
                }
            }
            .padding(.top, 8)
            .navigationTitle("拍摄布局")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("使用布局") { liveView.poseGuide.enabled = true; liveView.poseGuide.adjusting = false; dismiss() }
                }
            }
        }
    }
}
