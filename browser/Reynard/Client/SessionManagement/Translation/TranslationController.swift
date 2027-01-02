//
//  TranslationController.swift
//  Reynard
//
//  Full-page translation backed by GeckoView's built-in Firefox translations
//  engine (GeckoView:Translations:*). The engine rewrites the document in the
//  content process, so layout, links, buttons, form controls and dynamically
//  inserted content stay intact and translation carries over to subsequent
//  pages in the same tab.
//

import Foundation
import GeckoView
import UIKit

protocol TranslationControllerDelegate: AnyObject {
    func translationController(_ controller: TranslationController, tabFor session: GeckoSession) -> Tab?
}

@MainActor
final class TranslationController: NSObject, TranslationDelegate {
    struct PortHandoff {}

    private struct TabTranslationState {
        var isActive = false
        var isRequested = false
        var targetLanguage = "zh-CN"
        var sourceLanguage: String?
        var inFlightPair: String?
        var inFlightURL: String?
        var inFlightToken: UUID?
        var translateStarted = false
        var isAwaitingReload = false
        var reloadRetried = false
        var awaitingTranslateConfirmation = false
        var suppressStateChanges = false
    }

    private struct SessionSnapshot {
        let state: GeckoTranslationState
        let url: String?
    }

    private weak var delegate: TranslationControllerDelegate?
    private var states: [UUID: TabTranslationState] = [:]
    private var snapshots: [ObjectIdentifier: SessionSnapshot] = [:]
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]
    private var lastPresentedError: [UUID: String] = [:]
    private var lastPresentedNotice: [UUID: String] = [:]
    private var downloadNoticeShown: Set<String> = []
    private var diagnosticsInFlight: Set<UUID> = []
    private var debugTraces: [UUID: [String]] = [:]

    init(delegate: TranslationControllerDelegate) {
        self.delegate = delegate
        super.init()
    }

    // MARK: - Session wiring

    private func appendDebugTrace(for tab: Tab?, stage: String, detail: String) {
        guard let tab else {
            return
        }
        var lines = debugTraces[tab.id] ?? []
        let line = detail.isEmpty ? stage : "\(stage): \(detail)"
        lines.append(String(line.prefix(220)))
        if lines.count > 30 {
            lines.removeFirst(lines.count - 30)
        }
        debugTraces[tab.id] = lines
    }

    private func traceSuffix(for tab: Tab) -> String {
        let lines = Array((debugTraces[tab.id] ?? []).suffix(10))
        if lines.isEmpty {
            return "诊断：无任何 Gecko 事件"
        }
        return "诊断：\n" + lines.joined(separator: "\n")
    }

    func onTranslationDebug(session: GeckoSession, stage: String, detail: String) {
        let tab = delegate?.translationController(self, tabFor: session)
        appendDebugTrace(for: tab, stage: stage, detail: detail)
    }

    func registerMessageHandlers(for session: GeckoSession) {
        if let existing = session.translationDelegate,
           (existing as AnyObject) === self {
            return
        }
        session.translationDelegate = self
    }

    func detach(_ session: GeckoSession) -> PortHandoff {
        snapshots.removeValue(forKey: ObjectIdentifier(session))
        return PortHandoff()
    }

    func attach(_ session: GeckoSession, ports: PortHandoff) {
        registerMessageHandlers(for: session)
        guard let tab = delegate?.translationController(self, tabFor: session),
              let state = states[tab.id] else {
            return
        }
        if state.isRequested || state.isActive {
            beginTranslationIfPossible(for: tab, timeout: 12)
        }
    }

    // MARK: - Public API

    func isActive(for tab: Tab) -> Bool {
        return states[tab.id]?.isActive == true
    }

    func targetLanguage(for tab: Tab) -> String {
        return states[tab.id]?.targetLanguage ?? Prefs.TranslationSettings.targetLanguage
    }

    func startTranslation(for tab: Tab, target: String, source: String? = nil) {
        let targetCode = Self.normalizedTargetCode(target)
        var state = states[tab.id] ?? TabTranslationState()
        let previousTarget = state.targetLanguage
        let wasActive = state.isActive || state.translateStarted
        state.isActive = true
        state.isRequested = true
        state.translateStarted = false
        state.targetLanguage = targetCode
        state.inFlightPair = nil
        state.inFlightURL = nil
        state.inFlightToken = nil
        state.isAwaitingReload = false
        state.reloadRetried = false
        state.awaitingTranslateConfirmation = false
        state.suppressStateChanges = false
        if let source, !source.isEmpty {
            state.sourceLanguage = source
        }
        states[tab.id] = state
        Prefs.TranslationSettings.targetLanguage = targetCode
        lastPresentedError.removeValue(forKey: tab.id)
        lastPresentedNotice.removeValue(forKey: tab.id)
        runEngineDiagnostics(for: tab)

        if wasActive && Self.engineTargetTag(previousTarget).lowercased() != Self.engineTargetTag(targetCode).lowercased() {
            // GeckoView's translate() reloads the page when a pair is already
            // active. Restore to the original document ourselves and let the
            // fresh document be translated with the new target.
            snapshots.removeValue(forKey: ObjectIdentifier(tab.session))
            state = states[tab.id] ?? state
            state.isAwaitingReload = true
            states[tab.id] = state
            let session = tab.session
            Task { @MainActor [weak self, weak tab] in
                do {
                    try await session.restoreTranslatedPage()
                } catch {
                    guard let self, let tab else { return }
                    self.presentError("切换翻译语言失败：\(Self.describe(error))", for: tab)
                }
            }
            scheduleLanguageTimeout(for: tab, seconds: 25)
            return
        }
        beginTranslationIfPossible(for: tab, timeout: 25)
        // The Translations actor is often created on the initial document,
        // before the real page exists, so its first language detection
        // returns null and Gecko never retries on its own. The official
        // Translate command re-runs getLangTags() at request time, so use it
        // directly after the tap instead of waiting for a StateChange that
        // may never arrive. Source defaults to English when not supplied.
        Task { @MainActor [weak self, weak tab] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self, let tab else { return }
            self.forceTranslateIfLanguageMissing(for: tab)
        }
    }

    private func forceTranslateIfLanguageMissing(for tab: Tab) {
        guard var state = states[tab.id],
              (state.isRequested || state.isActive),
              !state.translateStarted,
              !state.awaitingTranslateConfirmation,
              state.inFlightToken == nil else {
            return
        }
        let targetTag = Self.engineTargetTag(state.targetLanguage)
        let rawSource = (state.sourceLanguage?.isEmpty == false ? state.sourceLanguage! : "en")
        let sourceTag = Self.engineSourceTag(rawSource)
        if sourceTag.lowercased() == targetTag.lowercased() {
            return
        }
        let pairKey = "\(sourceTag)->\(targetTag)"
        let token = UUID()
        state.inFlightPair = pairKey
        state.inFlightURL = tab.url ?? ""
        state.inFlightToken = token
        state.translateStarted = true
        state.isRequested = false
        state.isActive = true
        state.awaitingTranslateConfirmation = true
        states[tab.id] = state
        timeoutTasks.removeValue(forKey: tab.id)?.cancel()
        scheduleTranslateConfirmationTimeout(for: tab, seconds: 60)

        let session = tab.session
        Task { @MainActor [weak self] in
            do {
                try await session.translatePage(from: sourceTag, to: targetTag)
                self?.translationRequestFinished(for: tab, token: token)
            } catch {
                self?.translationRequestFailed(error, for: tab, token: token)
            }
        }
    }

    private func scheduleTranslateConfirmationTimeout(for tab: Tab, seconds: TimeInterval) {
        timeoutTasks[tab.id]?.cancel()
        let nanoseconds = UInt64(max(seconds, 1) * 1_000_000_000)
        let task = Task { @MainActor [weak self, weak tab] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self, let tab else { return }
            guard var state = self.states[tab.id], state.awaitingTranslateConfirmation else {
                return
            }
            state.awaitingTranslateConfirmation = false
            state.isRequested = false
            state.isActive = false
            state.translateStarted = false
            state.inFlightPair = nil
            state.inFlightURL = nil
            state.inFlightToken = nil
            self.states[tab.id] = state
            self.presentError(
                "已发送翻译请求，但 Gecko 未返回语言状态（页面未加载或浏览器进程无响应）。\n" + self.traceSuffix(for: tab),
                for: tab
            )
        }
        timeoutTasks[tab.id] = task
    }

    func pageDidStart(for tab: Tab) {
        snapshots.removeValue(forKey: ObjectIdentifier(tab.session))
        guard var state = states[tab.id], state.isRequested || state.isActive else {
            return
        }
        state.isAwaitingReload = false
        state.inFlightPair = nil
        state.inFlightURL = nil
        state.inFlightToken = nil
        state.translateStarted = false
        state.awaitingTranslateConfirmation = false
        states[tab.id] = state
        if state.isRequested {
            scheduleLanguageTimeout(for: tab, seconds: 25)
        }
    }

    func pageDidFinish(for tab: Tab) {
        guard let state = states[tab.id],
              state.isActive,
              !state.isRequested,
              !state.translateStarted,
              !state.awaitingTranslateConfirmation else {
            return
        }
        // Same-tab link navigations: Gecko's actor often ran its only
        // language detection on the initial document, so no StateChange is
        // emitted for the new page. Trigger the official Translate command
        // when loading stops, just like a user tap does.
        forceTranslateIfLanguageMissing(for: tab)
    }

    func restoreOriginal(for tab: Tab) {
        if var state = states[tab.id] {
            state.isActive = false
            state.isRequested = false
            state.translateStarted = false
            state.isAwaitingReload = false
            state.inFlightPair = nil
            state.inFlightURL = nil
            state.inFlightToken = nil
            state.awaitingTranslateConfirmation = false
            // Drop late StateChange events emitted by Gecko while the DOM was
            // being restored; otherwise a stale requestedLanguagePair event
            // flips isActive back to true and auto-retranslates the page.
            state.suppressStateChanges = true
            states[tab.id] = state
        }
        timeoutTasks.removeValue(forKey: tab.id)?.cancel()
        snapshots.removeValue(forKey: ObjectIdentifier(tab.session))

        let session = tab.session
        Task { @MainActor [weak self] in
            do {
                try await session.restoreTranslatedPage()
            } catch {
                self?.presentError(
                    "恢复原网页失败：\(Self.describe(error))",
                    for: tab
                )
            }
        }
    }

    // MARK: - Translation flow

    private func beginTranslationIfPossible(for tab: Tab, timeout: TimeInterval) {
        guard var state = states[tab.id], state.isRequested || state.isActive else {
            return
        }

        let key = ObjectIdentifier(tab.session)
        if let snapshot = snapshots[key],
           snapshot.url == nil || snapshot.url == tab.url {
            if handle(snapshot.state, for: tab) {
                return
            }
        }

        // The page's language has not been detected yet. Remember the request and
        // start translating as soon as GeckoView reports the detected language.
        if state.isRequested && !state.translateStarted {
            state.isActive = true
            states[tab.id] = state
            scheduleLanguageTimeout(for: tab, seconds: timeout)
        }
    }

    private func runEngineDiagnostics(for tab: Tab) {
        guard !diagnosticsInFlight.contains(tab.id) else {
            return
        }
        diagnosticsInFlight.insert(tab.id)
        Task { @MainActor [weak self, weak tab] in
            guard let self, let tab else {
                return
            }
            defer { self.diagnosticsInFlight.remove(tab.id) }
            let engine = await GeckoRuntimeTranslation.engineSupportProbe()
            let pref = await GeckoRuntimeTranslation.boolPrefProbe(
                "browser.translations.enable"
            )
            guard var state = self.states[tab.id],
                  state.isRequested || state.isActive else {
                return
            }
            if engine == "false" {
                state.isRequested = false
                state.isActive = false
                state.translateStarted = false
                state.isAwaitingReload = false
                state.inFlightPair = nil
                state.inFlightURL = nil
                state.inFlightToken = nil
                self.states[tab.id] = state
                self.timeoutTasks.removeValue(forKey: tab.id)?.cancel()
                self.presentError(
                    "内置翻译引擎未启用：IsTranslationEngineSupported=false（browser.translations.enable \(pref)）。\n" + self.traceSuffix(for: tab),
                    for: tab
                )
                return
            }
            if engine.hasPrefix("error:") {
                self.presentNotice(
                    "翻译引擎探测异常：\(engine)；开关 \(pref)",
                    for: tab
                )
            }
        }
    }

    private func scheduleLanguageTimeout(for tab: Tab, seconds: TimeInterval) {
        timeoutTasks[tab.id]?.cancel()
        let nanoseconds = UInt64(max(seconds, 1) * 1_000_000_000)
        let task = Task { @MainActor [weak self, weak tab] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled, let self, let tab else {
                return
            }
            guard var state = self.states[tab.id],
                  state.isRequested,
                  !state.translateStarted else {
                return
            }
            if !state.reloadRetried, let url = tab.url, !url.isEmpty {
                // Self-heal the case where the translations feature was still
                // disabled when this document's actor was created: enable the
                // pref now, then reload so Gecko creates a fresh Translations
                // actor (and detects the page language) for the new document.
                state.reloadRetried = true
                state.isRequested = true
                state.isActive = true
                self.states[tab.id] = state
                GeckoRuntime.setDefaultPrefs([
                    "browser.translations.enable": true,
                    "browser.translations.automaticallyPopup": false
                ])
                self.snapshots.removeValue(forKey: ObjectIdentifier(tab.session))
                tab.session.reload()
                self.scheduleLanguageTimeout(for: tab, seconds: 20)
                return
            }
            state.isRequested = false
            state.isActive = false
            state.isAwaitingReload = false
            state.inFlightPair = nil
            state.inFlightURL = nil
            state.inFlightToken = nil
            self.states[tab.id] = state
            Task { @MainActor [weak self, weak tab] in
                guard let self, let tab else {
                    return
                }
                let engine = await GeckoRuntimeTranslation.engineSupportProbe()
                let pref = await GeckoRuntimeTranslation.boolPrefProbe(
                    "browser.translations.enable"
                )
                self.presentError(
                    "未能识别当前页面的语言（引擎=\(engine)，开关 \(pref)）。\n" + self.traceSuffix(for: tab),
                    for: tab
                )
            }
        }
        timeoutTasks[tab.id] = task
    }

    /// Returns true when the request has been handled (started, skipped as already
    /// translated, or rejected). Returns false while waiting for language detection.
    @discardableResult
    private func handle(_ geckoState: GeckoTranslationState, for tab: Tab) -> Bool {
        guard var state = states[tab.id] else {
            return true
        }
        let requestedByUser = state.isRequested

        if let error = geckoState.error, !error.isEmpty {
            guard requestedByUser || state.translateStarted || state.inFlightPair != nil else {
                return true
            }
            state.isRequested = false
            state.isActive = false
            state.translateStarted = false
            state.inFlightPair = nil
            state.inFlightURL = nil
            state.inFlightToken = nil
            state.awaitingTranslateConfirmation = false
            states[tab.id] = state
            timeoutTasks.removeValue(forKey: tab.id)?.cancel()
            presentError(Self.friendlyMessage(for: error), for: tab)
            return true
        }

        guard let detected = geckoState.detectedLanguages,
              let rawDocLang = detected.docLangTag,
              !rawDocLang.isEmpty else {
            return false
        }

        let targetTag = Self.engineTargetTag(state.targetLanguage)
        let sourceTag = Self.engineSourceTag(rawDocLang)
        let pairKey = "\(sourceTag)->\(targetTag)"
        let currentURL = tab.url ?? ""

        // Already translating this URL with this pair.
        if geckoState.requestedLanguagePair?.sourceLanguage?.lowercased() == sourceTag.lowercased(),
           geckoState.requestedLanguagePair?.targetLanguage?.lowercased() == targetTag.lowercased() {
            state.inFlightPair = nil
            state.inFlightURL = nil
            state.inFlightToken = nil
            state.translateStarted = true
            state.isRequested = false
            state.isActive = true
            state.awaitingTranslateConfirmation = false
            states[tab.id] = state
            timeoutTasks.removeValue(forKey: tab.id)?.cancel()
            return true
        }

        if state.inFlightPair == pairKey,
           geckoState.requestedLanguagePair == nil {
            // The translate request is still pending for this document.
            return true
        }

        if !detected.isDocLangTagSupported {
            guard requestedByUser else {
                return false
            }
            state.isRequested = false
            state.isActive = false
            state.translateStarted = false
            states[tab.id] = state
            timeoutTasks.removeValue(forKey: tab.id)?.cancel()
            presentError(
                "Firefox 翻译引擎暂不支持该页面的语言（\(rawDocLang)）。",
                for: tab
            )
            return true
        }

        if sourceTag.lowercased() == targetTag.lowercased() {
            state.isRequested = false
            state.translateStarted = false
            if requestedByUser {
                state.isActive = false
                states[tab.id] = state
                timeoutTasks.removeValue(forKey: tab.id)?.cancel()
                presentNotice(
                    "当前页面已经是\(TranslationLanguageCatalog.name(for: state.targetLanguage))",
                    for: tab
                )
            } else {
                states[tab.id] = state
            }
            return true
        }

        // Fire the native Gecko translation.
        let token = UUID()
        state.inFlightPair = pairKey
        state.inFlightURL = currentURL
        state.inFlightToken = token
        state.isRequested = false
        state.translateStarted = true
        state.isActive = true
        states[tab.id] = state
        timeoutTasks.removeValue(forKey: tab.id)?.cancel()

        let session = tab.session
        if !downloadNoticeShown.contains(pairKey) {
            downloadNoticeShown.insert(pairKey)
            Task { @MainActor [weak self] in
                let bytes = await GeckoRuntimeTranslation.downloadSize(
                    from: sourceTag,
                    to: targetTag
                )
                guard let self else {
                    return
                }
                if let bytes, bytes > 0 {
                    let megabytes = Double(bytes) / (1024.0 * 1024.0)
                    let sizeText = megabytes >= 10
                        ? String(format: "%.0f MB", megabytes)
                        : String(format: "%.1f MB", megabytes)
                    self.presentAlert(
                        title: "正在准备翻译",
                        message: "首次翻译需要下载约 \(sizeText) 的语言模型，下载完成后页面会自动翻译。"
                    )
                } else if bytes == nil {
                    self.presentAlert(
                        title: "正在准备翻译",
                        message: "首次使用需要下载翻译语言模型，下载完成后页面会自动翻译。"
                    )
                }
            }
        }

        Task { @MainActor [weak self] in
            do {
                try await session.translatePage(from: sourceTag, to: targetTag)
                self?.translationRequestFinished(for: tab, token: token)
            } catch {
                self?.translationRequestFailed(error, for: tab, token: token)
            }
        }
        return true
    }

    private func translationRequestFinished(for tab: Tab, token: UUID) {
        guard var state = states[tab.id], state.inFlightToken == token else {
            return
        }
        state.inFlightPair = nil
        state.inFlightURL = nil
        state.inFlightToken = nil
        state.translateStarted = true
        state.isRequested = false
        state.isActive = true
        states[tab.id] = state
        if !state.awaitingTranslateConfirmation {
            timeoutTasks.removeValue(forKey: tab.id)?.cancel()
        }
    }

    private func translationRequestFailed(_ error: Error, for tab: Tab, token: UUID) {
        guard var state = states[tab.id], state.inFlightToken == token else {
            return
        }
        let sameURL = state.inFlightURL == (tab.url ?? "")
        state.inFlightPair = nil
        state.inFlightURL = nil
        state.inFlightToken = nil
        state.isRequested = false
        state.translateStarted = false
        state.awaitingTranslateConfirmation = false
        if sameURL {
            state.isActive = false
        }
        states[tab.id] = state
        if sameURL {
            presentError("翻译失败：\(Self.describe(error))", for: tab)
        }
    }

    // MARK: - TranslationDelegate

    func onOfferTranslate(session: GeckoSession) {
        // Translation is user initiated from the bottom menu; offers are informational.
    }

    func onTranslationStateChange(session: GeckoSession, state: GeckoTranslationState?) {
        let key = ObjectIdentifier(session)
        guard let state else {
            snapshots.removeValue(forKey: key)
            return
        }
        guard let tab = delegate?.translationController(self, tabFor: session) else {
            return
        }
        appendDebugTrace(
            for: tab,
            stage: "swift:stateChange",
            detail: "doc=\(state.detectedLanguages?.docLangTag ?? "nil") supported=\(state.detectedLanguages?.isDocLangTagSupported ?? false) pair=\(state.requestedLanguagePair?.sourceLanguage ?? "nil")->\(state.requestedLanguagePair?.targetLanguage ?? "nil") err=\(state.error ?? "nil") engineReady=\(state.isEngineReady) visible=\(state.hasVisibleChange)"
        )
        snapshots[key] = SessionSnapshot(state: state, url: tab.url)

        guard var current = states[tab.id] else {
            return
        }
        if current.suppressStateChanges {
            return
        }
        let requestedByUser = current.isRequested

        if let error = state.error, !error.isEmpty,
           requestedByUser || current.translateStarted || current.inFlightPair != nil {
            current.isRequested = false
            current.isActive = false
            current.translateStarted = false
            current.inFlightPair = nil
            current.inFlightURL = nil
            current.inFlightToken = nil
            current.awaitingTranslateConfirmation = false
            states[tab.id] = current
            timeoutTasks.removeValue(forKey: tab.id)?.cancel()
            presentError(Self.friendlyMessage(for: error), for: tab)
            return
        }

        if let pair = state.requestedLanguagePair,
           let target = pair.targetLanguage,
           target.lowercased() == Self.engineTargetTag(current.targetLanguage).lowercased() {
            current.inFlightPair = nil
            current.inFlightURL = nil
            current.inFlightToken = nil
            current.awaitingTranslateConfirmation = false
            current.translateStarted = true
            current.isRequested = false
            current.isActive = true
            states[tab.id] = current
            timeoutTasks.removeValue(forKey: tab.id)?.cancel()
        } else if state.hasVisibleChange,
                  current.isRequested || current.translateStarted || current.isActive {
            current.isActive = true
            states[tab.id] = current
        }

        if current.isAwaitingReload && state.requestedLanguagePair != nil {
            return
        }

        guard current.isRequested || (current.isActive && state.requestedLanguagePair == nil) else {
            return
        }

        if !handle(state, for: tab) {
            // Still waiting for the language; keep the timeout running.
            if current.isRequested {
                beginTranslationIfPossible(for: tab, timeout: 15)
            }
        }
    }

    // MARK: - Language helpers

    private static func normalizedTargetCode(_ code: String) -> String {
        switch code.lowercased() {
        case "zh", "zh-cn", "zh-hans", "zh-sg":
            return "zh-CN"
        case "zh-tw", "zh-hant", "zh-hk", "zh-mo":
            return "zh-TW"
        default:
            return code
        }
    }

    private static func engineTargetTag(_ appCode: String) -> String {
        switch appCode.lowercased() {
        case "zh-cn", "zh", "zh-hans", "zh-sg":
            return "zh-Hans"
        case "zh-tw", "zh-hant", "zh-hk", "zh-mo":
            return "zh-Hant"
        default:
            return appCode
        }
    }

    private static func engineSourceTag(_ rawTag: String) -> String {
        let lowered = rawTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered == "zh" || lowered.hasPrefix("zh-") || lowered.hasPrefix("zh_") {
            if lowered.contains("hant") || lowered.contains("tw") || lowered.contains("hk") || lowered.contains("mo") {
                return "zh-Hant"
            }
            return "zh-Hans"
        }
        if let primary = lowered.split(whereSeparator: { $0 == "-" || $0 == "_" }).first {
            return String(primary)
        }
        return lowered
    }

    private static func friendlyMessage(for error: String) -> String {
        let lowered = error.lowercased()
        if lowered.contains("download") || lowered.contains("network") || lowered.contains("remote") {
            return "翻译模型下载失败，请检查网络后重试（\(error)）"
        }
        if lowered.contains("not valid") {
            return "未能识别当前页面的语言（\(error)）"
        }
        return "翻译失败：\(error)"
    }

    private static func describe(_ error: Error) -> String {
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !description.isEmpty && !description.contains("GeckoHandlerError") {
            return description
        }
        return String(describing: error)
    }

    // MARK: - Alerts

    private func presentError(_ message: String, for tab: Tab) {
        let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            return
        }
        if lastPresentedError[tab.id] == clean {
            return
        }
        lastPresentedError[tab.id] = clean
        presentAlert(title: "翻译失败", message: clean)
    }

    private func presentNotice(_ message: String, for tab: Tab) {
        if lastPresentedNotice[tab.id] == message {
            return
        }
        lastPresentedNotice[tab.id] = message
        presentAlert(title: "翻译", message: message)
    }

    private func presentAlert(title: String, message: String) {
        DispatchQueue.main.async {
            guard let controller = Self.topViewController(),
                  !(controller is UIAlertController) else {
                return
            }
            let alert = UIAlertController(
                title: title,
                message: message,
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "好", style: .default))
            controller.present(alert, animated: true)
        }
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
