//
//  TranslationEngine.swift
//  Reynard
//

import Foundation
import UIKit
import WebKit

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
        return try await BaiduWebTranslationService.shared.translate(
            texts: texts,
            source: source,
            target: target
        )
    }

    static func displayName(for code: String) -> String {
        return TranslationLanguageCatalog.name(for: code)
    }
}

/// Translates through Baidu Translate's own desktop page loaded in a hidden
/// WKWebView. The page exposes `window.v2Fetch`, which signs `/transapi`
/// requests with the page's own Acs token. This works on iOS 13+ and avoids
/// the Apple Translation framework's iOS 18 requirement.
@MainActor
final class BaiduWebTranslationService: NSObject, WKScriptMessageHandler {
    static let shared = BaiduWebTranslationService()

    private static let resultHandlerName = "reynardBaiduTranslateResult"
    private static let pageURL = URL(string: "https://fanyi.baidu.com/mtpe-individual/transText")!
    private static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private var webView: WKWebView?
    private var isReady = false
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var pendingRequests: [String: CheckedContinuation<[String: Any], Error>] = [:]

    private override init() {
        super.init()
    }

    func translate(
        texts: [String],
        source: String,
        target: String
    ) async throws -> [String] {
        await acquire()
        do {
            let result = try await performTranslate(
                texts: texts,
                source: source,
                target: target
            )
            release()
            return result
        } catch {
            release()
            throw error
        }
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            waiters.append(continuation)
        }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }

    private func performTranslate(
        texts: [String],
        source: String,
        target: String
    ) async throws -> [String] {
        let from = Self.baiduCode(for: source, isSource: true)
        let to = Self.baiduCode(for: target, isSource: false)
        if from != "auto" && from == to {
            return texts
        }

        try await ensureReady()

        var results = texts
        var index = 0
        while index < texts.count {
            var batchIndices: [Int] = []
            var batchTexts: [String] = []
            var characterCount = 0

            while index < texts.count, batchIndices.count < 24 {
                let raw = texts[index]
                let cleaned = Self.singleLine(raw)
                guard cleaned.range(of: "\\p{L}", options: .regularExpression) != nil else {
                    index += 1
                    continue
                }
                if !batchTexts.isEmpty,
                   characterCount + cleaned.count + 1 > 3400 {
                    break
                }
                batchIndices.append(index)
                batchTexts.append(cleaned)
                characterCount += cleaned.count + 1
                index += 1
            }

            guard !batchTexts.isEmpty else {
                continue
            }

            let joined = batchTexts.joined(separator: "\n")
            let outputs = try await requestTranslation(
                query: joined,
                from: from,
                to: to
            )

            if outputs.count == batchTexts.count {
                for (offset, originalIndex) in batchIndices.enumerated() {
                    let translated = outputs[offset].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !translated.isEmpty {
                        results[originalIndex] = translated
                    }
                }
            } else {
                // Baidu merged or split a line unexpectedly; translate this batch
                // item by item so every DOM text node keeps its own translation.
                for (offset, originalIndex) in batchIndices.enumerated() {
                    let single = try await requestTranslation(
                        query: batchTexts[offset],
                        from: from,
                        to: to
                    )
                    if let translated = single.first?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !translated.isEmpty {
                        results[originalIndex] = translated
                    }
                }
            }
        }
        return results
    }

    private func ensureReady() async throws {
        if isReady, webView != nil {
            return
        }
        ensureWebView()
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if isReady, webView != nil {
                return
            }
            if let value = try? await evaluate("typeof window.v2Fetch === 'function'") {
                let ready = (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? false
                if ready {
                    isReady = true
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        throw TranslationEngineError(message: "百度翻译服务加载超时，请检查网络后重试")
    }

    private func ensureWebView() {
        guard webView == nil else {
            return
        }
        guard let host = Self.hostViewController() else {
            return
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.userContentController.add(self, name: Self.resultHandlerName)
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: "window.chrome = window.chrome || {};",
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
        )

        let frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let view = WKWebView(frame: frame, configuration: configuration)
        view.customUserAgent = Self.desktopUserAgent
        view.isUserInteractionEnabled = false
        view.alpha = 0.01
        view.isOpaque = false
        view.backgroundColor = .clear
        host.view.insertSubview(view, at: 0)
        webView = view
        view.load(URLRequest(url: Self.pageURL))
    }

    private func evaluate(_ script: String) async throws -> Any? {
        guard let view = webView else {
            throw TranslationEngineError(message: "百度翻译服务尚未初始化")
        }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Any?, Error>) in
            view.evaluateJavaScript(script) { value, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: value)
                }
            }
        }
    }

    private func requestTranslation(
        query: String,
        from: String,
        to: String
    ) async throws -> [String] {
        guard let view = webView else {
            throw TranslationEngineError(message: "百度翻译服务尚未初始化")
        }
        let requestID = UUID().uuidString
        let payload: [String: Any] = [
            "id": requestID,
            "from": from,
            "to": to,
            "query": query,
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
        guard let json = String(data: jsonData, encoding: .utf8) else {
            throw TranslationEngineError(message: "翻译请求编码失败")
        }
        let script = """
        (function () {
          var payload = \(json);
          try {
            if (typeof window.v2Fetch !== "function") {
              window.webkit.messageHandlers.\(Self.resultHandlerName).postMessage({
                id: payload.id,
                ok: false,
                error: "v2Fetch unavailable"
              });
              return;
            }
            window.v2Fetch({
              url: "/transapi",
              args: {
                from: payload.from,
                to: payload.to,
                query: payload.query,
                source: "txt"
              },
              method: "POST",
              acsConf: { useAcsToken: true }
            }).then(function (result) {
              window.webkit.messageHandlers.\(Self.resultHandlerName).postMessage({
                id: payload.id,
                ok: true,
                value: result
              });
            }).catch(function (error) {
              window.webkit.messageHandlers.\(Self.resultHandlerName).postMessage({
                id: payload.id,
                ok: false,
                error: String((error && error.message) || error)
              });
            });
          } catch (error) {
            window.webkit.messageHandlers.\(Self.resultHandlerName).postMessage({
              id: payload.id,
              ok: false,
              error: String((error && error.message) || error)
            });
          }
        })();
        """

        let value: [String: Any] = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[String: Any], Error>) in
            pendingRequests[requestID] = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self,
                      let pending = self.pendingRequests.removeValue(forKey: requestID) else {
                    return
                }
                pending.resume(
                    throwing: TranslationEngineError(message: "翻译请求超时，请检查网络后重试")
                )
            }
            view.evaluateJavaScript(script) { [weak self] _, error in
                guard let error else {
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self,
                          let pending = self.pendingRequests.removeValue(forKey: requestID) else {
                        return
                    }
                    pending.resume(
                        throwing: TranslationEngineError(message: "翻译请求发送失败：\(error.localizedDescription)")
                    )
                }
            }
        }

        let items: [[String: Any]]
        if let array = value["data"] as? [[String: Any]] {
            items = array
        } else if let object = value["data"] as? [String: Any] {
            items = [object]
        } else {
            items = []
        }

        let outputs = items.compactMap { $0["dst"] as? String }
        guard !outputs.isEmpty else {
            if let message = value["msg"] as? String, !message.isEmpty {
                throw TranslationEngineError(message: "百度翻译返回错误：\(message)")
            }
            throw TranslationEngineError(message: "百度翻译未返回译文，请稍后重试")
        }
        return outputs
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == Self.resultHandlerName,
              let body = message.body as? [String: Any],
              let requestID = body["id"] as? String,
              let continuation = pendingRequests.removeValue(forKey: requestID) else {
            return
        }
        let ok = (body["ok"] as? Bool) ?? (body["ok"] as? NSNumber)?.boolValue ?? false
        if ok, let value = body["value"] as? [String: Any] {
            continuation.resume(returning: value)
        } else {
            let detail = body["error"] as? String ?? ""
            let message = detail == "v2Fetch unavailable"
                ? "百度翻译页面尚未准备好，请稍后重试"
                : "百度翻译返回错误，请稍后重试"
            continuation.resume(throwing: TranslationEngineError(message: message))
        }
    }

    // MARK: - Helpers

    private static func singleLine(_ value: String) -> String {
        return value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
    }

    private static func baiduCode(for code: String, isSource: Bool) -> String {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.isEmpty || normalized == "auto" || normalized == "und" {
            return isSource ? "auto" : "zh"
        }
        if normalized == "zh" || normalized.hasPrefix("zh-") || normalized.hasPrefix("zh_") {
            if normalized.contains("tw") ||
                normalized.contains("hk") ||
                normalized.contains("mo") ||
                normalized.contains("hant") {
                return "cht"
            }
            return "zh"
        }
        switch normalized {
        case "ja", "jp":
            return "jp"
        case "ko", "kor":
            return "kor"
        case "fr", "fra":
            return "fra"
        case "de", "deu":
            return "de"
        case "ru", "rus":
            return "ru"
        case "en", "eng":
            return "en"
        default:
            return normalized.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? normalized
        }
    }

    private static func hostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? scenes.compactMap { $0 as? UIWindowScene }.first
        let window = windowScene?.windows.first { $0.isKeyWindow }
            ?? windowScene?.windows.first
        return window?.rootViewController
    }
}
