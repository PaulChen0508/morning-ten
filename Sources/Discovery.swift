import Foundation

// MARK: - Source tiers

/// How authoritative a publisher is. Lower numbers are more authoritative.
enum SourceTier: Int, Codable, CaseIterable, Comparable, Identifiable, Sendable {
    case primary = 1, authoritative = 2, general = 3, other = 4

    var id: Int { rawValue }
    static func < (lhs: SourceTier, rhs: SourceTier) -> Bool { lhs.rawValue < rhs.rawValue }

    func name(_ language: AppLanguage) -> String {
        switch self {
        case .primary: return language.text("一档 · 一手来源", "Tier 1 · Primary")
        case .authoritative: return language.text("二档 · 权威媒体", "Tier 2 · Authoritative")
        case .general: return language.text("三档 · 一般媒体", "Tier 3 · General")
        case .other: return language.text("四档 · 其他", "Tier 4 · Other")
        }
    }

    func detail(_ language: AppLanguage) -> String {
        switch self {
        case .primary: return language.text("政府与监管机构原文、法院文件、国际组织、大学、期刊论文和公司官方发布。", "Government and regulator documents, court records, international organizations, universities, journals, and official company releases.")
        case .authoritative: return language.text("Reuters、AP、Bloomberg、NYT、WSJ、FT、BBC 等有严格编辑标准的通讯社和主流媒体，以及成熟的专业媒体。", "Wire services and major outlets with strict editorial standards, such as Reuters, AP, Bloomberg, NYT, WSJ, FT, and BBC, plus established trade publications.")
        case .general: return language.text("行业网站、地方或中小媒体、转载和聚合网站、新闻稿平台。", "Trade sites, regional or smaller outlets, syndication and aggregator sites, and press-release wires.")
        case .other: return language.text("无法识别的网站、个人博客、论坛、社交平台和百科。", "Unrecognized sites, personal blogs, forums, social platforms, and wikis.")
        }
    }

    func rangeName(_ language: AppLanguage) -> String {
        switch self {
        case .primary: return language.text("只看一档", "Tier 1 only")
        case .authoritative: return language.text("一至二档", "Tiers 1–2")
        case .general: return language.text("一至三档", "Tiers 1–3")
        case .other: return language.text("全部四档", "All four tiers")
        }
    }
}

struct SourceVerdict: Equatable, Sendable {
    let tier: SourceTier
    let publisher: String
    let domain: String
}

/// Classifies a publisher by the host its article is actually served from.
/// The rules are built in; the user can override any site in Settings.
enum SourceAuthority {
    /// The registrable part of a host, e.g. "www.bbc.co.uk" → "bbc.co.uk".
    static func domain(of host: String) -> String {
        var labels = host.lowercased().split(separator: ".").map(String.init)
        if labels.first == "www" { labels.removeFirst() }
        guard labels.count > 2 else { return labels.joined(separator: ".") }
        let tld = labels[labels.count - 1]
        let second = labels[labels.count - 2]
        let secondLevel: Set<String> = ["co", "com", "gov", "edu", "org", "ac", "net", "or", "ne", "go"]
        if tld.count == 2, secondLevel.contains(second) { return labels.suffix(3).joined(separator: ".") }
        return labels.suffix(2).joined(separator: ".")
    }

    static func normalizedHost(_ host: String) -> String {
        let lower = host.lowercased()
        return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
    }

    static func hostMatches(_ host: String, _ site: String) -> Bool {
        let value = normalizedHost(host)
        return value == site || value.hasSuffix("." + site)
    }

    /// Lines such as "thepienews.com = 2". Commas, colons and spaces also work as separators.
    static func overrides(_ text: String) -> [String: SourceTier] {
        var result: [String: SourceTier] = [:]
        for raw in text.components(separatedBy: CharacterSet(charactersIn: "\n;；")) {
            var line = raw.trimmingCharacters(in: .whitespaces).lowercased()
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            for prefix in ["https://", "http://"] { line = line.replacingOccurrences(of: prefix, with: "") }
            let parts = line.components(separatedBy: CharacterSet(charactersIn: "=:：,， \t")).filter { !$0.isEmpty }
            guard parts.count >= 2, let number = Int(parts[parts.count - 1]), let tier = SourceTier(rawValue: number) else { continue }
            var site = String(parts[0].split(separator: "/").first ?? "")
            site = normalizedHost(site)
            guard site.contains("."), site.count <= 253 else { continue }
            result[site] = tier
        }
        return result
    }

    static func verdict(for host: String, overrides: [String: SourceTier] = [:]) -> SourceVerdict {
        let value = normalizedHost(host)
        let registrable = domain(of: value)
        func named(_ site: String?, _ fallback: String? = nil) -> String {
            if let name = names[value] { return name }
            if let site, let name = names[site] { return name }
            return fallback ?? registrable
        }
        // The most specific user override wins.
        if let match = overrides.keys.filter({ hostMatches(value, $0) }).max(by: { $0.count < $1.count }), let tier = overrides[match] {
            return SourceVerdict(tier: tier, publisher: named(match), domain: registrable)
        }
        if let site = communitySites.first(where: { hostMatches(value, $0) }) {
            return SourceVerdict(tier: .other, publisher: named(site), domain: registrable)
        }
        if let site = primarySites.first(where: { hostMatches(value, $0) }) {
            return SourceVerdict(tier: .primary, publisher: named(site), domain: registrable)
        }
        if primarySuffixes.contains(where: { value.hasSuffix($0) }) {
            return SourceVerdict(tier: .primary, publisher: named(registrable), domain: registrable)
        }
        if let site = authoritativeSites.first(where: { hostMatches(value, $0) }) {
            return SourceVerdict(tier: .authoritative, publisher: named(site), domain: registrable)
        }
        if let site = generalSites.first(where: { hostMatches(value, $0) }) {
            return SourceVerdict(tier: .general, publisher: named(site), domain: registrable)
        }
        return SourceVerdict(tier: .other, publisher: named(registrable), domain: registrable)
    }

    /// Government, courts, international bodies and universities.
    static let primarySuffixes = [".gov", ".mil", ".gov.uk", ".gov.cn", ".gc.ca", ".gov.au", ".gov.sg", ".go.jp", ".go.kr", ".gov.hk", ".gov.tw", ".edu", ".edu.cn", ".ac.uk", ".ac.cn", ".int"]

    /// Official publishers outside those suffixes: international bodies, journals, preprint servers and company newsrooms.
    static let primarySites = [
        "europa.eu", "un.org", "imf.org", "worldbank.org", "oecd.org", "wto.org", "bis.org", "courtlistener.com",
        "nature.com", "science.org", "cell.com", "thelancet.com", "nejm.org", "pnas.org", "bmj.com", "jamanetwork.com", "plos.org", "ieee.org", "acm.org", "nber.org",
        "arxiv.org", "biorxiv.org", "medrxiv.org", "ssrn.com",
        "openai.com", "anthropic.com", "blog.google", "deepmind.google", "ai.google", "research.google", "about.google", "cloud.google.com",
        "apple.com", "microsoft.com", "nvidia.com", "ai.meta.com", "about.fb.com", "aboutamazon.com", "aws.amazon.com", "tesla.com", "spacex.com",
        "x.ai", "mistral.ai", "deepseek.com", "qwenlm.github.io", "alibabacloud.com", "ibm.com", "intel.com", "amd.com", "qualcomm.com", "news.samsung.com",
        "newsroom.spotify.com", "news.xbox.com", "blog.playstation.com", "mlb.com", "nba.com", "nfl.com"
    ]

    static let authoritativeSites = [
        "reuters.com", "apnews.com", "afp.com", "bloomberg.com", "wsj.com", "nytimes.com", "ft.com", "economist.com", "washingtonpost.com",
        "bbc.com", "bbc.co.uk", "npr.org", "pbs.org", "theguardian.com", "cnbc.com", "cnn.com", "foxnews.com", "msnbc.com", "nbcnews.com", "abcnews.go.com", "cbsnews.com",
        "latimes.com", "usatoday.com", "axios.com", "politico.com", "theatlantic.com", "newyorker.com", "time.com", "aljazeera.com", "dw.com", "france24.com",
        "nhk.or.jp", "nikkei.com", "scmp.com", "caixinglobal.com", "caixin.com", "straitstimes.com", "theglobeandmail.com", "cbc.ca", "abc.net.au", "japantimes.co.jp",
        "lemonde.fr", "spiegel.de", "xinhuanet.com", "news.cn",
        "insidehighered.com", "chronicle.com", "technologyreview.com", "arstechnica.com", "theverge.com", "wired.com", "techcrunch.com", "theinformation.com",
        "statnews.com", "scientificamerican.com", "newscientist.com", "barrons.com", "marketwatch.com"
    ]

    static let generalSites = [
        "msn.com", "yahoo.com", "aol.com", "forbes.com", "fortune.com", "businessinsider.com", "newsweek.com", "thehill.com", "huffpost.com", "vox.com", "semafor.com",
        "dailymail.co.uk", "nypost.com", "independent.co.uk", "telegraph.co.uk", "cnet.com", "engadget.com", "zdnet.com", "venturebeat.com", "tomshardware.com",
        "9to5mac.com", "9to5google.com", "macrumors.com", "appleinsider.com", "theregister.com", "gizmodo.com", "mashable.com", "investopedia.com", "benzinga.com",
        "thepienews.com", "icef.com", "nafsa.org", "visaverge.com", "boundless.com", "fragomen.com", "envoyglobal.com", "studyinternational.com",
        "prnewswire.com", "businesswire.com", "globenewswire.com", "huggingface.co", "ign.com", "polygon.com", "espn.com", "space.com", "livescience.com", "phys.org", "sciencedaily.com"
    ]

    /// Wikis, forums and social platforms always sit in tier 4 unless the user overrides them.
    static let communitySites = [
        "wikipedia.org", "wikimedia.org", "reddit.com", "quora.com", "zhihu.com", "weibo.com", "x.com", "twitter.com", "facebook.com", "instagram.com", "tiktok.com",
        "youtube.com", "medium.com", "substack.com", "linkedin.com", "blogspot.com", "wordpress.com", "tumblr.com", "1point3acres.com", "douban.com", "bilibili.com", "xiaohongshu.com"
    ]

    static let names: [String: String] = [
        "reuters.com": "Reuters", "apnews.com": "AP", "afp.com": "AFP", "bloomberg.com": "Bloomberg", "wsj.com": "The Wall Street Journal", "nytimes.com": "The New York Times",
        "ft.com": "Financial Times", "economist.com": "The Economist", "washingtonpost.com": "The Washington Post", "bbc.com": "BBC", "bbc.co.uk": "BBC", "npr.org": "NPR",
        "pbs.org": "PBS", "theguardian.com": "The Guardian", "cnbc.com": "CNBC", "cnn.com": "CNN", "foxnews.com": "Fox News", "msnbc.com": "MSNBC", "nbcnews.com": "NBC News",
        "abcnews.go.com": "ABC News", "cbsnews.com": "CBS News", "latimes.com": "Los Angeles Times", "usatoday.com": "USA Today", "axios.com": "Axios", "politico.com": "Politico",
        "aljazeera.com": "Al Jazeera", "scmp.com": "South China Morning Post", "caixinglobal.com": "Caixin", "caixin.com": "财新", "xinhuanet.com": "新华社", "news.cn": "新华社",
        "insidehighered.com": "Inside Higher Ed", "chronicle.com": "The Chronicle of Higher Education", "technologyreview.com": "MIT Technology Review",
        "arstechnica.com": "Ars Technica", "theverge.com": "The Verge", "wired.com": "WIRED", "techcrunch.com": "TechCrunch",
        "uscis.gov": "USCIS", "ice.gov": "ICE · SEVP", "studyinthestates.dhs.gov": "Study in the States", "dhs.gov": "DHS", "state.gov": "U.S. Department of State",
        "travel.state.gov": "U.S. Department of State · Travel", "federalregister.gov": "Federal Register", "whitehouse.gov": "The White House", "dol.gov": "U.S. Department of Labor",
        "federalreserve.gov": "Federal Reserve", "sec.gov": "SEC", "bls.gov": "Bureau of Labor Statistics", "nasa.gov": "NASA", "virginia.edu": "University of Virginia",
        "un.org": "United Nations", "who.int": "WHO", "imf.org": "IMF", "worldbank.org": "World Bank", "courtlistener.com": "CourtListener（法院文件）",
        "openai.com": "OpenAI", "anthropic.com": "Anthropic", "blog.google": "Google", "deepmind.google": "Google DeepMind", "apple.com": "Apple", "microsoft.com": "Microsoft",
        "nvidia.com": "NVIDIA", "ai.meta.com": "Meta AI", "about.fb.com": "Meta", "arxiv.org": "arXiv（预印本，未经同行评审）", "nature.com": "Nature", "science.org": "Science",
        "thepienews.com": "The PIE News", "nafsa.org": "NAFSA", "visaverge.com": "VisaVerge", "msn.com": "MSN", "yahoo.com": "Yahoo", "forbes.com": "Forbes",
        "wikipedia.org": "Wikipedia", "reddit.com": "Reddit", "1point3acres.com": "一亩三分地"
    ]
}

// MARK: - Keyword checks

enum KeywordMatch {
    static func word(_ text: String, _ term: String) -> Bool {
        if NewsText.containsChinese(term) { return text.localizedCaseInsensitiveContains(term) }
        let pattern = "(?i)(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: term) + "(?![\\p{L}\\p{N}])"
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    /// A phrase matches as written, or when all of its words appear.
    static func contains(_ text: String, _ term: String) -> Bool {
        if word(text, term) { return true }
        let parts = term.split(separator: " ").map(String.init).filter { $0.count > 1 }
        return parts.count > 1 && parts.allSatisfy { word(text, $0) }
    }

    static func any(_ terms: [String], in text: String) -> Bool { terms.contains { contains(text, $0) } }
}

// MARK: - Web search

struct SearchQuery: Sendable {
    let topicID: String
    let terms: [String]
}

/// Searches the open web the way a browser would, then classifies every result by its publisher.
/// Providers need no API key: Bing News RSS, DuckDuckGo's HTML results and the GDELT news index.
struct WebSearch: Sendable {
    let http: NewsHTTP

    func search(_ queries: [SearchQuery], days: Int, overrides: [String: SourceTier], maxTier: SourceTier, now: Date = Date()) async -> [Article] {
        guard !queries.isEmpty else { return [] }
        struct Job: Sendable { let topicID: String; let term: String; let provider: Int }
        var jobs: [Job] = []
        for query in queries {
            for term in query.terms.prefix(4) { jobs.append(Job(topicID: query.topicID, term: term, provider: 0)) }
            for term in query.terms.prefix(3) { jobs.append(Job(topicID: query.topicID, term: term, provider: 1)) }
        }
        let client = self
        async let indexed = client.gdelt(queries, days: days)
        let found = await limitedMap(jobs, limit: 4) { (job: Job) async -> [Article] in
            if job.provider == 0 { return await client.bing(job.term, topicID: job.topicID) }
            return await client.duckDuckGo(job.term, topicID: job.topicID, days: days, now: now)
        }
        let all = found.flatMap { $0 } + (await indexed)
        return Self.classify(all, overrides: overrides, maxTier: maxTier, days: days, now: now)
    }

    /// Assigns each result its tier and publisher name, then keeps only the user's chosen range.
    static func classify(_ articles: [Article], overrides: [String: SourceTier], maxTier: SourceTier, days: Int, now: Date) -> [Article] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        var seen: Set<String> = []
        return articles.compactMap { (item: Article) -> Article? in
            guard let url = SafeURL.article(item.url), let host = url.host else { return nil }
            let verdict = SourceAuthority.verdict(for: host, overrides: overrides)
            guard verdict.tier <= maxTier else { return nil }
            var value = item
            value.url = url.absoluteString
            value.tier = verdict.tier.rawValue
            value.source = verdict.publisher
            value.official = verdict.tier == .primary
            guard ResearchPolicy.permits(value), seen.insert(value.category + "|" + value.url).inserted else { return nil }
            if value.dateFromPage != true, value.publishedAt < cutoff || value.publishedAt > now.addingTimeInterval(86400) { return nil }
            return value
        }
    }

    static func quoted(_ term: String) -> String {
        term.contains(" ") || term.contains("-") ? "\"" + term + "\"" : term
    }

    // Bing News RSS

    func bing(_ term: String, topicID: String) async -> [Article] {
        var components = URLComponents(string: "https://www.bing.com/news/search")!
        components.queryItems = [URLQueryItem(name: "q", value: Self.quoted(term)), URLQueryItem(name: "format", value: "rss"),
                                 URLQueryItem(name: "setlang", value: NewsText.containsChinese(term) ? "zh-Hans" : "en-US")]
        guard let url = components.url, let data = try? await http.feed(url) else { return [] }
        return Self.parseBing(data, topicID: topicID)
    }

    static func parseBing(_ data: Data, topicID: String) -> [Article] {
        let source = FeedSource(id: "bing-news", name: "Bing News", category: topicID, official: false, urls: ["https://www.bing.com/news"])
        guard let items = try? RSSParser(source: source).parse(data) else { return [] }
        return items.compactMap { (item: Article) -> Article? in
            guard let real = resolveRedirect(item.url) else { return nil }
            var value = item
            value.url = real.absoluteString
            value.category = topicID
            value.foundBy = topicID
            return value
        }
    }

    /// Search engines wrap result links in their own redirect; the publisher's URL is in a query parameter.
    static func resolveRedirect(_ text: String) -> URL? {
        let cleaned = text.replacingOccurrences(of: "&amp;", with: "&")
        let absolute = cleaned.hasPrefix("//") ? "https:" + cleaned : cleaned
        guard let url = SafeURL.article(absolute), let host = url.host?.lowercased() else { return nil }
        if host == "bing.com" || host.hasSuffix(".bing.com") || host == "duckduckgo.com" || host.hasSuffix(".duckduckgo.com") {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let target = items.first(where: { ["url", "uddg"].contains($0.name.lowercased()) })?.value else { return nil }
            return SafeURL.article(target)
        }
        return url
    }

    // DuckDuckGo HTML results (general web, including government and university pages)

    func duckDuckGo(_ term: String, topicID: String, days: Int, now: Date) async -> [Article] {
        var components = URLComponents(string: "https://html.duckduckgo.com/html/")!
        components.queryItems = [URLQueryItem(name: "q", value: Self.quoted(term)), URLQueryItem(name: "df", value: days <= 1 ? "d" : (days <= 7 ? "w" : "m")),
                                 URLQueryItem(name: "kl", value: NewsText.containsChinese(term) ? "cn-zh" : "us-en")]
        guard let url = components.url, let data = try? await http.page(url),
              let html = String(data: data, encoding: .utf8) else { return [] }
        return Self.parseDuckDuckGo(html, topicID: topicID, now: now)
    }

    /// DuckDuckGo gives no dates, so these results must show a publication date on the page itself.
    static func parseDuckDuckGo(_ html: String, topicID: String, now: Date) -> [Article] {
        var result: [Article] = []
        for chunk in html.components(separatedBy: "result__body").dropFirst().prefix(15) {
            guard let anchor = firstMatch(chunk, "(?is)<a\\b([^>]*\\bclass=\"[^\"]*result__a[^\"]*\"[^>]*)>(.*?)</a>"), anchor.count == 3,
                  let href = firstMatch(anchor[1], "(?i)\\bhref=\"([^\"]+)\"")?.last,
                  let url = resolveRedirect(href) else { continue }
            let title = NewsText.clean(anchor[2])
            guard !title.isEmpty else { continue }
            let snippet = firstMatch(chunk, "(?is)<([a-z]+)\\b[^>]*\\bclass=\"[^\"]*result__snippet[^\"]*\"[^>]*>(.*?)</\\1>")?.last.map(NewsText.clean) ?? ""
            result.append(Article(title: title, url: url.absoluteString, official: false, category: topicID, source: url.host ?? "", summary: String(snippet.prefix(600)),
                                  publishedAt: now, foundBy: topicID, dateFromPage: true))
        }
        return result
    }

    // GDELT news index (worldwide news coverage, rate-limited to one request every five seconds)

    func gdelt(_ queries: [SearchQuery], days: Int) async -> [Article] {
        var result: [Article] = []
        var requested = false
        for query in queries {
            let terms = Array(query.terms.filter { $0.count >= 3 }.prefix(6))
            guard !terms.isEmpty else { continue }
            if requested { try? await Task.sleep(nanoseconds: 5_500_000_000) }
            requested = true
            let text = terms.count == 1 ? Self.quoted(terms[0]) : "(" + terms.map(Self.quoted).joined(separator: " OR ") + ")"
            var components = URLComponents(string: "https://api.gdeltproject.org/api/v2/doc/doc")!
            components.queryItems = [URLQueryItem(name: "query", value: text), URLQueryItem(name: "mode", value: "artlist"), URLQueryItem(name: "format", value: "json"),
                                     URLQueryItem(name: "maxrecords", value: "50"), URLQueryItem(name: "timespan", value: "\(min(max(days, 1), 90))d"), URLQueryItem(name: "sort", value: "datedesc")]
            guard let url = components.url, let data = try? await http.feed(url) else { continue }
            result += Self.parseGDELT(data, topicID: query.topicID)
        }
        return result
    }

    static func parseGDELT(_ data: Data, topicID: String) -> [Article] {
        struct Item: Decodable { let url: String; let title: String?; let seendate: String?; let domain: String? }
        struct Response: Decodable { let articles: [Item]? }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return (response.articles ?? []).compactMap { (item: Item) -> Article? in
            guard let url = SafeURL.article(item.url), let title = item.title.map(NewsText.clean), !title.isEmpty,
                  let seen = item.seendate, let date = formatter.date(from: seen) else { return nil }
            return Article(title: title, url: url.absoluteString, official: false, category: topicID, source: item.domain ?? url.host ?? "", summary: "",
                           publishedAt: date, foundBy: topicID)
        }
    }

    /// Returns the whole match followed by each capture group.
    static func firstMatch(_ text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<match.numberOfRanges).map { (index: Int) -> String in
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : ns.substring(with: range)
        }
    }
}
