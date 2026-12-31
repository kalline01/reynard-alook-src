//
//  TranslationEngine.swift
//  Reynard
//

import Combine
import Foundation
import SwiftUI
import Translation

struct TranslationEngineError: LocalizedError {
    let message: String

    var errorDescription: String? {
        return message
    }
}

final class TranslationEngine {
    static let shared = TranslationEngine()

    private init() {}

    func translate(
        texts: [String],
        source: String,
        target: String
    ) async throws -> [String] {
        guard !texts.isEmpty else {
            return []
        }
        guard #available(iOS 18.0, *) else {
            throw TranslationEngineError(message: "内置翻译需要 iOS 18 或更高版本，请使用百度翻译网页方式")
        }
        let sourceLanguage = Self.appleLanguage(for: source)
        let targetLanguage = Self.appleLanguage(for: target)
        if sourceLanguage.minimalIdentifier == targetLanguage.minimalIdentifier {
            return texts
        }
        return try await AppleTranslationService.shared.translate(
            texts: texts,
            source: sourceLanguage,
            target: targetLanguage
        )
    }

    @available(iOS 18.0, *)
    static func appleLanguage(for code: String) -> Locale.Language {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty || normalized == "auto" {
            return Locale.Language(identifier: "en")
        }
        if normalized == "zh" || normalized.hasPrefix("zh-") || normalized.hasPrefix("zh_") {
            if normalized.contains("tw") ||
                normalized.contains("hk") ||
                normalized.contains("mo") ||
                normalized.contains("hant") {
                return Locale.Language(identifier: "zh-Hant")
            }
            return Locale.Language(identifier: "zh-Hans")
        }
        let primary = normalized.split(whereSeparator: { $0 == "-" || $0 == "_" }).first
        return Locale.Language(identifier: primary.map(String.init) ?? normalized)
    }

    static func displayName(for code: String) -> String {
        return TranslationLanguageCatalog.name(for: code)
    }
}

@available(iOS 18.0, *)
@MainActor
final class AppleTranslationService: ObservableObject {
    static let shared = AppleTranslationService()

    private struct PendingBatch {
        let key: String
        let source: Locale.Language
        let target: Locale.Language
        let texts: [String]
        let requests: [TranslationSession.Request]
        let continuation: CheckedContinuation<[String], Error>
    }

    @Published var configuration: TranslationSession.Configuration?

    private var queues: [String: [PendingBatch]] = [:]
    private var order: [String] = []
    private var activeKey: String?
    private var isSessionActive = false
    private var hostingController: UIViewController?

    private init() {}

    func translate(
        texts: [String],
        source: Locale.Language,
        target: Locale.Language
    ) async throws -> [String] {
        ensureHost()
        let key = "\(source.minimalIdentifier)->\(target.minimalIdentifier)"
        let requests = texts.enumerated().map { index, text in
            TranslationSession.Request(
                sourceText: text,
                clientIdentifier: String(index)
            )
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String], Error>) in
            let batch = PendingBatch(
                key: key,
                source: source,
                target: target,
                texts: texts,
                requests: requests,
                continuation: continuation
            )
            queues[key, default: []].append(batch)
            if !order.contains(key) {
                order.append(key)
            }
            advanceIfNeeded()
        }
    }

    private func advanceIfNeeded() {
        guard !isSessionActive,
              let key = order.first,
              let batches = queues[key],
              let first = batches.first else {
            return
        }
        activeKey = key
        isSessionActive = true
        var configuration = TranslationSession.Configuration(
            source: first.source,
            target: first.target
        )
        configuration.invalidate()
        self.configuration = configuration
    }

    func handle(_ session: TranslationSession) async {
        guard let key = activeKey, let batches = queues[key], !batches.isEmpty else {
            isSessionActive = false
            advanceIfNeeded()
            return
        }
        queues.removeValue(forKey: key)
        order.removeAll { $0 == key }

        for batch in batches {
            do {
                let responses = try await session.translations(from: batch.requests)
                var results = batch.texts
                for response in responses {
                    guard let identifier = response.clientIdentifier,
                          let index = Int(identifier),
                          index < results.count else {
                        continue
                    }
                    results[index] = response.targetText
                }
                batch.continuation.resume(returning: results)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                batch.continuation.resume(
                    throwing: TranslationEngineError(message: message)
                )
            }
        }

        isSessionActive = false
        activeKey = nil
        advanceIfNeeded()
    }

    private func ensureHost() {
        guard hostingController == nil,
              let parent = Self.topViewController() else {
            return
        }
        let view = TranslationTaskView(service: self)
        let controller = UIHostingController(rootView: view)
        controller.view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        controller.view.alpha = 0.02
        controller.view.isUserInteractionEnabled = false
        controller.view.backgroundColor = .clear
        parent.addChild(controller)
        parent.view.addSubview(controller.view)
        controller.didMove(toParent: parent)
        hostingController = controller
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? scenes.compactMap { $0 as? UIWindowScene }.first
        let window = windowScene?.windows.first { $0.isKeyWindow }
            ?? windowScene?.windows.first
        var controller = window?.rootViewController
        while let presented = controller?.presentedViewController {
            controller = presented
        }
        if let navigation = controller as? UINavigationController {
            return navigation.visibleViewController ?? navigation
        }
        if let tab = controller as? UITabBarController {
            return tab.selectedViewController ?? tab
        }
        return controller
    }
}

@available(iOS 18.0, *)
private struct TranslationTaskView: View {
    @ObservedObject var service: AppleTranslationService

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(service.configuration) { session in
                await service.handle(session)
            }
    }
}
