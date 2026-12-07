import AppKit
import CoreImage
import Foundation
import SwiftUI

final class FaviconService: ObservableObject {
    static let shared = FaviconService()

    private struct FetchedPayload {
        let image: NSImage
        let data: Data
        let sourceURL: URL
        let averageColor: Color
    }

    private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 300
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(
            memoryCapacity: 8 * 1024 * 1024,
            diskCapacity: 32 * 1024 * 1024
        )
        return URLSession(configuration: config)
    }()

    private let stateLock = NSLock()
    private var colorCache: [String: Color] = [:]
    private var sourceURLCache: [String: URL] = [:]
    private var inFlightTasks: [String: Task<FetchedPayload?, Never>] = [:]

    private static let linkTagRegex = try? NSRegularExpression(
        pattern: #"<link\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let attrRegex = try? NSRegularExpression(
        pattern: #"([a-zA-Z0-9_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
        options: [.caseInsensitive]
    )

    func getFavicon(for searchURL: String) -> NSImage? {
        guard let domain = extractDomain(from: searchURL) else { return nil }

        if let cachedFavicon = cache.object(forKey: domain as NSString) {
            return cachedFavicon
        }

        fetchAndCacheFavicon(for: domain)
        return nil
    }

    func getFaviconColor(for searchURL: String) -> Color? {
        guard let domain = extractDomain(from: searchURL) else { return nil }

        stateLock.lock()
        let cachedColor = colorCache[domain]
        stateLock.unlock()
        if let cachedColor {
            return cachedColor
        }

        if let favicon = cache.object(forKey: domain as NSString) {
            let color = Color(favicon.averageColor())
            stateLock.lock()
            colorCache[domain] = color
            stateLock.unlock()
            return color
        }

        fetchAndCacheFavicon(for: domain)
        return nil
    }

    func faviconURL(for domain: String) -> URL? {
        let normalizedDomain = normalizeDomain(domain)
        stateLock.lock()
        let cached = sourceURLCache[normalizedDomain]
        stateLock.unlock()
        return cached ?? canonicalURL(for: normalizedDomain)
    }

    func faviconURL(forSearchURL searchURL: String) -> URL? {
        guard let domain = extractDomain(from: searchURL) else { return nil }
        return canonicalURL(for: domain)
    }

    private func extractDomain(from searchURL: String) -> String? {
        let trimmed = searchURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let sanitized = trimmed.replacingOccurrences(of: "{query}", with: "")

        if let host = URL(string: sanitized)?.host {
            return normalizeDomain(host)
        }

        if let host = URL(string: "https://\(sanitized)")?.host {
            return normalizeDomain(host)
        }

        return nil
    }

    private func normalizeDomain(_ domain: String) -> String {
        let lowercased = domain.lowercased()
        return lowercased.hasPrefix("www.") ? String(lowercased.dropFirst(4)) : lowercased
    }

    private func canonicalURL(for domain: String) -> URL? {
        guard !domain.isEmpty else { return nil }
        return URL(string: "https://\(domain)")
    }

    func fetchFaviconSync(for searchURL: String, completion: @escaping (NSImage?) -> Void) {
        guard let domain = extractDomain(from: searchURL) else {
            completion(nil)
            return
        }
        if let cachedFavicon = cache.object(forKey: domain as NSString) {
            completion(cachedFavicon)
            return
        }
        fetchAndCacheFavicon(for: domain, completion: completion)
    }

    private func fetchAndCacheFavicon(
        for domain: String,
        preferredIconURL: URL? = nil,
        completion: ((NSImage?) -> Void)? = nil
    ) {
        if let cachedFavicon = cache.object(forKey: domain as NSString) {
            completion?(cachedFavicon)
            return
        }

        let task = deduplicatedFetchTask(for: domain, preferredIconURL: preferredIconURL)
        Task(priority: .utility) {
            let payload = await task.value
            if let completion {
                await MainActor.run {
                    completion(payload?.image)
                }
            }
        }
    }

    private func makeSession(isPrivate: Bool, socks5Port: Int?) -> (session: URLSession, shouldInvalidate: Bool) {
        if !isPrivate, socks5Port == nil {
            return (session, false)
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 4
        if let socks5Port {
            config.connectionProxyDictionary = [
                kCFNetworkProxiesSOCKSEnable as String: 1,
                kCFNetworkProxiesSOCKSProxy as String: "127.0.0.1",
                kCFNetworkProxiesSOCKSPort as String: socks5Port
            ]
        }
        return (URLSession(configuration: config), true)
    }

    private func deduplicatedFetchTask(
        for domain: String,
        preferredIconURL: URL?,
        isPrivate: Bool = false,
        socks5Port: Int? = nil
    ) -> Task<FetchedPayload?, Never> {
        let taskKey = (isPrivate || socks5Port != nil)
            ? "\(domain)|priv:\(isPrivate)|socks:\(socks5Port ?? 0)"
            : domain

        stateLock.lock()
        if let existing = inFlightTasks[taskKey] {
            stateLock.unlock()
            return existing
        }

        let task = Task<FetchedPayload?, Never>(priority: .utility) { [weak self] in
            guard let self else { return nil }
            let (fetchSession, shouldInvalidate) = self.makeSession(isPrivate: isPrivate, socks5Port: socks5Port)
            defer {
                if shouldInvalidate {
                    fetchSession.finishTasksAndInvalidate()
                }
            }
            let payload = await self.fetchFaviconPayload(
                for: domain,
                preferredIconURL: preferredIconURL,
                session: fetchSession
            )
            self.storePayload(payload, for: domain)
            self.stateLock.lock()
            self.inFlightTasks.removeValue(forKey: taskKey)
            self.stateLock.unlock()
            return payload
        }
        inFlightTasks[taskKey] = task
        stateLock.unlock()
        return task
    }

    private func storePayload(_ payload: FetchedPayload?, for domain: String) {
        guard let payload else { return }
        cache.setObject(payload.image, forKey: domain as NSString)
        stateLock.lock()
        colorCache[domain] = payload.averageColor
        sourceURLCache[domain] = payload.sourceURL
        stateLock.unlock()
    }

    private func fetchFaviconPayload(
        for domain: String,
        preferredIconURL: URL?,
        session fetchSession: URLSession
    ) async -> FetchedPayload? {
        guard let siteURL = canonicalURL(for: domain) else { return nil }

        // 1) Fast path: download exact DOM-reported icon URL directly (zero HTML re-fetch)
        if let preferredIconURL,
           Self.isLikelyDirectIconURL(preferredIconURL),
           let direct = await downloadImage(from: preferredIconURL, session: fetchSession)
        {
            return direct
        }

        // 2) Lightweight HTML <head> scan (at most 64 KB) to pick the single best <link rel="...icon...">
        if let discoveredURL = await discoverBestIconURL(from: siteURL, session: fetchSession),
           let discovered = await downloadImage(from: discoveredURL, session: fetchSession)
        {
            return discovered
        }

        // 3) Fallback to standard /favicon.ico
        if let rootIconURL = URL(string: "/favicon.ico", relativeTo: siteURL)?.absoluteURL,
           let fallback = await downloadImage(from: rootIconURL, session: fetchSession)
        {
            return fallback
        }

        return nil
    }

    private static func isLikelyDirectIconURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        let path = url.path
        return !path.isEmpty && path != "/"
    }

    private func discoverBestIconURL(from siteURL: URL, session fetchSession: URLSession) async -> URL? {
        var request = URLRequest(url: siteURL)
        request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        request.setValue(MacDevicePreset.defaultChromiumUA, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await fetchSession.data(for: request),
              let http = response as? HTTPURLResponse,
              (200 ... 299).contains(http.statusCode),
              !data.isEmpty
        else {
            return nil
        }

        let capped = data.prefix(65_536)
        guard let html = String(data: capped, encoding: .utf8)
            ?? String(data: capped, encoding: .isoLatin1)
        else {
            return nil
        }

        let resolvedBase = response.url ?? siteURL
        return Self.extractBestIconURL(fromHTML: html, baseURL: resolvedBase)
    }

    /// Lightweight zero-dependency HTML `<link rel="...icon...">` extractor.
    static func extractBestIconURL(fromHTML html: String, baseURL: URL) -> URL? {
        guard let linkTagRegex, let attrRegex else { return nil }

        let headEndRange = html.range(of: "</head>", options: .caseInsensitive)
        let searchSlice = headEndRange.map { String(html[..<$0.upperBound]) } ?? html
        let nsSearch = searchSlice as NSString
        let fullRange = NSRange(location: 0, length: nsSearch.length)

        var bestURL: URL?
        var bestScore = -1

        for match in linkTagRegex.matches(in: searchSlice, range: fullRange) {
            let tag = nsSearch.substring(with: match.range)
            let nsTag = tag as NSString
            let tagRange = NSRange(location: 0, length: nsTag.length)

            var rel = ""
            var href = ""
            var sizes = ""
            var typeAttr = ""

            for attr in attrRegex.matches(in: tag, range: tagRange) {
                let key = nsTag.substring(with: attr.range(at: 1)).lowercased()
                let value: String = {
                    for group in 2 ... 4 {
                        let r = attr.range(at: group)
                        if r.location != NSNotFound {
                            return nsTag.substring(with: r)
                        }
                    }
                    return ""
                }()

                switch key {
                case "rel": rel = value.lowercased()
                case "href": href = value
                case "sizes": sizes = value.lowercased()
                case "type": typeAttr = value.lowercased()
                default: break
                }
            }

            guard !href.isEmpty,
                  rel.contains("icon"),
                  !rel.contains("mask-icon"),
                  let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL,
                  let scheme = resolved.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else {
                continue
            }

            var score = rel.contains("apple-touch-icon") ? 60 : 50
            let ext = resolved.pathExtension.lowercased()
            let isSVG = ext == "svg" || typeAttr.contains("svg")
            if isSVG {
                // NSImage(data:) on macOS cannot reliably decode SVG; keep as lowest-priority candidate
                score = 5
            } else if let xIdx = sizes.firstIndex(of: "x"),
                      let dim = Int(sizes[..<xIdx].filter(\.isNumber))
            {
                if dim >= 32, dim <= 128 {
                    score = 200 + dim
                } else if dim > 128 {
                    score = 150 - min(dim - 128, 100)
                } else {
                    score = dim
                }
            } else if ext == "png" || ext == "webp" {
                score += 20
            } else if ext == "ico" || ext == "jpg" || ext == "jpeg" {
                score += 10
            }

            if score > bestScore {
                bestScore = score
                bestURL = resolved
            }
        }

        return bestURL
    }

    private func downloadImage(from url: URL, session fetchSession: URLSession) async -> FetchedPayload? {
        var request = URLRequest(url: url)
        request.setValue(MacDevicePreset.defaultChromiumUA, forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await fetchSession.data(for: request),
              let http = response as? HTTPURLResponse,
              (200 ... 299).contains(http.statusCode),
              !data.isEmpty,
              data.count <= 2 * 1024 * 1024,
              let image = NSImage(data: data),
              image.size.width > 0,
              image.size.height > 0,
              let pngBytes = image.pngData()
        else {
            return nil
        }

        // Compute average color off the main actor
        let avgColor = Color(image.averageColor())
        return FetchedPayload(
            image: image,
            data: pngBytes,
            sourceURL: response.url ?? url,
            averageColor: avgColor
        )
    }

    func downloadAndSaveFavicon(
        for domain: String,
        faviconURL: URL,
        to saveURL: URL,
        isPrivate: Bool = false,
        socks5Port: Int? = nil,
        completion: @escaping (URL?, Bool) -> Void
    ) {
        let normalizedDomain = normalizeDomain(domain)
        if let cachedFavicon = cache.object(forKey: normalizedDomain as NSString) {
            let sourceURL = self.faviconURL(for: normalizedDomain)
            if isPrivate {
                DispatchQueue.main.async { completion(sourceURL, false) }
                return
            }
            DispatchQueue.global(qos: .utility).async {
                guard let pngData = cachedFavicon.pngData() else {
                    DispatchQueue.main.async { completion(nil, false) }
                    return
                }
                do {
                    try pngData.write(to: saveURL, options: .atomic)
                    DispatchQueue.main.async { completion(sourceURL, true) }
                } catch {
                    DispatchQueue.main.async { completion(nil, false) }
                }
            }
            return
        }

        let task = deduplicatedFetchTask(
            for: normalizedDomain,
            preferredIconURL: faviconURL,
            isPrivate: isPrivate,
            socks5Port: socks5Port
        )
        Task(priority: .utility) {
            guard let payload = await task.value else {
                await MainActor.run { completion(nil, false) }
                return
            }

            if isPrivate {
                await MainActor.run {
                    completion(payload.sourceURL, false)
                }
                return
            }

            let writeSucceeded: Bool = {
                do {
                    try payload.data.write(to: saveURL, options: .atomic)
                    return true
                } catch {
                    return false
                }
            }()

            await MainActor.run {
                completion(writeSucceeded ? payload.sourceURL : nil, writeSucceeded)
            }
        }
    }
}

private enum SharedCIContext {
    static let instance = CIContext(options: [.workingColorSpace: kCFNull as Any])
}

extension NSImage {
    func pngData() -> Data? {
        guard let tiffData = tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData)
        else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    func averageColor() -> NSColor {
        guard let cgImage = self.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return NSColor.gray
        }

        let inputImage = CIImage(cgImage: cgImage)
        let extentVector = CIVector(
            x: inputImage.extent.origin.x,
            y: inputImage.extent.origin.y,
            z: inputImage.extent.size.width,
            w: inputImage.extent.size.height
        )

        guard let filter = CIFilter(
            name: "CIAreaAverage",
            parameters: [kCIInputImageKey: inputImage, kCIInputExtentKey: extentVector]
        ) else {
            return NSColor.gray
        }

        guard let outputImage = filter.outputImage else {
            return NSColor.gray
        }

        var bitmap = [UInt8](repeating: 0, count: 4)
        SharedCIContext.instance.render(
            outputImage,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )

        return NSColor(
            red: CGFloat(bitmap[0]) / 255,
            green: CGFloat(bitmap[1]) / 255,
            blue: CGFloat(bitmap[2]) / 255,
            alpha: CGFloat(bitmap[3]) / 255
        )
    }
}
