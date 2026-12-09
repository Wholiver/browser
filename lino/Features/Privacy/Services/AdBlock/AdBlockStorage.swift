import CryptoKit
import Foundation
import zlib

final class AdBlockStorage {
    static let shared = AdBlockStorage()

    private let fileManager = FileManager.default
    private let lock = NSLock()
    private var cachedMetadata: AdBlockMetadata?

    let rootURL: URL
    let filtersURL: URL
    let compiledURL: URL
    let enginesURL: URL
    let metadataURL: URL

    init(rootURL: URL? = nil) {
        let base: URL
        if let rootURL {
            base = rootURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            base = appSupport.appendingPathComponent("Lino/AdBlock", isDirectory: true)
        }
        self.rootURL = base
        self.filtersURL = base.appendingPathComponent("filters", isDirectory: true)
        self.compiledURL = base.appendingPathComponent("compiled", isDirectory: true)
        self.enginesURL = base.appendingPathComponent("engines", isDirectory: true)
        self.metadataURL = base.appendingPathComponent("metadata.json")
        ensureDirectories()
    }

    func ensureDirectories() {
        for dir in [rootURL, filtersURL, compiledURL, enginesURL] {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func loadMetadata() -> AdBlockMetadata {
        lock.lock()
        defer { lock.unlock() }
        if let cachedMetadata {
            return cachedMetadata
        }
        guard let data = try? Data(contentsOf: metadataURL),
              let decoded = try? JSONDecoder().decode(AdBlockMetadata.self, from: data)
        else {
            let empty = AdBlockMetadata()
            cachedMetadata = empty
            return empty
        }
        cachedMetadata = decoded
        return decoded
    }

    func saveMetadata(_ metadata: AdBlockMetadata) {
        lock.lock()
        defer { lock.unlock() }
        cachedMetadata = metadata
        ensureDirectories()
        if let data = try? JSONEncoder().encode(metadata) {
            try? data.write(to: metadataURL, options: .atomic)
        }
    }

    @discardableResult
    func updateMetadata(_ mutate: (inout AdBlockMetadata) -> Void) -> AdBlockMetadata {
        lock.lock()
        defer { lock.unlock() }
        var current: AdBlockMetadata
        if let cachedMetadata {
            current = cachedMetadata
        } else if let data = try? Data(contentsOf: metadataURL),
                  let decoded = try? JSONDecoder().decode(AdBlockMetadata.self, from: data)
        {
            current = decoded
        } else {
            current = AdBlockMetadata()
        }
        mutate(&current)
        cachedMetadata = current
        ensureDirectories()
        if let data = try? JSONEncoder().encode(current) {
            try? data.write(to: metadataURL, options: .atomic)
        }
        return current
    }

    func clearFilterEngines() {
        lock.lock()
        defer { lock.unlock() }
        try? fileManager.removeItem(at: enginesURL)
        try? fileManager.createDirectory(at: enginesURL, withIntermediateDirectories: true)
    }

    func filterFileURL(for sourceId: String) -> URL {
        filtersURL.appendingPathComponent("\(sourceId).txt")
    }

    func compiledJSONURL(for bucket: AdBlockBucket) -> URL {
        compiledURL.appendingPathComponent("bucket-\(bucket.rawValue).json")
    }

    func compiledAdvancedURL(for bucket: AdBlockBucket) -> URL {
        compiledURL.appendingPathComponent("bucket-\(bucket.rawValue).adv.txt")
    }

    func compiledMaskJSONURL(for mask: AdBlockCategoryMask) -> URL {
        compiledURL.appendingPathComponent("combined-\(mask.storageKey).json")
    }

    func clearCompiledMasks() {
        lock.lock()
        defer { lock.unlock() }
        guard let items = try? fileManager.contentsOfDirectory(at: compiledURL, includingPropertiesForKeys: nil) else {
            return
        }
        for item in items where item.lastPathComponent.hasPrefix("combined-") {
            try? fileManager.removeItem(at: item)
        }
    }

    func engineContainerURL(for mask: AdBlockCategoryMask) -> URL {
        let url = enginesURL.appendingPathComponent(mask.storageKey, isDirectory: true)
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func loadSourceText(for sourceId: String) -> String? {
        let localURL = filterFileURL(for: sourceId)
        if let text = try? String(contentsOf: localURL, encoding: .utf8), !text.isEmpty {
            return text
        }
        guard let bundledData = Self.loadBundledAdBlockResource(named: sourceId, extension: "txt.gz"),
              let decompressed = Self.gunzip(bundledData)
        else {
            return nil
        }
        return String(data: decompressed, encoding: .utf8)
    }

    func saveSourceText(_ text: String, for sourceId: String) throws {
        ensureDirectories()
        try text.write(to: filterFileURL(for: sourceId), atomically: true, encoding: .utf8)
    }

    func loadCompiledJSON(for bucket: AdBlockBucket) -> String? {
        try? String(contentsOf: compiledJSONURL(for: bucket), encoding: .utf8)
    }

    func loadCompiledAdvancedRules(for bucket: AdBlockBucket) -> String? {
        try? String(contentsOf: compiledAdvancedURL(for: bucket), encoding: .utf8)
    }

    func loadCompiledMaskJSON(for mask: AdBlockCategoryMask) -> String? {
        try? String(contentsOf: compiledMaskJSONURL(for: mask), encoding: .utf8)
    }

    func saveCompiledMaskJSON(_ safariJSON: String, for mask: AdBlockCategoryMask) throws {
        ensureDirectories()
        try safariJSON.write(to: compiledMaskJSONURL(for: mask), atomically: true, encoding: .utf8)
    }

    func saveCompiledOutput(
        safariJSON: String,
        advancedRules: String?,
        for bucket: AdBlockBucket
    ) throws {
        ensureDirectories()
        try safariJSON.write(to: compiledJSONURL(for: bucket), atomically: true, encoding: .utf8)
        let advURL = compiledAdvancedURL(for: bucket)
        if let advancedRules, !advancedRules.isEmpty {
            try advancedRules.write(to: advURL, atomically: true, encoding: .utf8)
        } else {
            try? fileManager.removeItem(at: advURL)
        }
    }

    static func shortHash(of text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    static func loadBundledAdBlockResource(named name: String, extension ext: String) -> Data? {
        let bundles = [Bundle.main, Bundle(for: AdBlockStorage.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: name, withExtension: ext, subdirectory: "AdBlock")
                ?? bundle.url(forResource: name, withExtension: ext),
               let data = try? Data(contentsOf: url)
            {
                return data
            }
        }
        return nil
    }

    /// Decompresses gzip/zlib data using system `libz`.
    static func gunzip(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }

        var stream = z_stream()
        var status = inflateInit2_(&stream, MAX_WBITS + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data(capacity: data.count * 3)
        let chunkSize = 65_536
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer { buffer.deallocate() }

        return data.withUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) -> Data? in
            guard let baseAddress = rawBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return nil
            }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: baseAddress)
            stream.avail_in = uInt(data.count)

            repeat {
                stream.next_out = buffer
                stream.avail_out = uInt(chunkSize)
                status = inflate(&stream, Z_NO_FLUSH)
                let written = chunkSize - Int(stream.avail_out)
                if written > 0 {
                    output.append(buffer, count: written)
                }
            } while status == Z_OK

            return status == Z_STREAM_END ? output : nil
        }
    }
}
