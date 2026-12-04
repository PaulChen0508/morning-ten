import Foundation
import PDFKit

struct PageEvidence: Sendable {
    let headline: String
    let publishedAt: Date?
    let description: String?
    let body: String
}

enum DocumentEvidence {
    static func headline(_ data: Data, mime: String, expected: String) -> String? {
        inspect(data, mime: mime, expected: expected)?.headline
    }

    /// Reads the page, rejects error and challenge pages, and confirms the page carries the expected headline.
    static func inspect(_ data: Data, mime: String, expected: String, now: Date = Date()) -> PageEvidence? {
        let title: String
        let body: String
        var html: String?
        if mime.contains("pdf"), data.starts(with: Data("%PDF-".utf8)), let pdf = PDFDocument(data: data) {
            body = (0..<min(pdf.pageCount, 3)).compactMap { pdf.page(at: $0)?.string }.joined(separator: " ")
            title = String(body.prefix(900))
        } else {
            guard mime.contains("html"), let full = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
            // Very large pages are mostly scripts; the article text and metadata sit in the first part.
            let page = full.count > 1_500_000 ? String(full.prefix(1_500_000)) : full
            let lowered = String(page.prefix(400_000)).lowercased()
            guard lowered.contains("<html") || lowered.contains("<article") else { return nil }
            html = page
            func element(_ tag: String) -> String? {
                guard let range = page.range(of: "(?is)<" + tag + "\\b[^>]*>(.*?)</" + tag + ">", options: .regularExpression) else { return nil }
                return NewsText.clean(String(page[range]))
            }
            let pageTitle = element("title") ?? ""
            let heading = element("h1") ?? pageTitle
            let errorText = (pageTitle + " " + heading).lowercased()
            guard !["access denied", "just a moment", "page not found", "404 not found", "verify you are human", "attention required", "sign in", "log in", "service unavailable", "robot check", "页面不存在", "访问受限"].contains(where: errorText.contains) else { return nil }
            let headingRegex = try? NSRegularExpression(pattern: "(?is)<h1\\b[^>]*>(.*?)</h1>")
            let whole = page as NSString
            let headings = headingRegex?.matches(in: page, range: NSRange(location: 0, length: whole.length)).map { NewsText.clean(whole.substring(with: $0.range)) } ?? []
            let socialTitle = meta(page, keys: ["og:title", "twitter:title"]) ?? ""
            title = ([pageTitle, socialTitle] + headings).filter { !$0.isEmpty }.joined(separator: " · ")
            let stripped = page.replacingOccurrences(of: "(?is)<(script|style|nav|footer|header)\\b[^>]*>.*?</\\1>", with: " ", options: .regularExpression)
            body = NewsText.clean(stripped)
        }
        guard body.count >= 150, !title.isEmpty else { return nil }
        let stop: Set<String> = ["the", "and", "for", "with", "from", "that", "this", "into", "are", "was", "its", "has", "have", "new", "news", "press", "release", "says", "announces"]
        let words = Set(expected.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count > 2 && !stop.contains($0) })
        guard !words.isEmpty else { return nil }
        let normalizedTitle = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        let matches = words.filter { KeywordMatch.word(normalizedTitle, $0) }.count
        guard matches >= min(2, words.count), Double(matches) / Double(words.count) >= 0.45 else { return nil }
        let bodyMatches = words.filter { KeywordMatch.word(body, $0) }.count
        guard bodyMatches >= min(2, words.count) else { return nil }
        let date = html.flatMap { publishedDate($0, now: now) }
        let description = html.flatMap { meta($0, keys: ["description", "og:description", "twitter:description"]) }
        return PageEvidence(headline: String(title.prefix(400)), publishedAt: date, description: description.map { String($0.prefix(600)) }, body: body)
    }

    /// The publication date a page declares in its metadata, structured data or <time> element.
    static func publishedDate(_ html: String, now: Date = Date()) -> Date? {
        var candidates: [String] = []
        if let value = meta(html, keys: ["article:published_time", "og:article:published_time", "datePublished", "pubdate", "publishdate", "publish-date", "parsely-pub-date",
                                         "sailthru.date", "dc.date.issued", "DC.date.issued", "dc.date", "DC.date", "citation_publication_date", "citation_date", "date"]) {
            candidates.append(value)
        }
        let scope = html.count > 1_500_000 ? String(html.prefix(1_500_000)) : html
        if let value = WebSearch.firstMatch(scope, "(?i)\"datePublished\"\\s*:\\s*\"([^\"]{6,40})\"")?.last { candidates.append(value) }
        if let value = WebSearch.firstMatch(scope, "(?i)<time\\b[^>]{0,500}\\bdatetime\\s*=\\s*[\"']([^\"']{6,40})[\"']")?.last { candidates.append(value) }
        for text in candidates {
            if let date = parseDate(text), date <= now.addingTimeInterval(86400), date > Date(timeIntervalSince1970: 946_684_800) { return date }
        }
        return nil
    }

    static func parseDate(_ value: String) -> Date? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        for format in ["yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mmZ", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd",
                       "yyyy/MM/dd", "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "MMMM d, yyyy", "MMM d, yyyy"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// The <head> part of a page, where metadata lives. Searching only this part keeps big pages fast.
    static func headSection(_ html: String) -> String {
        let limit = String(html.prefix(600_000))
        if let range = limit.range(of: "</head>", options: .caseInsensitive) { return String(limit[..<range.upperBound]) }
        return String(limit.prefix(300_000))
    }

    /// The content of the first <meta> tag whose name, property or itemprop equals one of the keys.
    static func meta(_ html: String, keys: [String]) -> String? {
        let head = headSection(html)
        guard let tagRegex = try? NSRegularExpression(pattern: "(?i)<meta\\b[^>]{0,2000}>"),
              let attributeRegex = try? NSRegularExpression(pattern: "([A-Za-z_:.-]+)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')") else { return nil }
        let ns = head as NSString
        var tags: [(names: Set<String>, content: String)] = []
        for match in tagRegex.matches(in: head, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: match.range)
            let tagNS = tag as NSString
            var names: Set<String> = []
            var content: String?
            for attribute in attributeRegex.matches(in: tag, range: NSRange(location: 0, length: tagNS.length)) {
                let name = tagNS.substring(with: attribute.range(at: 1)).lowercased()
                let valueRange = attribute.range(at: 2).location != NSNotFound ? attribute.range(at: 2) : attribute.range(at: 3)
                guard valueRange.location != NSNotFound else { continue }
                let value = tagNS.substring(with: valueRange)
                if ["property", "name", "itemprop"].contains(name) { names.insert(value.lowercased()) }
                if name == "content" { content = value }
            }
            if let content, !names.isEmpty { tags.append((names, content)) }
        }
        for key in keys.map({ $0.lowercased() }) {
            if let tag = tags.first(where: { $0.names.contains(key) }) {
                let value = NewsText.clean(tag.content)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }
}

actor LinkVerifier {
    struct Entry: Codable { let checkedAt: Date; let article: Article? }
    private var entries: [String: Entry] = [:]
    private let http: NewsHTTP
    private let cacheURL: URL?

    init(http: NewsHTTP, cacheURL: URL? = nil) {
        self.http = http
        self.cacheURL = cacheURL
        if let cacheURL, let data = try? Data(contentsOf: cacheURL), let saved = try? JSONDecoder().decode([String: Entry].self, from: data) { entries = saved }
    }

    /// Opens the article itself. It must stay on the publisher's own site, carry the headline, mention the
    /// topic's search terms (for web results) and, when the search gave no date, declare one on the page.
    func checked(_ article: Article, terms: [String] = [], overrides: [String: SourceTier] = [:], force: Bool = false) async -> Article? {
        guard ResearchPolicy.permits(article), let url = SafeURL.article(article.url), let host = url.host else { return nil }
        let key = article.url + "|" + article.title + "|" + terms.joined(separator: ",")
        if !force, let entry = entries[key], Date().timeIntervalSince(entry.checkedAt) < (entry.article == nil ? 60 : 300) {
            guard var cached = entry.article else { return nil }
            cached.category = article.category
            return cached
        }
        var verified: Article?
        if let document = await http.document(url), let finalHost = document.url.host,
           SourceAuthority.domain(of: finalHost) == SourceAuthority.domain(of: host), ResearchPolicy.isSpecific(document.url),
           let evidence = await Self.analyze(document, expected: article.title) {
            verified = Self.accept(article, evidence: evidence, finalURL: document.url, terms: terms, overrides: overrides)
        }
        entries[key] = Entry(checkedAt: Date(), article: verified)
        return verified
    }

    /// Reading a page is CPU work; doing it off the actor lets several pages be checked at once.
    static func analyze(_ document: NewsHTTP.Document, expected: String) async -> PageEvidence? {
        let data = document.data
        let mime = document.mime
        return await Task.detached(priority: .utility) { DocumentEvidence.inspect(data, mime: mime, expected: expected) }.value
    }

    static func accept(_ article: Article, evidence: PageEvidence, finalURL: URL, terms: [String], overrides: [String: SourceTier]) -> Article? {
        if !terms.isEmpty, !KeywordMatch.any(terms, in: evidence.headline + " " + evidence.body) { return nil }
        var value = article
        if article.dateFromPage == true {
            guard let date = evidence.publishedAt else { return nil }
            value.publishedAt = date
            value.dateFromPage = nil
        } else if article.foundBy != nil, let date = evidence.publishedAt {
            // A web index records when it saw the story; the page's own date is more accurate.
            value.publishedAt = date
        }
        if value.summary.isEmpty, let description = evidence.description { value.summary = description }
        if article.foundBy != nil, article.tier != SourceTier.primary.rawValue || article.official == false, let host = finalURL.host {
            // Re-classify by the host the article is actually served from.
            let verdict = SourceAuthority.verdict(for: host, overrides: overrides)
            value.tier = verdict.tier.rawValue
            value.source = verdict.publisher
            value.official = verdict.tier == .primary
        }
        value.url = finalURL.absoluteString
        value.verifiedAt = Date()
        value.evidenceTitle = evidence.headline
        return value
    }

    func save() {
        guard let cacheURL else { return }
        entries = entries.filter { Date().timeIntervalSince($0.value.checkedAt) < 86400 }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cacheURL.path)
    }
}
