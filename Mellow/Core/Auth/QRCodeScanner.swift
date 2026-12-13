import Foundation
import ImageIO
import Vision

nonisolated enum QRCodeScanError: LocalizedError, Sendable, Equatable {
    case unreadableImage
    case noQRCodeDetected
    case emptyQRCodePayload

    var errorDescription: String? {
        switch self {
        case .unreadableImage:
            return "Could not read the image. Try a PNG, JPEG, or HEIC screenshot."
        case .noQRCodeDetected:
            return "No QR code was detected in that image. Make sure the Moodle QR code is clearly visible."
        case .emptyQRCodePayload:
            return "A QR code was found, but its content was empty."
        }
    }
}

nonisolated struct QRCodeScanner: Sendable {
    init() {}

    func scanFirstQRPayload(from fileURL: URL) async throws -> String {
        let payloads = try await scanQRPayloads(from: fileURL)
        guard let first = payloads.first else {
            throw QRCodeScanError.noQRCodeDetected
        }
        return first
    }

    func scanFirstQRPayload(from imageData: Data) async throws -> String {
        let payloads = try await scanQRPayloads(from: imageData)
        guard let first = payloads.first else {
            throw QRCodeScanError.noQRCodeDetected
        }
        return first
    }

    func scanQRPayloads(from fileURL: URL) async throws -> [String] {
        let isScoped = fileURL.startAccessingSecurityScopedResource()
        defer {
            if isScoped {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }
        let data = try Data(contentsOf: fileURL)
        return try await scanQRPayloads(from: data)
    }

    func scanQRPayloads(from imageData: Data) async throws -> [String] {
        guard let imageSource = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            throw QRCodeScanError.unreadableImage
        }
        return try await scanQRPayloads(from: cgImage)
    }

    func scanQRPayloads(from cgImage: CGImage) async throws -> [String] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])

            let observations = request.results ?? []
            guard !observations.isEmpty else {
                throw QRCodeScanError.noQRCodeDetected
            }

            let payloads = observations
                .compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            guard !payloads.isEmpty else {
                throw QRCodeScanError.emptyQRCodePayload
            }

            return payloads
        }.value
    }
}
