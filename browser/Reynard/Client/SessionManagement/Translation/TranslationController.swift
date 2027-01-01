//
//  TranslationController.swift
//  Reynard
//

import Foundation
import GeckoView
import UIKit

protocol TranslationControllerDelegate: AnyObject {
    func translationController(_ controller: TranslationController, tabFor session: GeckoSession) -> Tab?
}

final class TranslationController: NSObject, AddonMessageDelegate, AddonPortDelegate {
    struct PortHandoff {
        let ports: [AddonPort]
    }

    private struct TabTranslationState {
        var isActive: Bool
        var targetLanguage: String
        var sourceLanguage: String?
    }

    private static let extensionID = "readerview@mozac.org"
    private static let nativeAppName = "reynardTranslate"

    private weak var delegate: TranslationControllerDelegate?
    private var portsBySession: [ObjectIdentifier: [AddonPort]] = [:]
    private var states: [UUID: TabTranslationState] = [:]
    private var lastPresentedError: [UUID: String] = [:]

    init(delegate: TranslationControllerDelegate) {
        self.delegate = delegate
        super.init()
    }

    func registerMessageHandlers(for session: GeckoSession) {
        session.setAddonMessageDelegate(
            self,
            extensionID: Self.extensionID,
            nativeApp: Self.nativeAppName
        )
    }

    func detach(_ session: GeckoSession) -> PortHandoff {
        let key = ObjectIdentifier(session)
        let ports = portsBySession.removeValue(forKey: key) ?? []
        return PortHandoff(ports: ports)
    }

    func attach(_ session: GeckoSession, ports: PortHandoff) {
        registerMessageHandlers(for: session)
        let key = ObjectIdentifier(session)
        for port in ports.ports {
            port.delegate = self
            if portsBySession[key]?.contains(where: { $0 === port }) != true {
                portsBySession[key, default: []].append(port)
            }
        }
        if let tab = delegate?.translationController(self, tabFor: session) {
            broadcastCurrentState(for: tab)
        }
    }

    func isActive(for tab: Tab) -> Bool {
        return states[tab.id]?.isActive == true
    }

    func targetLanguage(for tab: Tab) -> String {
        return states[tab.id]?.targetLanguage ?? Prefs.TranslationSettings.targetLanguage
    }

    func startTranslation(for tab: Tab, target: String, source: String? = nil) {
        states[tab.id] = TabTranslationState(
            isActive: true,
            targetLanguage: target,
            sourceLanguage: source
        )
        Prefs.TranslationSettings.targetLanguage = target
        lastPresentedError.removeValue(forKey: tab.id)
        for port in ports(for: tab.session) {
            port.postMessage([
                "action": "translatePage",
                "target": target,
            ])
        }
    }

    func restoreOriginal(for tab: Tab) {
        if var state = states[tab.id] {
            state.isActive = false
            state.sourceLanguage = nil
            states[tab.id] = state
        }
        for port in ports(for: tab.session) {
            port.postMessage(["action": "restorePage"])
        }
    }

    private func ports(for session: GeckoSession) -> [AddonPort] {
        return portsBySession[ObjectIdentifier(session)] ?? []
    }

    private func broadcastCurrentState(for tab: Tab) {
        guard let state = states[tab.id], state.isActive else {
            return
        }
        for port in ports(for: tab.session) {
            port.postMessage([
                "action": "translatePage",
                "target": state.targetLanguage,
            ])
        }
    }

    // MARK: - AddonPortDelegate

    func addonPortDidConnect(_ port: AddonPort) {
        guard port.sender.extensionID == Self.extensionID else {
            return
        }
        guard port.name == Self.nativeAppName else {
            // Reader-view ports share the same extension; another controller owns them.
            return
        }
        guard let session = port.sender.session else {
            port.disconnect()
            return
        }

        port.delegate = self
        let key = ObjectIdentifier(session)
        if portsBySession[key]?.contains(where: { $0 === port }) != true {
            portsBySession[key, default: []].append(port)
        }

        guard let tab = delegate?.translationController(self, tabFor: session) else {
            return
        }
        if let state = states[tab.id], state.isActive {
            port.postMessage([
                "action": "translatePage",
                "target": state.targetLanguage,
            ])
        } else {
            port.postMessage(["action": "reset"])
        }
    }

    func addonPort(_ port: AddonPort, didReceive message: Any) {
        guard let payload = message as? [String: Any?],
              let session = port.sender.session,
              let tab = delegate?.translationController(self, tabFor: session),
              let type = payload["type"] as? String else {
            return
        }

        switch type {
        case "translateReady":
            if let language = payload["lang"] as? String, !language.isEmpty {
                if var state = states[tab.id] {
                    state.sourceLanguage = language
                    states[tab.id] = state
                }
            }
            if let state = states[tab.id], state.isActive {
                port.postMessage([
                    "action": "translatePage",
                    "target": state.targetLanguage,
                ])
            }

        case "translateTexts":
            let requestId = payload["requestId"] as? String ?? ""
            let texts = payload["texts"] as? [String] ?? []
            let source = payload["source"] as? String
                ?? states[tab.id]?.sourceLanguage
                ?? "en"
            let target = payload["target"] as? String
                ?? states[tab.id]?.targetLanguage
                ?? Prefs.TranslationSettings.targetLanguage
            guard !texts.isEmpty else {
                return
            }
            Task { [weak self, weak port] in
                do {
                    let translations = try await TranslationEngine.shared.translate(
                        texts: texts,
                        source: source,
                        target: target
                    )
                    await MainActor.run {
                        port?.postMessage([
                            "type": "translatedTexts",
                            "requestId": requestId,
                            "translations": translations,
                        ])
                    }
                } catch {
                    let message = (error as? LocalizedError)?.errorDescription
                        ?? error.localizedDescription
                    await MainActor.run {
                        port?.postMessage([
                            "type": "translationError",
                            "requestId": requestId,
                            "message": message,
                        ])
                        self?.presentError(message, for: tab)
                    }
                }
            }

        case "translationStatus":
            let state = payload["state"] as? String ?? ""
            if state == "error" {
                let message = payload["message"] as? String ?? "翻译失败"
                presentError(message, for: tab)
            } else if state == "already" {
                // The page is already in the target language; clear the active flag so
                // the menu goes back to showing the translate action.
                if var current = states[tab.id] {
                    current.isActive = false
                    states[tab.id] = current
                }
                let target = states[tab.id]?.targetLanguage
                    ?? Prefs.TranslationSettings.targetLanguage
                presentNotice(
                    "当前页面已经是\(TranslationLanguageCatalog.name(for: target))",
                    for: tab
                )
            }

        default:
            break
        }
    }

    func addonPortDidDisconnect(_ port: AddonPort) {
        guard let session = port.sender.session else {
            return
        }
        let key = ObjectIdentifier(session)
        portsBySession[key]?.removeAll { $0 === port }
        if portsBySession[key]?.isEmpty == true {
            portsBySession.removeValue(forKey: key)
        }
    }

    // MARK: - Error presentation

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
