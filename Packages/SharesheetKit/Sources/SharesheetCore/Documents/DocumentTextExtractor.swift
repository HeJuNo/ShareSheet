import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Reads the plain text out of a document file: the text layer of a PDF, OCR for scanned pages and images,
/// or the characters of a text file. Everything is local; nothing leaves the device.
public enum DocumentTextExtractor {
    /// Upper bound for the returned text, so a huge file cannot flood the analysis.
    public static let maxCharacters = 200_000
    /// At most this many PDF pages are run through OCR; text-layer pages do not count.
    public static let maxOCRPages = 30
    /// At most this many PDF pages are rendered for QR detection.
    static let maxQRPages = 30
    /// At most this many QR codes are kept per document.
    static let maxQRCodes = 20
    /// Upper bound for one QR payload, like `maxCharacters` for the text.
    static let maxQRPayloadCharacters = 2_000

    /// A PDF page with fewer characters than this is treated as a scan and read by OCR.
    private static let minimumTextLayerCharacters = 20

    /// The text of the file, or `""` when it is unreadable, locked or of an unsupported type. Never throws.
    public static func text(from url: URL, contentType: UTType) async -> String {
        await read(from: url, contentType: contentType).text
    }

    /// The text and the QR codes of the file, empty when it is unreadable, locked or of an unsupported type.
    /// Never throws. OCR, QR detection and PDF rendering run off the calling actor.
    /// Cancelling the caller stops OCR and QR detection within one page and returns what was read so far.
    public static func read(
        from url: URL, contentType: UTType
    ) async -> (text: String, qrCodes: [String]) {
        let cancellation = Cancellation()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                extract(from: url, contentType: contentType, cancellation: cancellation)
            }.value
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// A cancel flag the OCR loop can poll from its own thread; also cancels the Vision request in flight.
    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var request: VNRequest?

        var isCancelled: Bool { lock.withLock { cancelled } }

        func cancel() {
            let current = lock.withLock { () -> VNRequest? in
                cancelled = true
                return request
            }
            current?.cancel()
        }

        /// Registers the request in flight; false when already cancelled.
        func begin(_ request: VNRequest) -> Bool {
            lock.withLock {
                self.request = request
                return !cancelled
            }
        }

        func end() { lock.withLock { request = nil } }
    }

    private static func extract(
        from url: URL, contentType: UTType, cancellation: Cancellation
    ) -> (text: String, qrCodes: [String]) {
        let raw: (text: String, qrCodes: [String])
        if contentType.conforms(to: .pdf) {
            raw = pdfContents(at: url, cancellation: cancellation)
        } else if contentType.conforms(to: .image) {
            raw = imageContents(at: url, cancellation: cancellation)
        } else if contentType.conforms(to: .plainText) {
            raw = (plainText(at: url), [])
        } else {
            raw = ("", [])
        }
        return (String(raw.text.prefix(maxCharacters)), normalizedQRCodes(raw.qrCodes))
    }

    /// Drops blank codes, caps each payload and deduplicates in document order. Payloads stay verbatim:
    /// line breaks (EPC/GiroCode) are part of the data.
    static func normalizedQRCodes(_ codes: [String]) -> [String] {
        var result: [String] = []
        for code in codes {
            let capped = String(code.prefix(maxQRPayloadCharacters))
            guard !capped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if !result.contains(capped) { result.append(capped) }
            if result.count == maxQRCodes { break }
        }
        return result
    }

    // MARK: Plain text

    private static func plainText(at url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "" }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    // MARK: PDF

    private static func pdfContents(
        at url: URL, cancellation: Cancellation
    ) -> (text: String, qrCodes: [String]) {
        guard let document = PDFDocument(url: url), !document.isLocked else { return ("", []) }
        var pages: [String] = []
        var payloads: [String] = []
        var ocrPages = 0
        var length = 0
        for index in 0..<document.pageCount {
            if cancellation.isCancelled { break }
            guard let page = document.page(at: index) else { continue }
            var text = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let needsOCR = text.count < minimumTextLayerCharacters && ocrPages < maxOCRPages
            let scansQR = index < maxQRPages
            if needsOCR || scansQR {
                if needsOCR { ocrPages += 1 }
                // Page bitmaps are large; release them before the next page. One render serves OCR and QR.
                autoreleasepool {
                    if let image = render(page) {
                        if needsOCR {
                            let recognized = recognizeText(in: image, cancellation: cancellation)
                            if recognized.count > text.count { text = recognized }
                        }
                        if scansQR {
                            payloads.append(contentsOf: qrPayloads(in: image, cancellation: cancellation))
                        }
                    }
                }
                if cancellation.isCancelled { break }  // a cancelled page is not an answer
            }
            if !text.isEmpty, length < maxCharacters {
                pages.append(text)
                length += text.count + 1
            }
            // QR lives in the first pages: after that window the text cap may end the loop as before.
            if length >= maxCharacters, index + 1 >= maxQRPages { break }
        }
        return (pages.joined(separator: "\n"), payloads)
    }

    /// Renders a page at 2x onto white, capped so a very large page cannot exhaust memory.
    private static func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(2, 4096 / max(bounds.width, bounds.height))
        let width = Int((bounds.width * scale).rounded(.up))
        let height = Int((bounds.height * scale).rounded(.up))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }

    // MARK: Images and OCR

    private static func imageContents(
        at url: URL, cancellation: Cancellation
    ) -> (text: String, qrCodes: [String]) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return ("", []) }
        let text = recognizeText(in: image, cancellation: cancellation)
        let qrCodes = cancellation.isCancelled ? [] : qrPayloads(in: image, cancellation: cancellation)
        return (text, qrCodes)
    }

    /// The QR payloads on the image, in Vision's reading order.
    private static func qrPayloads(in image: CGImage, cancellation: Cancellation) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        guard cancellation.begin(request) else { return [] }
        defer { cancellation.end() }
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil,
              !cancellation.isCancelled
        else { return [] }
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    private static func recognizeText(in image: CGImage, cancellation: Cancellation) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["de-DE", "en-US"]
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard cancellation.begin(request) else { return "" }
        defer { cancellation.end() }
        guard (try? handler.perform([request])) != nil, !cancellation.isCancelled else { return "" }
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}
