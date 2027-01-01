//
//  GeckoRuntimeTranslation.swift
//  GeckoView
//
//  Runtime-scoped GeckoView translations queries.
//

import Foundation

public enum GeckoRuntimeTranslation {
    public static func isEngineSupported() async -> Bool {
        do {
            let response = try await GeckoEventDispatcherWrapper.runtimeInstance.query(
                type: "GeckoView:Translations:IsTranslationEngineSupported"
            )
            return PayloadValue.bool(response) == true
        } catch {
            return false
        }
    }
    
    public static func preferredLanguages() async -> [String] {
        do {
            let response = try await GeckoEventDispatcherWrapper.runtimeInstance.query(
                type: "GeckoView:Translations:PreferredLanguages"
            )
            if let payload = response as? [String: Any] {
                return PayloadValue.strings(payload["preferredLanguages"])
            }
            if let payload = response as? [String: Any?] {
                return PayloadValue.strings(payload["preferredLanguages"] ?? nil)
            }
            return []
        } catch {
            return []
        }
    }
    
    public static func downloadSize(from sourceLanguage: String, to targetLanguage: String) async -> Int64? {
        do {
            let response = try await GeckoEventDispatcherWrapper.runtimeInstance.query(
                type: "GeckoView:Translations:GetTranslateDownloadSize",
                message: [
                    "fromLanguage": sourceLanguage,
                    "toLanguage": targetLanguage,
                ]
            )
            if let payload = response as? [String: Any] {
                return PayloadValue.int64(payload["bytes"]) ?? 0
            }
            if let payload = response as? [String: Any?] {
                return PayloadValue.int64(payload["bytes"] ?? nil) ?? 0
            }
            return nil
        } catch {
            return nil
        }
    }

    /// Returns a human-readable result for the native engine support probe.
    /// "true" / "false" are the Gecko result; "error: ..." means the runtime
    /// event round-trip itself failed.
    public static func engineSupportProbe() async -> String {
        do {
            let response = try await GeckoEventDispatcherWrapper.runtimeInstance.query(
                type: "GeckoView:Translations:IsTranslationEngineSupported"
            )
            if let value = PayloadValue.bool(response) {
                return value ? "true" : "false"
            }
            return "raw:\(String(describing: response))"
        } catch {
            return "error:\(error.localizedDescription)"
        }
    }
    
    /// Queries a boolean pref through GeckoView:Preferences:GetPref.
    public static func boolPrefProbe(_ name: String) async -> String {
        do {
            let response = try await GeckoEventDispatcherWrapper.runtimeInstance.query(
                type: "GeckoView:Preferences:GetPref",
                message: ["prefs": [name]]
            )
            guard let payload = response as? [String: Any],
                  let rawPrefs = payload["prefs"] as? [Any],
                  let rawFirst = rawPrefs.first as? [String: Any] else {
                return "raw:\(String(describing: response))"
            }
            let first = rawFirst
            let defaultValue = first["defaultValue"]
            let userValue = first["userValue"]
            let defaultText: String
            if let boolValue = PayloadValue.bool(defaultValue) {
                defaultText = boolValue ? "true" : "false"
            } else {
                defaultText = "nil"
            }
            let userText: String
            if let boolValue = PayloadValue.bool(userValue) {
                userText = boolValue ? "true" : "false"
            } else {
                userText = "nil"
            }
            return "default=\(defaultText), user=\(userText)"
        } catch {
            return "error:\(error.localizedDescription)"
        }
    }
}
