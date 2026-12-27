import SwiftUI
import ImageIO

struct MonitorConfiguration: Equatable, Sendable {
    var waveform = false
    var falseColor = false
    var peaking = false
    var zebra = false
    var zebraThreshold = 0.95
    var grid = false
    var maximumFPS = 15
}

struct MonitorAnalysis: @unchecked Sendable {
    let overlay: UIImage?
    let waveform: [UInt16]
    let width: Int
    let height: Int
}

actor MonitorAnalyzer {
    func analyze(_ data: Data, configuration: MonitorConfiguration) throws -> MonitorAnalysis {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary) else {
            throw CameraError.message("无法分析此取景帧。")
        }
        let longest = max(image.width, image.height)
        let width = max(1, image.width * 160 / longest), height = max(1, image.height * 160 / longest)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drew = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))); return true
        }
        guard drew else { throw CameraError.message("监看分析暂不可用。") }
        var luma = [Double](repeating: 0, count: width * height)
        for index in luma.indices {
            let offset = index * 4
            luma[index] = (0.2126 * Double(pixels[offset]) + 0.7152 * Double(pixels[offset + 1]) + 0.0722 * Double(pixels[offset + 2])) / 255
        }
        var wave = [UInt16](repeating: 0, count: width * 100)
        var overlay = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x, value = luma[index], offset = index * 4
                if configuration.waveform { wave[(99 - min(99, max(0, Int(value * 99)))) * width + x] += 1 }
                var color: (UInt8, UInt8, UInt8, UInt8)?
                if configuration.falseColor {
                    switch value {
                    case ..<0.03: color = (130, 0, 180, 255)
                    case ..<0.1: color = (0, 40, 230, 255)
                    case 0.4..<0.45: color = (30, 210, 60, 255)
                    case 0.5..<0.6: color = (235, 145, 170, 255)
                    case 0.9..<0.97: color = (240, 210, 0, 255)
                    case 0.97...: color = (240, 20, 10, 255)
                    default: let gray = UInt8(value * 255); color = (gray, gray, gray, 255)
                    }
                }
                if configuration.peaking, x > 0, y > 0, x + 1 < width, y + 1 < height {
                    let edge = abs(luma[index + 1] - luma[index - 1]) + abs(luma[index + width] - luma[index - width])
                    if edge > 0.3 { color = (255, 30, 10, 255) }
                }
                if configuration.zebra, value >= configuration.zebraThreshold, (x + y) % 10 < 4 { color = (255, 235, 0, 255) }
                if let c = color { overlay[offset] = c.0; overlay[offset + 1] = c.1; overlay[offset + 2] = c.2; overlay[offset + 3] = c.3 }
            }
        }
        var result: UIImage?
        if configuration.falseColor || configuration.peaking || configuration.zebra {
            let bytes = Data(overlay)
            if let provider = CGDataProvider(data: bytes as CFData), let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
                result = UIImage(cgImage: image)
            }
        }
        return MonitorAnalysis(overlay: result, waveform: wave, width: width, height: height)
    }
}

struct MonitorAssistPanel: View {
    @ObserveInjection var inject

    @ObservedObject var liveView: CameraLiveViewStore
    var signalDescription = "相机 JPEG 回传亮度"
    var body: some View {
        AppCard {
            DisclosureGroup("监看辅助") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("亮度波形", isOn: $liveView.assist.waveform)
                    Toggle("伪色", isOn: $liveView.assist.falseColor)
                    Toggle("峰值对焦", isOn: $liveView.assist.peaking)
                    Toggle("斑马纹", isOn: $liveView.assist.zebra)
                    if liveView.assist.zebra {
                        LabeledContent("斑马纹阈值", value: "\(Int(liveView.assist.zebraThreshold * 100))%")
                        Slider(value: $liveView.assist.zebraThreshold, in: 0.5...1, step: 0.01)
                    }
                    Toggle("三分构图线", isOn: $liveView.assist.grid)
                    Picker("显示帧率上限", selection: $liveView.assist.maximumFPS) {
                        ForEach([5, 10, 15, 24], id: \.self) { Text("\($0) fps").tag($0) }
                    }
                    Text(ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical ? "设备温度较高，正在降低显示负载" : "可降低帧率以减少耗电；实际帧率取决于相机和网络。")
                        .font(.caption)
                    if liveView.assist.waveform, let analysis = liveView.analysis, liveView.state == .playing {
                        Canvas { context, size in
                            for y in 0..<100 {
                                for x in 0..<analysis.width {
                                    let count = analysis.waveform[y * analysis.width + x]
                                    if count > 0 {
                                        let rect = CGRect(x: CGFloat(x) / CGFloat(analysis.width) * size.width, y: CGFloat(y) / 100 * size.height, width: max(1, size.width / CGFloat(analysis.width)), height: max(1, size.height / 100))
                                        context.fill(Path(rect), with: .color(.green.opacity(min(1, 0.2 + Double(count) / 8))))
                                    }
                                }
                            }
                        }.frame(height: 120).background(.black)
                        HStack { Text("100%"); Spacer(); Text("回传亮度 0–100%"); Spacer(); Text("0%") }.font(.caption2)
                    }
                    Text("分析 LUT 前的" + signalDescription + "（非场景线性 / Log IRE）；伪色与峰值为手机辅助，不改变原片和录制文件。峰值只标示局部边缘，不代表机身合焦确认。断流后清除分析。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 12)
            }
        }
        .enableInjection()
    }
}
