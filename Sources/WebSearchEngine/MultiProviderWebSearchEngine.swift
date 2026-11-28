import Foundation
import AppCore
import SecurityManager

public struct GroundedSearchPackage: Sendable {
    public let sanitizedQuery: String
    public let citations: [WebCitation]
    public let promptContextBlock: String
    public let skippedProtectedCount: Int

    public init(
        sanitizedQuery: String,
        citations: [WebCitation],
        promptContextBlock: String,
        skippedProtectedCount: Int
    ) {
        self.sanitizedQuery = sanitizedQuery
        self.citations = citations
        self.promptContextBlock = promptContextBlock
        self.skippedProtectedCount = skippedProtectedCount
    }
}

// MARK: - Privacy Firewall & Autonomous Search Classifier (Section 7 & 14)

public enum SearchIntelligence {

    /// Determines whether the user's message requires live internet knowledge when Autonomous Search is enabled.
    public static func requiresWebSearch(prompt: String, mode: WorkMode) -> Bool {
        if mode == .webSearch { return true }

        let lower = prompt.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard lower.count >= 6 else { return false }

        // Pure local coding / creative / math tasks shouldn't hit the network unless explicitly asking for docs/latest
        if lower.hasPrefix("переведи:") || lower.hasPrefix("исправь орфографию") {
            return false
        }

        let freshnessKeywords = [
            "сейчас", "сегодня", "вчера", "недавно", "последние новости", "свежие новости",
            "актуальн", "в 2025", "в 2026", "в 2027", "2026 год", "лучшие ai", "лучшие ии",
            "курс доллар", "курс тенге", "курс рубл", "погода", "цена ", "сколько стоит сейчас",
            "когда выйдет", "вышла ли", "новый релиз", "последняя версия", "обновление ",
            "найди в интернете", "поищи в сети", "загугли", "новости о ", "кто выиграл",
            "қазір", "бүгін", "соңғы жаңалықтар", "бағамы", "ауа райы",
            "latest ", "current ", "today", "news about", "recent ", "who won", "release date",
            "best ai models", "state of the art", "documentation for"
        ]

        return freshnessKeywords.contains(where: { lower.contains($0) })
    }

    /// Distills ONLY the minimal topical search keywords from the current prompt — NEVER includes chat history or personal context!
    public static func distillPrivacySafeQuery(from userPrompt: String) -> String {
        let firstParagraph = userPrompt
            .components(separatedBy: "\n```")
            .first ?? userPrompt

        var cleaned = firstParagraph
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let conversationalPrefixes = [
            "найди в интернете ", "поищи в интернете ", "поищи пожалуйста ", "скажи пожалуйста ",
            "подскажи пожалуйста ", "привет, ", "привет! ", "здравствуй, ", "расскажи подробно ",
            "можешь найти ", "какие сейчас ", "please search for ", "can you find "
        ]
        for prefix in conversationalPrefixes {
            if cleaned.lowercased().hasPrefix(prefix) {
                cleaned = String(cleaned.dropFirst(prefix.count))
            }
        }

        let words = cleaned
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "?!.,:;\"'()[]{}")) }
            .filter { !$0.isEmpty }

        // Cap at 11 search terms so external search engines only see a concise topical query
        let capped = words.prefix(11).joined(separator: " ")
        return String(capped.prefix(120))
    }
}

// MARK: - Provider 1: DuckDuckGo Search (Zero API Key)

public struct DuckDuckGoSearchProvider: SearchProviderProtocol {
    public let providerName = "DuckDuckGo"
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func search(query: String, maxResults: Int, language: AppLanguage) async throws -> [WebSearchResultItem] {
        guard var comps = URLComponents(string: "https://html.duckduckgo.com/html/") else {
            return []
        }
        let region: String = {
            switch language {
            case .russian: return "ru-ru"
            case .kazakh: return "kz-kk"
            case .english: return "us-en"
            }
        }()
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "kl", value: region)
        ]
        guard let url = comps.url else { return [] }
        try NetworkSecurityAuditor.shared.validateOutgoingURL(url, purpose: .webSearch)

        var request = URLRequest(url: url, timeoutInterval: 8.0)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode
        NetworkSecurityAuditor.shared.recordCompletedRequest(
            purpose: .webSearch,
            url: url,
            sanitizedSummary: "DuckDuckGo запрос (\(query.prefix(48)))",
            statusCode: statusCode,
            bytes: Int64(data.count)
        )
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 202 || http.statusCode == 403 || http.statusCode == 429 {
                throw NovaSeekError.accessProtectedOrCaptcha(url)
            }
        }
        guard let html = String(data: data, encoding: .utf8) else { return [] }
        if WebPageSafetyInspector.containsAntiBotChallenge(html: html) {
            throw NovaSeekError.accessProtectedOrCaptcha(url)
        }

        let parsed = parseDuckDuckGoHTML(html, maxResults: maxResults)
        if !parsed.isEmpty {
            return parsed
        }

        // Fallback to DuckDuckGo Instant Answer JSON API
        return try await fetchInstantAnswerFallback(query: query, maxResults: maxResults)
    }

    private func parseDuckDuckGoHTML(_ html: String, maxResults: Int) -> [WebSearchResultItem] {
        var items: [WebSearchResultItem] = []
        let blocks = html.components(separatedBy: "result__body")
        for block in blocks.dropFirst() {
            guard items.count < maxResults else { break }
            guard let hrefRange = block.range(of: "result__a\" href=\"")
                    ?? block.range(of: "href=\"") else { continue }
            let afterHref = block[hrefRange.upperBound...]
            guard let quoteEnd = afterHref.firstIndex(of: "\"") else { continue }
            let rawLink = String(afterHref[..<quoteEnd])
            guard let resolvedURL = unwrapDuckDuckGoRedirect(rawLink) else { continue }

            // Extract title text inside <a ...>...</a>
            var title = resolvedURL.host ?? "Источник"
            if let tagClose = afterHref[quoteEnd...].firstIndex(of: ">"),
               let endAnchor = afterHref[tagClose...].range(of: "</a>") {
                let rawTitle = String(afterHref[afterHref.index(after: tagClose)..<endAnchor.lowerBound])
                let cleanedTitle = HTMLTextCleaner.stripTagsAndDecode(rawTitle)
                if !cleanedTitle.isEmpty { title = cleanedTitle }
            }

            // Extract snippet
            var snippet = ""
            if let snipStart = block.range(of: "result__snippet") {
                let afterSnip = block[snipStart.upperBound...]
                if let gt = afterSnip.firstIndex(of: ">"),
                   let endTag = afterSnip[gt...].range(of: "</a>") ?? afterSnip[gt...].range(of: "</div>") {
                    let rawSnip = String(afterSnip[afterSnip.index(after: gt)..<endTag.lowerBound])
                    snippet = HTMLTextCleaner.stripTagsAndDecode(rawSnip)
                }
            }

            items.append(WebSearchResultItem(
                title: title,
                url: resolvedURL,
                domain: resolvedURL.host ?? "",
                snippet: snippet,
                providerName: providerName
            ))
        }
        return items
    }

    private func unwrapDuckDuckGoRedirect(_ rawHref: String) -> URL? {
        let decodedHref = rawHref.replacingOccurrences(of: "&amp;", with: "&")
        let normalized = decodedHref.hasPrefix("//") ? "https:" + decodedHref : decodedHref
        // Convert any http:// target links to https:// or skip insecure links (Section 20 Network Security)
        if let comps = URLComponents(string: normalized),
           let uddg = comps.queryItems?.first(where: { $0.name == "uddg" })?.value,
           var targetComps = URLComponents(string: uddg) {
            if targetComps.scheme?.lowercased() == "http" {
                targetComps.scheme = "https"
            }
            if targetComps.scheme?.lowercased() == "https", let target = targetComps.url {
                return target
            }
        }
        if var directComps = URLComponents(string: normalized),
           !(directComps.host?.contains("duckduckgo.com") ?? false) {
            if directComps.scheme?.lowercased() == "http" {
                directComps.scheme = "https"
            }
            if directComps.scheme?.lowercased() == "https", let direct = directComps.url {
                return direct
            }
        }
        return nil
    }

    private func fetchInstantAnswerFallback(query: String, maxResults: Int) async throws -> [WebSearchResultItem] {
        guard var comps = URLComponents(string: "https://api.duckduckgo.com/") else { return [] }
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "no_html", value: "1"),
            URLQueryItem(name: "skip_disambig", value: "1")
        ]
        guard let url = comps.url else { return [] }
        let (data, _) = try await session.data(from: url)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }

        var results: [WebSearchResultItem] = []
        if let abstractText = json["AbstractText"] as? String,
           !abstractText.isEmpty,
           let abstractURLStr = json["AbstractURL"] as? String,
           let abstractURL = URL(string: abstractURLStr) {
            let heading = (json["Heading"] as? String) ?? (abstractURL.host ?? "Источник")
            results.append(WebSearchResultItem(
                title: heading,
                url: abstractURL,
                domain: abstractURL.host ?? "",
                snippet: abstractText,
                providerName: "DuckDuckGo Instant"
            ))
        }

        if let related = json["RelatedTopics"] as? [[String: Any]] {
            for topic in related where results.count < maxResults {
                if let text = topic["Text"] as? String,
                   let firstURLStr = topic["FirstURL"] as? String,
                   let firstURL = URL(string: firstURLStr) {
                    results.append(WebSearchResultItem(
                        title: String(text.prefix(70)),
                        url: firstURL,
                        domain: firstURL.host ?? "",
                        snippet: text,
                        providerName: "DuckDuckGo Instant"
                    ))
                }
            }
        }
        return results
    }
}

// MARK: - Provider 2: Wikipedia Public MediaWiki API (RU / KK / EN)

public struct WikipediaSearchProvider: SearchProviderProtocol {
    public let providerName = "Wikipedia API"
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func search(query: String, maxResults: Int, language: AppLanguage) async throws -> [WebSearchResultItem] {
        let langCode = detectQueryWikiLanguage(query: query, fallback: language)
        guard var comps = URLComponents(string: "https://\(langCode).wikipedia.org/w/api.php") else { return [] }
        comps.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "list", value: "search"),
            URLQueryItem(name: "srsearch", value: query),
            URLQueryItem(name: "srlimit", value: String(min(maxResults, 5))),
            URLQueryItem(name: "utf8", value: "1"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = comps.url else { return [] }
        try NetworkSecurityAuditor.shared.validateOutgoingURL(url, purpose: .webSearch)

        var req = URLRequest(url: url, timeoutInterval: 7.0)
        req.setValue("NovaSeek-iOS/1.0 (Local Personal Assistant)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: req)
        NetworkSecurityAuditor.shared.recordCompletedRequest(
            purpose: .webSearch,
            url: url,
            sanitizedSummary: "Wikipedia API (\(query.prefix(40)))",
            statusCode: (response as? HTTPURLResponse)?.statusCode,
            bytes: Int64(data.count)
        )
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryObj = root["query"] as? [String: Any],
              let searchArr = queryObj["search"] as? [[String: Any]] else { return [] }

        var output: [WebSearchResultItem] = []
        for entry in searchArr {
            guard let title = entry["title"] as? String else { continue }
            let rawSnippet = (entry["snippet"] as? String) ?? ""
            let cleanSnippet = HTMLTextCleaner.stripTagsAndDecode(rawSnippet)
            let encodedTitle = title.replacingOccurrences(of: " ", with: "_")
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
            if let articleURL = URL(string: "https://\(langCode).wikipedia.org/wiki/\(encodedTitle)") {
                output.append(WebSearchResultItem(
                    title: "\(title) — Wikipedia",
                    url: articleURL,
                    domain: "\(langCode).wikipedia.org",
                    snippet: cleanSnippet,
                    providerName: providerName
                ))
            }
        }
        return output
    }

    private func detectQueryWikiLanguage(query: String, fallback: AppLanguage) -> String {
        let kazakhSpecific = CharacterSet(charactersIn: "әіңғүұқөһӘІҢҒҮҰҚӨҺ")
        if query.rangeOfCharacter(from: kazakhSpecific) != nil { return "kk" }
        let cyrillic = CharacterSet(charactersIn: "абвгдеёжзийклмнопрстуфхцчшщъыьэюяАБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ")
        if query.rangeOfCharacter(from: cyrillic) != nil { return "ru" }
        return "en"
    }
}

// MARK: - Provider 3: Hacker News Algolia & ArXiv Public APIs (Tech, AI, Games, Science)

public struct TechAndScienceSearchProvider: SearchProviderProtocol {
    public let providerName = "HN Algolia / ArXiv"
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func search(query: String, maxResults: Int, language: AppLanguage) async throws -> [WebSearchResultItem] {
        guard var comps = URLComponents(string: "https://hn.algolia.com/api/v1/search") else { return [] }
        comps.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "tags", value: "story"),
            URLQueryItem(name: "hitsPerPage", value: String(min(maxResults, 5)))
        ]
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 6.5)
        req.setValue("NovaSeek-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: req)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hits = root["hits"] as? [[String: Any]] else { return [] }

        var items: [WebSearchResultItem] = []
        for hit in hits {
            guard let title = hit["title"] as? String, !title.isEmpty else { continue }
            let urlStr = (hit["url"] as? String) ?? "https://news.ycombinator.com/item?id=\(hit["objectID"] ?? "")"
            guard let targetURL = URL(string: urlStr) else { continue }
            let points = (hit["points"] as? Int) ?? 0
            let createdAt = (hit["created_at"] as? String) ?? ""
            items.append(WebSearchResultItem(
                title: title,
                url: targetURL,
                domain: targetURL.host ?? "news.ycombinator.com",
                snippet: "Опубликовано: \(createdAt.prefix(10)) • Рейтинг обсуждения: \(points)",
                providerName: "Hacker News"
            ))
        }
        return items
    }
}

// MARK: - Ethical Anti-Bot / CAPTCHA Inspector & HTML Content Reader

public enum WebPageSafetyInspector {
    /// Strictly respects CAPTCHAs, Cloudflare challenges, and auth gates — NEVER attempts to bypass them!
    public static func containsAntiBotChallenge(html: String) -> Bool {
        let sample = html.prefix(12_000).lowercased()
        let challengeMarkers = [
            "cf-chl-bypass",
            "challenges.cloudflare.com/turnstile",
            "just a moment...</title>",
            "verify you are human",
            "g-recaptcha",
            "hcaptcha.com/1/api.js",
            "enable javascript and cookies to continue"
        ]
        return challengeMarkers.contains(where: { sample.contains($0) })
    }
}

public enum HTMLTextCleaner {
    public static func stripTagsAndDecode(_ htmlFragment: String) -> String {
        var cleaned = htmlFragment
        // Remove script, style, nav, svg, noscript blocks
        let removableBlocks = ["script", "style", "noscript", "svg", "nav", "footer", "header", "aside"]
        for tag in removableBlocks {
            cleaned = removeTagBlock(cleaned, tag: tag)
        }

        cleaned = cleaned
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</p>", with: "\n\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</li>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "</h1", with: "\n</h1", options: .caseInsensitive)
            .replacingOccurrences(of: "</h2", with: "\n</h2", options: .caseInsensitive)
            .replacingOccurrences(of: "</h3", with: "\n</h3", options: .caseInsensitive)

        var out = String()
        out.reserveCapacity(cleaned.count / 2)
        var inTag = false
        for ch in cleaned {
            if ch == "<" {
                inTag = true
            } else if ch == ">" {
                inTag = false
            } else if !inTag {
                out.append(ch)
            }
        }

        let decoded = out
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&mdash;", with: "—")
            .replacingOccurrences(of: "&ndash;", with: "–")

        let lines = decoded
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        return lines.joined(separator: "\n")
    }

    private static func removeTagBlock(_ input: String, tag: String) -> String {
        var text = input
        let openPattern = "<\(tag)"
        let closePattern = "</\(tag)>"
        var safetyCounter = 0
        while safetyCounter < 80,
              let start = text.range(of: openPattern, options: .caseInsensitive),
              let end = text.range(of: closePattern, options: .caseInsensitive, range: start.lowerBound..<text.endIndex) {
            text.removeSubrange(start.lowerBound..<end.upperBound)
            safetyCounter += 1
        }
        return text
    }
}

// MARK: - Multi-Provider Web Search & Grounding Engine (Section 7)

public final class MultiProviderWebSearchEngine: Sendable {
    private let providers: [SearchProviderProtocol]
    private let session: URLSession
    private let tlsDelegate: StrictTLSSessionDelegate

    public init(providers: [SearchProviderProtocol]? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 7.5
        config.timeoutIntervalForResource = 12.0
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        let delegate = StrictTLSSessionDelegate()
        self.tlsDelegate = delegate
        // Ephemeral session with strict X.509 TLS verification and zero persistent cookies!
        let ephemeralSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        self.session = ephemeralSession
        self.providers = providers ?? [
            DuckDuckGoSearchProvider(session: ephemeralSession),
            WikipediaSearchProvider(session: ephemeralSession),
            TechAndScienceSearchProvider(session: ephemeralSession)
        ]
    }

    public func searchAndReadSources(
        forUserPrompt userPrompt: String,
        language: AppLanguage,
        maxSources: Int = 5,
        onReadingSources: (@Sendable (Int) -> Void)? = nil
    ) async throws -> GroundedSearchPackage {
        let safeQuery = SearchIntelligence.distillPrivacySafeQuery(from: userPrompt)
        guard !safeQuery.isEmpty else {
            throw NovaSeekError.searchUnavailable("Пустой поисковый запрос.")
        }

        var collectedResults: [WebSearchResultItem] = []
        var seenURLs = Set<String>()

        // Query primary provider first, with automatic multi-provider enrichment & failover
        for provider in providers {
            if collectedResults.count >= maxSources { break }
            do {
                let items = try await provider.search(query: safeQuery, maxResults: maxSources, language: language)
                for item in items {
                    let canonical = item.url.absoluteString.lowercased()
                    if seenURLs.insert(canonical).inserted {
                        collectedResults.append(item)
                    }
                    if collectedResults.count >= maxSources { break }
                }
            } catch {
                // Fail over seamlessly to next provider
                continue
            }
        }

        guard !collectedResults.isEmpty else {
            throw NovaSeekError.searchUnavailable("Поисковые источники не вернули результатов или отсутствует подключение к сети.")
        }

        let topItems = Array(collectedResults.prefix(maxSources))
        onReadingSources?(topItems.count)

        // Fetch readable page excerpts in parallel for top 3 sources while strictly respecting anti-bot/auth rules
        let pageReadLimit = min(3, topItems.count)
        var excerptsByIndex: [Int: String] = [:]
        var skippedProtected = 0

        await withTaskGroup(of: (Int, String?, Bool).self) { group in
            for idx in 0..<pageReadLimit {
                let url = topItems[idx].url
                group.addTask { [session] in
                    await Self.fetchCleanExcerpt(url: url, query: safeQuery, session: session, index: idx)
                }
            }
            for await (idx, excerpt, wasProtected) in group {
                if wasProtected {
                    skippedProtected += 1
                }
                if let excerpt, !excerpt.isEmpty {
                    excerptsByIndex[idx] = excerpt
                }
            }
        }

        var citations: [WebCitation] = []
        var contextBlocks: [String] = []
        let dateFormatter = ISO8601DateFormatter()
        let todayStr = String(dateFormatter.string(from: Date()).prefix(10))

        for (i, item) in topItems.enumerated() {
            let citationIndex = i + 1
            let excerpt = excerptsByIndex[i]
            citations.append(WebCitation(
                index: citationIndex,
                title: item.title,
                url: item.url,
                domain: item.domain,
                snippet: item.snippet,
                extractedExcerpt: excerpt
            ))

            let bodyText = excerpt ?? item.snippet
            contextBlocks.append("""
            [\(citationIndex)] Заголовок: \(item.title)
            URL: \(item.url.absoluteString)
            Краткое описание: \(item.snippet)
            Извлечённый фрагмент: \(bodyText)
            """)
        }

        let promptBlock = """
        АКТУАЛЬНЫЕ ДАННЫЕ ИЗ ИНТЕРНЕТА (Дата поиска: \(todayStr), Запрос: «\(safeQuery)»):
        Используй приведённые ниже проверенные источники для ответа. Обязательно ставь ссылки на источники в квадратных скобках, например [1] или [1, 2], рядом с фактами. Если источники противоречат друг другу, укажи это.

        \(contextBlocks.joined(separator: "\n\n"))
        """

        return GroundedSearchPackage(
            sanitizedQuery: safeQuery,
            citations: citations,
            promptContextBlock: promptBlock,
            skippedProtectedCount: skippedProtected
        )
    }

    private static func fetchCleanExcerpt(
        url: URL,
        query: String,
        session: URLSession,
        index: Int
    ) async -> (Int, String?, Bool) {
        do {
            try NetworkSecurityAuditor.shared.validateOutgoingURL(url, purpose: .webPageRead)
        } catch {
            return (index, nil, true)
        }

        var req = URLRequest(url: url, timeoutInterval: 5.5)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,text/plain", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode
            NetworkSecurityAuditor.shared.recordCompletedRequest(
                purpose: .webPageRead,
                url: url,
                sanitizedSummary: "Чтение источника \(url.host ?? "")",
                statusCode: code,
                bytes: Int64(data.count)
            )
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 429 || http.statusCode >= 500 {
                    return (index, nil, true)
                }
            }
            // Limit parsed HTML bytes to 250 KB to keep iPhone RAM usage tiny
            let cappedData = data.prefix(256 * 1024)
            guard let html = String(data: cappedData, encoding: .utf8) ?? String(data: cappedData, encoding: .isoLatin1) else {
                return (index, nil, false)
            }
            if WebPageSafetyInspector.containsAntiBotChallenge(html: html) {
                return (index, nil, true)
            }

            let cleaned = HTMLTextCleaner.stripTagsAndDecode(html)
            guard cleaned.count > 80 else { return (index, nil, false) }

            // Rank paragraphs by relevance to query
            let queryTerms = Set(query.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 3 })
            let paragraphs = cleaned.components(separatedBy: "\n").filter { $0.count >= 45 }
            guard !paragraphs.isEmpty else {
                return (index, String(cleaned.prefix(900)), false)
            }

            let scored = paragraphs.enumerated().map { (idx, p) -> (Int, String, Int) in
                let lower = p.lowercased()
                let hits = queryTerms.reduce(0) { $0 + (lower.contains($1) ? 1 : 0) }
                return (idx, p, hits * 3 + (idx < 3 ? 1 : 0))
            }.sorted { $0.2 > $1.2 }

            let chosen = scored.prefix(4).sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " ")
            return (index, String(chosen.prefix(1100)), false)
        } catch {
            return (index, nil, false)
        }
    }
}
