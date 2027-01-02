//
//  GeckoStorageController.swift
//  Reynard
//
//  Created by Minh Ton on 23/6/26.
//

import Foundation

public enum GeckoStorageClearFlags {
    public static let cookies: Int64 = 1 << 0
    public static let networkCache: Int64 = 1 << 1
    public static let imageCache: Int64 = 1 << 2
    public static let history: Int64 = 1 << 3
    public static let domStorages: Int64 = 1 << 4
    public static let authSessions: Int64 = 1 << 5
    public static let allCaches: Int64 = networkCache | imageCache
}

public struct GeckoCookieInfo {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let expiresMilliseconds: Int64
    public let secure: Bool
    public let httpOnly: Bool
    public let session: Bool
    public let sameSite: Int

    public init(
        name: String,
        value: String,
        domain: String,
        path: String,
        expiresMilliseconds: Int64,
        secure: Bool,
        httpOnly: Bool,
        session: Bool,
        sameSite: Int
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresMilliseconds = expiresMilliseconds
        self.secure = secure
        self.httpOnly = httpOnly
        self.session = session
        self.sameSite = sameSite
    }
}

public enum GeckoStorageController {
    public static func clearData(flags: Int64) async throws {
        _ = try await GeckoEventDispatcherWrapper.runtimeInstance.query(
            type: "GeckoView:ClearData",
            message: ["flags": flags]
        )
    }
    
    public static func cookies(for url: URL, privateBrowsingId: Bool) async throws -> [GeckoCookieInfo] {
        let response = try await GeckoEventDispatcherWrapper.runtimeInstance.query(
            type: "GeckoView:GetCookiesForURI",
            message: [
                "uri": url.absoluteString,
                "privateBrowsingId": privateBrowsingId,
            ]
        )
        guard let payload = response as? [String: Any],
              let rawCookies = payload["cookies"] as? [[String: Any]] else {
            return []
        }
        return rawCookies.compactMap { item in
            guard let name = PayloadValue.string(item["name"]) else {
                return nil
            }
            return GeckoCookieInfo(
                name: name,
                value: PayloadValue.string(item["value"]) ?? "",
                domain: PayloadValue.string(item["domain"]) ?? "",
                path: PayloadValue.string(item["path"]) ?? "/",
                expiresMilliseconds: PayloadValue.int64(item["expires"]) ?? 0,
                secure: PayloadValue.bool(item["secure"]) ?? false,
                httpOnly: PayloadValue.bool(item["httpOnly"]) ?? false,
                session: PayloadValue.bool(item["session"]) ?? true,
                sameSite: PayloadValue.int(item["sameSite"]) ?? 0
            )
        }
    }
    
    public static func clearData(forSite host: String, flags: Int64) async throws {
        _ = try await GeckoEventDispatcherWrapper.runtimeInstance.query(
            type: "GeckoView:ClearBaseDomainData",
            message: [
                "baseDomain": host,
                "flags": flags,
            ]
        )
    }
    
    public static func clearHistory(since startDate: Date?) async throws {
        if let startDate {
            _ = try await GeckoEventDispatcherWrapper.runtimeInstance.query(
                type: "GeckoView:ClearData",
                message: [
                    "flags": GeckoStorageClearFlags.history,
                    "from": prTime(from: startDate),
                    "to": prTime(from: Date()),
                ]
            )
            return
        }
        
        try await clearData(flags: GeckoStorageClearFlags.history)
    }
    
    public static func clearTranslationModelCache() async {
        _ = try? await GeckoEventDispatcherWrapper.runtimeInstance.query(
            type: "GeckoView:Translations:ManageModel",
            message: [
                "operation": "delete",
                "operationLevel": "cache",
            ]
        )
    }
    
    private static func prTime(from date: Date) -> Int64 {
        return Int64(date.timeIntervalSince1970 * 1_000_000)
    }
}
