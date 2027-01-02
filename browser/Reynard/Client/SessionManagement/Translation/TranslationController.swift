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

    private static func localized(_ key: String, _ arguments: CVarArg...) -> String {
        let format = NSLocalizedString(key, comment: "")
        guard !arguments.isEmpty else {
            return format
        }
        return String(format: format, arguments: arguments)
    }

    private func traceSuffix(for tab: Tab) -> String {
        let lines = Array((debugTraces[tab.id] ?? []).suffix(10))
        if lines.isEmpty {
            return Self.localized("Diagnostics: no Gecko events")
        }
        return Self.localized("Diagnostics:\n%@", lines.joined(separator: "\n"))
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
            // active. Restore the original document in place first, then
            // translate the restored DOM with the new target language.
            let priorState = state
            snapshots.removeValue(forKey: ObjectIdentifier(tab.session))
            state = states[tab.id] ?? state
            state.isAwaitingReload = true
            state.isRequested = false
            state.translateStarted = false
            state.inFlightPair = nil
            state.inFlightURL = nil
            state.inFlightToken = nil
            state.awaitingTranslateConfirmation = false
            state.suppressStateChanges = true
            states[tab.id] = state
            timeoutTasks.removeValue(forKey: tab.id)?.cancel()
            let session = tab.session
            Task { @MainActor [weak self, weak tab] in
                do {
                    try await session.restoreTranslatedPage()
                    guard let self, let tab,
                          var current = self.states[tab.id],
                          current.targetLanguage == targetCode else {
                        return
                    }
                    current.isAwaitingReload = false
                    current.suppressStateChanges = false
                    current.isRequested = true
                    current.isActive = true
                    current.translateStarted = false
                    current.awaitingTranslateConfirmation = false
                    current.inFlightPair = nil
                    current.inFlightURL = nil
                    current.inFlightToken = nil
                    self.states[tab.id] = current
                    self.beginTranslationIfPossible(for: tab, timeout: 25)
                    self.scheduleForcedTranslation(for: tab)
                } catch {
                    guard let self, let tab else { return }
                    if let priorState, self.states[tab.id]?.targetLanguage == targetCode {
                        self.states[tab.id] = priorState
                    }
                    self.presentError(Self.localized("Failed to switch translation language: %@", Self.describe(error)), for: tab)
                }
            }
            return
        }
        beginTranslationIfPossible(for: tab, timeout: 25)
        scheduleForcedTranslation(for: tab)
    }

    private func scheduleForcedTranslation(for tab: Tab) {
        Task { @MainActor [weak self, weak tab] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self, let tab else { return }
            self.forceTranslateIfLanguageMissing(for: tab)
        }
    }

    private func detectedPageLanguage(for tab: Tab, session: GeckoSession) async -> GeckoTranslationLanguageTags? {
        let key = ObjectIdentifier(session)
        if let snapshot = snapshots[key],
           snapshot.url == nil || snapshot.url == tab.url,
           let detected = snapshot.state.detectedLanguages,
           let docLang = detected.docLangTag,
           !docLang.isEmpty {
            return GeckoTranslationLanguageTags(
                docLangTag: docLang,
                userLangTag: detected.userLangTag,
                isDocLangTagSupported: detected.isDocLangTagSupported,
                htmlLangAttribute: nil
            )
        }
        return try? await session.detectPageLanguage()
    }

    private func forceTranslateIfLanguageMissing(for tab: Tab) {
        guard var state = states[tab.id],
              (state.isRequested || state.isActive),
              !state.translateStarted,
              !state.awaitingTranslateConfirmation,
              state.inFlightToken == nil else {
            return
        }
        let token = UUID()
        let explicitSource = state.sourceLanguage?.trimmingCharacters(in: .whitespacesAndNewlines)
        state.inFlightToken = token
        state.awaitingTranslateConfirmation = true
        states[tab.id] = state
        timeoutTasks.removeValue(forKey: tab.id)?.cancel()

        let session = tab.session
        Task { @MainActor [weak self, weak tab] in
            guard let self, let tab else { return }
            var detected: GeckoTranslationLanguageTags?
            if explicitSource?.isEmpty != false {
                detected = await self.detectedPageLanguage(for: tab, session: session)
            }
            guard var current = self.states[tab.id], current.inFlightToken == token else {
                return
            }
            current.awaitingTranslateConfirmation = false
            if let detected, !detected.isDocLangTagSupported {
                let requestedByUser = current.isRequested
                current.isRequested = false
                current.isActive = false
                current.translateStarted = false
                current.inFlightPair = nil
                current.inFlightURL = nil
                current.inFlightToken = nil
                self.states[tab.id] = current
                if requestedByUser, let docLang = detected.docLangTag {
                    self.presentError(
                        Self.localized("The translation engine does not support this page language (%@) yet.", docLang),
                        for: tab
                    )
                }
                return
            }
            let targetTag = Self.engineTargetTag(current.targetLanguage)
            let rawSource: String
            if let explicitSource, !explicitSource.isEmpty {
                rawSource = explicitSource
            } else if let detectedLang = detected?.docLangTag, !detectedLang.isEmpty {
                rawSource = detectedLang
            } else {
                rawSource = "en"
            }
            let sourceTag = Self.engineSourceTag(rawSource)
            if sourceTag.lowercased() == targetTag.lowercased() {
                let requestedByUser = current.isRequested
                current.isRequested = false
                current.isActive = false
                current.translateStarted = false
                current.inFlightPair = nil
                current.inFlightURL = nil
                current.inFlightToken = nil
                current.awaitingTranslateConfirmation = false
                self.states[tab.id] = current
                if requestedByUser {
                    self.presentNotice(
                        Self.localized("This page is already in %@.", TranslationLanguageCatalog.name(for: current.targetLanguage)),
                        for: tab
                    )
                }
                return
            }
            let pairKey = "\(sourceTag)->\(targetTag)"
            current.inFlightPair = pairKey
            current.inFlightURL = tab.url ?? ""
            current.inFlightToken = token
            current.translateStarted = true
            current.isRequested = false
            current.isActive = true
            current.awaitingTranslateConfirmation = false
            self.states[tab.id] = current
            do {
                try await session.translatePage(from: sourceTag, to: targetTag)
                self.translationRequestFinished(for: tab, token: token)
            } catch {
                self.translationRequestFailed(error, for: tab, token: token)
            }
        }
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
        let previousState = states[tab.id]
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
                guard let self else { return }
                if let previousState {
                    self.states[tab.id] = previousState
                }
                self.presentError(
                    Self.localized("Failed to restore the original page: %@", Self.describe(error)),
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
                    Self.localized("Built-in translation engine is disabled: IsTranslationEngineSupported=false (browser.translations.enable %@).\n%@", pref, self.traceSuffix(for: tab)),
                    for: tab
                )
                return
            }
            if engine.hasPrefix("error:") {
                self.presentNotice(
                    Self.localized("Translation engine probe error: %@; pref %@", engine, pref),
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
                    Self.localized("Could not detect the language of this page (engine=%@, pref=%@).\n%@", engine, pref, self.traceSuffix(for: tab)),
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
                Self.localized("The translation engine does not support this page language (%@) yet.", rawDocLang),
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
                    Self.localized("This page is already in %@.", TranslationLanguageCatalog.name(for: state.targetLanguage)),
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
                        title: Self.localized("Preparing Translation"),
                        message: Self.localized("The first translation downloads a language model of about %@. The page will translate automatically when the download finishes.", sizeText)
                    )
                } else if bytes == nil {
                    self.presentAlert(
                        title: Self.localized("Preparing Translation"),
                        message: Self.localized("The first use downloads a translation language model. The page will translate automatically when the download finishes.")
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
        state.awaitingTranslateConfirmation = false
        states[tab.id] = state
        timeoutTasks.removeValue(forKey: tab.id)?.cancel()
    }

    private func translationRequestFailed(_ error: Error, for tab: Tab, token: UUID) {
        guard var state = states[tab.id], state.inFlightToken == token else {
            return
        }
        let sameURL = state.inFlightURL == (tab.url ?? "")
        if let pairKey = state.inFlightPair {
            downloadNoticeShown.remove(pairKey)
        }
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
            presentError(Self.localized("Translation failed: %@", Self.describe(error)), for: tab)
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
            return Self.localized("Failed to download the translation model. Check the network and try again (%@).", error)
        }
        if lowered.contains("not valid") {
            return Self.localized("Could not detect the page language (%@)", error)
        }
        return Self.localized("Translation failed: %@", error)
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
        presentAlert(title: Self.localized("Translation Failed"), message: clean)
    }

    private func presentNotice(_ message: String, for tab: Tab) {
        if lastPresentedNotice[tab.id] == message {
            return
        }
        lastPresentedNotice[tab.id] = message
        presentAlert(title: Self.localized("Translate"), message: message)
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
            alert.addAction(UIAlertAction(title: Self.localized("OK"), style: .default))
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
