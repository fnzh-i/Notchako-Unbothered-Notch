import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Spotify supplies the known CDN artwork URL. Fail closed for arbitrary hosts,
/// redirects, credentials and ports; a missing cover is preferable to a request
/// to a local or unknown server.
enum ScriptedArtworkPolicy {
    static let maxBytes = 2 * 1024 * 1024
    static let maxPixels = 4_194_304

    static func allows(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == "i.scdn.co",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              parts.percentEncodedPath.hasPrefix("/image/"), parts.percentEncodedPath.count > 7,
              parts.query == nil, parts.fragment == nil else { return false }
        return true
    }

    /// Inspect size before decoding and return a small image payload. This also
    /// applies to artwork bytes returned by Music's AppleScript worker.
    static func normalized(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= maxBytes,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0, height.intValue > 0,
              width.intValue <= maxPixels / height.intValue,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 512,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), output.length <= maxBytes else { return nil }
        return output as Data
    }

    static func load(_ url: URL) async -> Data? {
        guard allows(url) else { return nil }
        let work = Task.detached(priority: .utility) { () -> Data? in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 5
            configuration.timeoutIntervalForResource = 8
            configuration.waitsForConnectivity = false
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: configuration, delegate: SafeArtworkRedirects(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            do {
                let (bytes, response) = try await session.bytes(from: url)
                guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode),
                      let final = response.url, allows(final),
                      let mime = response.mimeType?.lowercased(), ["image/jpeg", "image/png", "image/webp", "image/avif"].contains(mime),
                      response.expectedContentLength <= Int64(maxBytes) else { return nil }
                var data = Data()
                for try await byte in bytes {
                    guard !Task.isCancelled, data.count < maxBytes else { return nil }
                    data.append(byte)
                }
                guard !Task.isCancelled else { return nil }
                return normalized(data)
            } catch { return nil }
        }
        return await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
    }
}

private final class SafeArtworkRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(ScriptedArtworkPolicy.allows) == true ? request : nil)
    }
}
