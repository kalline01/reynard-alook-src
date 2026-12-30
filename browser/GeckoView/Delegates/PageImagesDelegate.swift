//
//  PageImagesDelegate.swift
//  GeckoView
//

import Foundation

public struct PageImageInfo {
    public let url: String
    public let alt: String
    public let width: Int
    public let height: Int
    
    public init(url: String, alt: String, width: Int, height: Int) {
        self.url = url
        self.alt = alt
        self.width = width
        self.height = height
    }
}

public protocol PageImagesDelegate: AnyObject {
    @MainActor
    func onPageImages(session: GeckoSession, requestId: String, images: [PageImageInfo])
}

enum PageImagesEvent: String {
    case result = "GeckoView:PageImages"
}

final class PageImagesSessionHandler: GeckoSessionHandlerCommon {
    let moduleName: String? = nil
    let events: [String] = [PageImagesEvent.result.rawValue]
    var enabled: Bool { true }
    
    weak var delegate: PageImagesDelegate?
    
    @MainActor
    func handleMessage(type: String, message: [String: Any?]?) async throws -> Any? {
        guard type == PageImagesEvent.result.rawValue else {
            return nil
        }
        guard let delegate, let session = weakSession else {
            return nil
        }
        let requestId = message?["requestId"] as? String ?? ""
        let rawImages = message?["images"] as? [[String: Any]] ?? []
        let images: [PageImageInfo] = rawImages.compactMap { entry in
            guard let url = entry["url"] as? String, !url.isEmpty else {
                return nil
            }
            let alt = entry["alt"] as? String ?? ""
            let width = (entry["width"] as? NSNumber)?.intValue ?? 0
            let height = (entry["height"] as? NSNumber)?.intValue ?? 0
            return PageImageInfo(url: url, alt: alt, width: width, height: height)
        }
        delegate.onPageImages(session: session, requestId: requestId, images: images)
        return nil
    }
    
    private weak var weakSession: GeckoSession?
    
    init(session: GeckoSession) {
        self.weakSession = session
    }
}