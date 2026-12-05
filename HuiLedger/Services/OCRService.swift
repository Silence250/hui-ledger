import Foundation
import Vision
import CoreGraphics
import ImageIO

/// 用苹果自带的 Vision 在本机识别截图文字（离线，不上传）。
/// 返回按"行"整理好的文字：同一水平线上的左右两段会合并成一行，用两个空格隔开。
enum OCRService {
    /// languages：默认日文优先（Revolut 日文界面）；中国的借款 App 截图用 chinese，否则「还」会被认成日文汉字
    static let chinese = ["zh-Hans", "en-US"]
    static func recognizeLines(in image: CGImage, languages: [String] = ["ja-JP", "zh-Hans", "en-US"]) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = false   // 关掉纠错，避免数字被"纠正"

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        let observations = (request.results ?? []).compactMap { obs -> (CGRect, String)? in
            guard let text = obs.topCandidates(1).first?.string else { return nil }
            return (obs.boundingBox, text)
        }
        return groupIntoRows(observations)
    }

    static func recognizeLines(imageData: Data, languages: [String] = ["ja-JP", "zh-Hans", "en-US"]) throws -> [String] {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw NSError(domain: "OCR", code: 1, userInfo: [NSLocalizedDescriptionKey: L("无法读取图片")])
        }
        return try recognizeLines(in: img, languages: languages)
    }

    /// 带位置的识别结果（股票持仓表这类需要按列/按行对齐的截图用）。
    /// 坐标已换成「左上角为原点」的像素坐标，y 越大越靠下。
    struct Item {
        let text: String
        let x: CGFloat
        let y: CGFloat
        let w: CGFloat
        let h: CGFloat
        var midY: CGFloat { y + h / 2 }
        var maxX: CGFloat { x + w }
    }

    static func recognizeItems(in image: CGImage, languages: [String] = ["ja-JP", "zh-Hans", "en-US"]) throws -> [Item] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        let H = CGFloat(image.height), W = CGFloat(image.width)
        return (request.results ?? []).compactMap { obs -> Item? in
            guard let t = obs.topCandidates(1).first?.string else { return nil }
            let b = obs.boundingBox   // 原点左下
            return Item(text: t, x: b.minX * W, y: (1 - b.maxY) * H, w: b.width * W, h: b.height * H)
        }
    }

    static func recognizeItems(imageData: Data, languages: [String] = ["ja-JP", "zh-Hans", "en-US"]) throws -> [Item] {
        try recognizeItemsWithSize(imageData: imageData, languages: languages).items
    }

    /// 连图片尺寸一起返回（股票表格要按宽度比例分列）
    static func recognizeItemsWithSize(imageData: Data, languages: [String] = ["ja-JP", "zh-Hans", "en-US"]) throws -> (items: [Item], size: CGSize) {
        guard let src = CGImageSourceCreateWithData(imageData as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw NSError(domain: "OCR", code: 1, userInfo: [NSLocalizedDescriptionKey: L("无法读取图片")])
        }
        return (try recognizeItems(in: img, languages: languages), CGSize(width: img.width, height: img.height))
    }

    /// Vision 坐标原点在左下角。按中心 y 从上到下排序，y 接近的合成一行。
    static func groupIntoRows(_ items: [(CGRect, String)]) -> [String] {
        let sorted = items.sorted { $0.0.midY > $1.0.midY }
        var rows: [[(CGRect, String)]] = []
        for item in sorted {
            if let last = rows.last, let ref = last.first,
               abs(ref.0.midY - item.0.midY) < min(ref.0.height, item.0.height) * 0.6 {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.map { row in
            row.sorted { $0.0.minX < $1.0.minX }.map(\.1).joined(separator: "  ")
        }
    }
}
