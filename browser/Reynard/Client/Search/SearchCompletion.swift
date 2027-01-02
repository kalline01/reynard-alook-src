//
//  SearchCompletion.swift
//  Reynard
//
//  Created by Minh Ton on 11/6/26.
//

import Foundation

final class SearchCompletion {
    enum Provider: String, CaseIterable {
        case baidu
        case sogou
        case so360
    }
    
    private static let cachedQueryCount = 100
    
    let provider: Provider
    private let urlSession: URLSession
    private var cachedCompletions = SearchResultCache<[String]>(countLimit: cachedQueryCount)
    
    init(provider: Provider = .baidu, urlSession: URLSession = .shared) {
        self.provider = provider
        self.urlSession = urlSession
    }
    
    func fetchCompletions(
        for query: String,
        completion: @escaping ([String]) -> Void
    ) -> URLSessionDataTask? {
        if let completions = cachedCompletions.value(for: query) {
            completion(completions)
            return nil
        }
        
        guard let url = provider.url(for: query) else {
            completion([])
            return nil
        }
        
        let task = urlSession.dataTask(with: url) { [weak self] data, response, error in
            if let error = error as NSError?,
               error.domain == NSURLErrorDomain,
               error.code == NSURLErrorCancelled {
                return
            }
            
            let completions = Self.parse(data: data, response: response)
            DispatchQueue.main.async {
                if let completions {
                    self?.cachedCompletions.insert(completions, for: query)
                }
                completion(completions ?? [])
            }
        }
        task.resume()
        return task
    }
    
    func clearCache() {
        cachedCompletions.removeAll()
    }
}

extension SearchCompletion.Provider {
    var name: String {
        switch self {
        case .baidu: return NSLocalizedString("Baidu", comment: "")
        case .sogou: return NSLocalizedString("Sogou", comment: "")
        case .so360: return NSLocalizedString("360 Search", comment: "")
        }
    }
}

private extension SearchCompletion.Provider {
    func url(for query: String) -> URL? {
        let endpoint: String
        let queryItems: [URLQueryItem]
        switch self {
        case .baidu:
            endpoint = "https://suggestion.baidu.com/su"
            queryItems = [
                URLQueryItem(name: "wd", value: query),
                URLQueryItem(name: "ie", value: "utf-8"),
                URLQueryItem(name: "cb", value: ""),
            ]
        case .sogou:
            endpoint = "https://www.sogou.com/suggnew/ajajjson"
            queryItems = [
                URLQueryItem(name: "key", value: query),
                URLQueryItem(name: "type", value: "web"),
                URLQueryItem(name: "encodein", value: "utf-8"),
                URLQueryItem(name: "encodeout", value: "utf-8"),
            ]
        case .so360:
            endpoint = "https://sug.so.360.cn/suggest"
            queryItems = [
                URLQueryItem(name: "word", value: query),
                URLQueryItem(name: "encodein", value: "utf-8"),
                URLQueryItem(name: "encodeout", value: "utf-8"),
            ]
        }
        
        var components = URLComponents(string: endpoint)
        components?.queryItems = queryItems
        return components?.url
    }
}

private extension SearchCompletion {
    static func parse(data: Data?, response: URLResponse?) -> [String]? {
        guard let data,
              let response = response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode) else {
            return nil
        }
        
        if let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            if let array = json as? [Any] {
                if array.count > 1, let suggestions = array[1] as? [Any] {
                    return cleaned(suggestions)
                }
                if let dict = array.first as? [String: Any], let suggestions = dict["s"] as? [Any] {
                    return cleaned(suggestions)
                }
            }
            if let dict = json as? [String: Any], let suggestions = dict["s"] as? [Any] {
                return cleaned(suggestions)
            }
        }
        
        // Baidu responds with a JSONP wrapper: window.baidu.sug({q:"…",s:[…]});
        if let text = decodedText(data: data, response: response),
           let markerRange = text.range(of: "\"s\":[") ?? text.range(of: "\"s\": [") {
            let remainder = text[markerRange.upperBound...]
            if let closing = remainder.firstIndex(of: "]") {
                let arrayJSON = "[\(remainder[..<closing])]"
                if let array = try? JSONSerialization.jsonObject(
                    with: Data(arrayJSON.utf8),
                    options: [.fragmentsAllowed]
                ) as? [Any] {
                    return cleaned(array)
                }
            }
        }
        
        return nil
    }
    
    static func decodedText(data: Data, response: URLResponse) -> String? {
        if let encodingName = response.textEncodingName,
           let encoding = String.Encoding.ianaCharacterSetName(encodingName),
           let text = String(data: data, encoding: encoding) {
            return text
        }
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        let gb18030 = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        return String(data: data, encoding: gb18030)
    }
    
    static func cleaned(_ values: [Any]) -> [String] {
        var seenSuggestions = Set<String>()
        return values.compactMap { value in
            guard let suggestion = value as? String else {
                return nil
            }
            
            let trimmed = suggestion.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenSuggestions.insert(trimmed).inserted else {
                return nil
            }
            
            return trimmed
        }
    }
}
