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

/// Translates through Baidu Translate in a hidden WKWebView.
///
/// Primary path: load Baidu's desktop translator, which exposes `window.v2Fetch`
/// for signed `/transapi` requests. Each batch is sent as newline-separated
/// lines so Baidu returns one translated line per DOM text node.
///
/// Fallback path: if the desktop page does not expose `v2Fetch` (or a request
/// fails), load Baidu's mobile translation result page, which works on every
/// iOS version without any API token, and read the translated DOM node.
@MainActor
final class BaiduWebTranslationService: NSObject, WKScriptMessageHandler {
    static let shared = BaiduWebTranslationService()

    private enum Mode {
        case desktop
        case mobile
    }

    private static let resultHandlerName = "reynardBaiduTranslateResult"
    private static let desktopPageURL = URL(string: "https://fanyi.baidu.com/mtpe-individual/transText")!
    private static let mobilePageBase = "https://fanyi.baidu.com/m/trans"
    private static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 15_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.3 Mobile/15E148 Safari/604.1"

    private var webView: WKWebView?
    private var mode: Mode = .desktop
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
            let useDesktop = mode == .desktop
            let maxItems = useDesktop ? 24 : 32
            let maxCharacters = useDesktop ? 3400 : 3000
            var batchIndices: [Int] = []
            var batchTexts: [String] = []
            var characterCount = 0

            while index < texts.count, batchIndices.count < maxItems {
                let raw = texts[index]
                let cleaned = Self.singleLine(raw)
                guard cleaned.range(of: "\\p{L}", options: .regularExpression) != nil else {
                    index += 1
                    continue
                }
                if !batchTexts.isEmpty,
                   characterCount + cleaned.count + 1 > maxCharacters {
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

            let outputs = try await translateBatch(
                batchTexts,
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
                let singles = try await translateIndividually(
                    batchTexts,
                    from: from,
                    to: to
                )
                for (offset, originalIndex) in batchIndices.enumerated() {
                    let translated = singles[offset].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !translated.isEmpty {
                        results[originalIndex] = translated
                    }
                }
            }
        }
        return results
    }

    private func translateBatch(
        _ batchTexts: [String],
        from: String,
        to: String
    ) async throws -> [String] {
        if mode == .desktop {
            let joined = batchTexts.joined(separator: "\n")
            do {
                return try await requestDesktopTranslation(
                    query: joined,
                    from: from,
                    to: to
                )
            } catch {
                // The desktop page or its v2Fetch bridge is unavailable; switch to
                // the mobile result page, which needs no page-level API.
                mode = .mobile
                isReady = false
            }
        }
        return try await requestMobileTranslation(
            texts: batchTexts,
            from: from,
            to: to
        )
    }

    private func translateIndividually(
        _ batchTexts: [String],
        from: String,
        to: String
    ) async throws -> [String] {
        var results: [String] = []
        for text in batchTexts {
            let single = try await translateBatch(
                [text],
                from: from,
                to: to
            )
            results.append(single.first ?? text)
        }
        return results
    }

    private func ensureReady() async throws {
        ensureWebView()
        if mode == .mobile {
            return
        }
        if isReady, webView != nil {
            return
        }
        let deadline = Date().addingTimeInterval(12)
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
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
        mode = .mobile
        isReady = false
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
        if mode == .desktop {
            view.load(URLRequest(url: Self.desktopPageURL))
        }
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

    // MARK: - Desktop page + v2Fetch

    private func requestDesktopTranslation(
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
                valueJSON: JSON.stringify(result)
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
                try? await Task.sleep(nanoseconds: 12_000_000_000)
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
            throw TranslationEngineError(message: "百度翻译未返回译文")
        }
        return outputs
    }

    // MARK: - Mobile result page scraping fallback

    private func requestMobileTranslation(
        texts: [String],
        from: String,
        to: String
    ) async throws -> [String] {
        guard let view = webView else {
            throw TranslationEngineError(message: "百度翻译服务尚未初始化")
        }
        view.customUserAgent = Self.mobileUserAgent

        let marker = texts.contains(where: { $0.contains("[0]") }) ? "[1]" : "[0]"
        let query: String
        if texts.count == 1 {
            query = texts[0]
        } else {
            query = texts.joined(separator: "\n\(marker)\n")
        }

        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var components = URLComponents(string: Self.mobilePageBase)
        components?.queryItems = [
            URLQueryItem(name: "from", value: from),
            URLQueryItem(name: "to", value: to),
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "_r", value: token),
        ]
        guard let url = components?.url else {
            throw TranslationEngineError(message: "翻译地址构造失败")
        }
        view.load(URLRequest(url: url))

        let probeScript = """
        JSON.stringify((function () {
          var dst = document.querySelector('[class*="machineDst"]');
          var src = document.querySelector('[class*="machineSrc"]');
          return {
            href: location.href,
            dst: dst ? dst.innerText : "",
            src: src ? src.innerText : ""
          };
        })())
        """

        let normalizedSource = texts.joined()
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        let deadline = Date().addingTimeInterval(25)
        var translated = ""
        while Date() < deadline {
            if let raw = try? await evaluate(probeScript),
               let json = raw as? String,
               let data = json.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let href = object["href"] as? String ?? ""
                let dst = (object["dst"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let src = object["src"] as? String ?? ""
                let normalizedDst = dst.replacingOccurrences(
                    of: "\\s+",
                    with: "",
                    options: .regularExpression
                )
                let hasTranslated = texts.count == 1 || normalizedDst != normalizedSource
                if href.contains("_r=\(token)"),
                   !dst.isEmpty,
                   hasTranslated,
                   texts.count == 1 || src.contains(marker) {
                    translated = dst
                    break
                }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }

        guard !translated.isEmpty else {
            throw TranslationEngineError(message: "百度翻译页面加载超时，请检查网络后重试")
        }
        if texts.count == 1 {
            return [translated]
        }

        let pieces = translated
            .components(separatedBy: marker)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if pieces.count == texts.count, pieces.allSatisfy({ !$0.isEmpty }) {
            return pieces
        }

        var results: [String] = []
        for text in texts {
            let single = try await requestMobileTranslation(texts: [text], from: from, to: to)
            results.append(single.first ?? text)
        }
        return results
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
        if ok,
           let json = body["valueJSON"] as? String,
           let data = json.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data),
           let value = object as? [String: Any] {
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
