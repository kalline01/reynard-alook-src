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
}
