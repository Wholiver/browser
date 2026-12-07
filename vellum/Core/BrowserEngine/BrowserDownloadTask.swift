import Foundation

final class BrowserDownloadTask: NSObject {
    let id = UUID()
    var originalURL: URL
    let preferredFilename: String?
    var onDestinationRequest: ((URLResponse, String, @escaping (URL?) -> Void) -> Void)?
    var onRedirect: ((URL) -> Void)?
    var onFinish: (() -> Void)?
    var onFail: ((Error) -> Void)?

    private let handle: VellumCEFDownloadHandle

    init(handle: VellumCEFDownloadHandle) {
        self.handle = handle
        self.originalURL = handle.originalURL
        let trimmed = handle.preferredFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preferredFilename = (trimmed?.isEmpty == false) ? trimmed : nil
        super.init()

        handle.onDestinationRequest = { [weak self] suggestedFilename, expectedSize, mimeType, completion in
            guard let self else {
                completion(nil)
                return
            }
            let response = URLResponse(
                url: self.originalURL,
                mimeType: mimeType,
                expectedContentLength: Int(min(expectedSize, Int64(Int.max))),
                textEncodingName: nil
            )
            if let onDestinationRequest = self.onDestinationRequest {
                onDestinationRequest(response, suggestedFilename, completion)
            } else {
                completion(nil)
            }
        }

        handle.onRedirect = { [weak self] newURL in
            guard let self else { return }
            self.originalURL = newURL
            self.onRedirect?(newURL)
        }

        handle.onFinish = { [weak self] in
            self?.onFinish?()
        }

        handle.onFail = { [weak self] error in
            self?.onFail?(error)
        }
    }

    var progress: Progress {
        handle.progress
    }

    func cancel() {
        handle.cancel()
    }

    func clearHandlers() {
        onDestinationRequest = nil
        onRedirect = nil
        onFinish = nil
        onFail = nil
        handle.clearHandlers()
    }
}
