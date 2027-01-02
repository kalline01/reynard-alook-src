//
//  SearchEngines.swift
//  Reynard
//
//  Created by Minh Ton on 18/6/26.
//

import Foundation

enum SearchEngine: String, CaseIterable {
    case baidu
    case sogou
    case so360
    case toutiao
    case custom
    
    var displayName: String {
        switch self {
        case .baidu:
            return NSLocalizedString("Baidu", comment: "")
        case .sogou:
            return NSLocalizedString("Sogou", comment: "")
        case .so360:
            return NSLocalizedString("360 Search", comment: "")
        case .toutiao:
            return NSLocalizedString("Toutiao Search", comment: "")
        case .custom:
            return NSLocalizedString("Custom", comment: "")
        }
    }
    
    static func destination(for query: String) -> String {
        let escapedQuery = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return selectedQueryTemplate.replacingOccurrences(of: "%s", with: escapedQuery)
    }
    
    static func canSearch(using customQueryTemplate: String) -> Bool {
        let normalizedTemplate = customQueryTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedTemplate.contains("%s") else {
            return false
        }
        
        let exampleDestination = normalizedTemplate.replacingOccurrences(of: "%s", with: "reynard")
        return URLUtils.normalizedCustomURL(from: exampleDestination) != nil
    }
    
    private var queryTemplate: String? {
        switch self {
        case .baidu:
            return "https://www.baidu.com/s?wd=%s"
        case .sogou:
            return "https://www.sogou.com/web?query=%s"
        case .so360:
            return "https://www.so.com/s?q=%s"
        case .toutiao:
            return "https://so.toutiao.com/search?keyword=%s"
        case .custom:
            return nil
        }
    }
    
    private static var selectedQueryTemplate: String {
        switch Prefs.SearchSettings.searchEngine {
        case .custom:
            let customQueryTemplate = Prefs.SearchSettings.customSearchTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard canSearch(using: customQueryTemplate) else {
                return SearchEngine.baidu.queryTemplate!
            }
            
            let exampleDestination = customQueryTemplate.replacingOccurrences(of: "%s", with: "reynard")
            return URLUtils.isWebURL(exampleDestination) ? customQueryTemplate : "https://\(customQueryTemplate)"
        case let engine:
            return engine.queryTemplate ?? SearchEngine.baidu.queryTemplate!
        }
    }
}
