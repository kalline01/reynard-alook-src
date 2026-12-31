//
//  TranslationEngine.swift
//  Reynard
//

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
            throw TranslationEngineError(message: "内置翻译需要 iOS 18 或更高版本")
        }
        return try await translateModern(texts: texts, source: source, target: target)
    }

    @available(iOS 18.0, *)
    private func translateModern(
        texts: [String],
        source: String,
        target: String
    ) async throws -> [String] {
        let sourceLanguage = Self.appleLanguage(for: source)
        let targetLanguage = Self.appleLanguage(for: target)
        if sourceLanguage.minimalIdentifier == targetLanguage.minimalIdentifier {
            return texts
        }

        let availability = LanguageAvailability()
        let status = await availability.status(from: sourceLanguage, to: targetLanguage)
        switch status {
        case .installed:
            break
        case .supported:
            try await TranslationLanguageInstaller.shared.prepare(
                source: sourceLanguage,
                target: targetLanguage
            )
        default:
            throw TranslationEngineError(
                message: "系统翻译暂不支持 \(Self.displayName(for: source)) → \(Self.displayName(for: target))"
            )
        }

        let session: TranslationSession
        do {
            session = try TranslationSession(
                installedSource: sourceLanguage,
                target: targetLanguage
            )
        } catch {
            throw TranslationEngineError(message: "翻译语言包尚未就绪，请重试")
        }

        let requests = texts.enumerated().map { index, text in
            TranslationSession.Request(
                sourceText: text,
                clientIdentifier: String(index)
            )
        }
        let responses = try await session.translations(from: requests)
        var results = texts
        for response in responses {
            guard let identifier = response.clientIdentifier,
                  let index = Int(identifier),
                  index < results.count else {
                continue
            }
            results[index] = response.targetText
        }
        return results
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
final class TranslationLanguageInstaller {
    static let shared = TranslationLanguageInstaller()

    private var pendingContinuation: CheckedContinuation<Void, Error>?
    private var hostingController: UIViewController?

    private init() {}

    func prepare(source: Locale.Language, target: Locale.Language) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if let pending = pendingContinuation {
                pending.resume(throwing: TranslationEngineError(message: "翻译语言包准备被中断"))
            }
            pendingContinuation = continuation
            attachPrepareView(source: source, target: target)
        }
    }

    private func attachPrepareView(source: Locale.Language, target: Locale.Language) {
        removePrepareView()
        guard let parent = Self.topViewController() else {
            finish(.failure(TranslationEngineError(message: "当前页面无法显示语言包下载提示")))
            return
        }

        let configuration = TranslationSession.Configuration(source: source, target: target)
        let view = TranslationPrepareView(configuration: configuration) { [weak self] session in
            do {
                try await session.prepareTranslation()
                await MainActor.run {
                    self?.finish(.success(()))
                }
            } catch {
                await MainActor.run {
                    self?.finish(.failure(error))
                }
            }
        }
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

    private func removePrepareView() {
        hostingController?.willMove(toParent: nil)
        hostingController?.view.removeFromSuperview()
        hostingController?.removeFromParent()
        hostingController = nil
    }

    private func finish(_ result: Result<Void, Error>) {
        removePrepareView()
        let continuation = pendingContinuation
        pendingContinuation = nil
        continuation?.resume(with: result)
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
private struct TranslationPrepareView: View {
    let configuration: TranslationSession.Configuration
    let onSession: (TranslationSession) async -> Void

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .translationTask(configuration) { session in
                await onSession(session)
            }
    }
}
