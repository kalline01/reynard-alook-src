//
//  TranslationDelegate.swift
//  GeckoView
//
//  GeckoView session translations (GeckoView:Translations:*).
//  Wraps Firefox's built-in full-page translation engine.
//

import Foundation

public struct GeckoTranslationPair {
    public let sourceLanguage: String?
    public let targetLanguage: String?
}

public struct GeckoTranslationDetectedLanguages {
    public let userLangTag: String?
    public let isDocLangTagSupported: Bool
    public let docLangTag: String?
}

public struct GeckoTranslationLanguageTags {
    public let docLangTag: String?
    public let userLangTag: String?
    public let isDocLangTagSupported: Bool
    public let htmlLangAttribute: String?

    public init(
        docLangTag: String?,
        userLangTag: String?,
        isDocLangTagSupported: Bool,
        htmlLangAttribute: String?
    ) {
        self.docLangTag = docLangTag
        self.userLangTag = userLangTag
        self.isDocLangTagSupported = isDocLangTagSupported
        self.htmlLangAttribute = htmlLangAttribute
    }
}

public struct GeckoTranslationState {
    public let requestedLanguagePair: GeckoTranslationPair?
    public let error: String?
    public let detectedLanguages: GeckoTranslationDetectedLanguages?
    public let isEngineReady: Bool
    public let hasVisibleChange: Bool
}

public protocol TranslationDelegate: AnyObject {
    @MainActor
    func onOfferTranslate(session: GeckoSession)
    @MainActor
    func onTranslationStateChange(session: GeckoSession, state: GeckoTranslationState?)
    @MainActor
    func onTranslationDebug(session: GeckoSession, stage: String, detail: String)
}

public extension TranslationDelegate {
    @MainActor
    func onOfferTranslate(session: GeckoSession) {}
    @MainActor
    func onTranslationStateChange(session: GeckoSession, state: GeckoTranslationState?) {}
    @MainActor
    func onTranslationDebug(session: GeckoSession, stage: String, detail: String) {}
}

enum TranslationEvents: String, CaseIterable {
    case offer = "GeckoView:Translations:Offer"
    case stateChange = "GeckoView:Translations:StateChange"
    case debug = "GeckoView:Translations:Debug"
}

private func translationDictionary(_ value: Any?) -> [String: Any]? {
    if let dictionary = value as? [String: Any] {
        return dictionary
    }
    if let dictionary = value as? [String: Any?] {
        return dictionary.compactMapValues { $0 }
    }
    return nil
}

private func parseTranslationState(_ payload: [String: Any]?) -> GeckoTranslationState? {
    guard let payload else {
        return nil
    }

    let pairPayload = translationDictionary(payload["requestedLanguagePair"])
    let pair = pairPayload.map {
        GeckoTranslationPair(
            sourceLanguage: PayloadValue.string($0["sourceLanguage"]),
            targetLanguage: PayloadValue.string($0["targetLanguage"])
        )
    }

    let detectedPayload = translationDictionary(payload["detectedLanguages"])
    let detected = detectedPayload.map {
        GeckoTranslationDetectedLanguages(
            userLangTag: PayloadValue.string($0["userLangTag"]),
            isDocLangTagSupported: PayloadValue.bool($0["isDocLangTagSupported"]) ?? false,
            docLangTag: PayloadValue.string($0["docLangTag"])
        )
    }

    return GeckoTranslationState(
        requestedLanguagePair: pair,
        error: PayloadValue.string(payload["error"]),
        detectedLanguages: detected,
        isEngineReady: PayloadValue.bool(payload["isEngineReady"]) ?? false,
        hasVisibleChange: PayloadValue.bool(payload["hasVisibleChange"]) ?? false
    )
}

func newTranslationHandler(_ session: GeckoSession) -> GeckoSessionHandler {
    GeckoSessionHandler(
        moduleName: "GeckoViewTranslations",
        events: TranslationEvents.allCases.map(\.rawValue),
        session: session
    ) { @MainActor session, delegate, type, message in
        guard let delegate = delegate as? TranslationDelegate else {
            return nil
        }
        switch TranslationEvents(rawValue: type) {
        case .offer:
            delegate.onOfferTranslate(session: session)
        case .stateChange:
            let data = translationDictionary(message?["data"])
            delegate.onTranslationStateChange(
                session: session,
                state: parseTranslationState(data)
            )
        case .debug:
            let stage = PayloadValue.string(message?["stage"]) ?? "?"
            let detail = PayloadValue.string(message?["detail"]) ?? ""
            delegate.onTranslationDebug(session: session, stage: stage, detail: detail)
        case .none:
            throw GeckoHandlerError("unknown translation event \(type)")
        }
        return nil
    }
}
