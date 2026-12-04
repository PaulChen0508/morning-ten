import Foundation

enum TestFailure: Error { case failed(String) }

final class FakeNewsProtocol: URLProtocol {
    struct Reply { var status: Int; var data: Data; var mime: String = "text/html"; var final: String? = nil }
    static let lock = NSLock()
    static var replies: [String: [Reply]] = [:]
    static var requests: [String: Int] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url!.path
        Self.lock.lock()
        let index = Self.requests[path, default: 0]
        Self.requests[path] = index + 1
        let options = Self.replies[path] ?? [Reply(status: 404, data: Data())]
        let reply = options[min(index, options.count - 1)]
        Self.lock.unlock()
        let response = HTTPURLResponse(url: reply.final.flatMap(URL.init(string:)) ?? request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": reply.mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
struct SelfTests {
    static func main() async throws {
        var count = 0
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            guard condition() else { throw TestFailure.failed(message) }
            count += 1
        }
        let now = Date()
        let source = FeedSource(id: "original", name: "Original Publisher", category: "science", official: true, urls: ["https://example.com/feed"], hosts: ["example.com"])
        var story = Article(title: "Lunar mission discovers water deposits", url: "https://example.com/story", official: true, category: "science", source: source.name, summary: "Mission team reports lunar water observations.", publishedAt: now)
        let html = Data(("<html><head><title>Lunar mission discovers water deposits | Publisher</title></head><body><article><h1>Lunar mission discovers water deposits</h1><p>" + String(repeating: "The mission team describes original measurements of lunar water deposits. ", count: 8) + "</p></article></body></html>").utf8)
        let multiHeading = Data(String(decoding: html, as: UTF8.self).replacingOccurrences(of: "<title>Lunar mission discovers water deposits | Publisher</title>", with: "<title>Original Publisher</title>").replacingOccurrences(of: "<article>", with: "<article><h1>Computer Science</h1>").utf8)
        try expect(DocumentEvidence.headline(multiHeading, mime: "text/html", expected: story.title) != nil, "A subject heading must not hide the original paper title")
        let denied = Data("<html><head><title>Just a moment...</title></head><body>Verify you are human</body></html>".utf8)
        let soft404 = Data(("<html><head><title>Page not found</title></head><body>" + String(repeating: "Lunar mission discovers water deposits ", count: 8) + "</body></html>").utf8)
        try expect(DocumentEvidence.headline(html, mime: "text/html", expected: story.title) != nil, "Read the original article before displaying it")
        try expect(DocumentEvidence.headline(denied, mime: "text/html", expected: story.title) == nil, "HTTP 200 challenge pages are not evidence")
        try expect(DocumentEvidence.headline(soft404, mime: "text/html", expected: story.title) == nil, "HTTP 200 error pages are not evidence")
        try expect(DocumentEvidence.headline(html, mime: "text/html", expected: "Interest rates fall after inflation report") == nil, "A working page about another topic is not the cited article")
        try expect(DocumentEvidence.headline(Data(), mime: "text/html", expected: story.title) == nil, "Empty successful responses are not articles")
        let substringPage = Data(("<html><head><title>Sublunary watering corporate</title></head><body>" + String(repeating: "Sublunary watering corporate reports. ", count: 10) + "</body></html>").utf8)
        try expect(DocumentEvidence.headline(substringPage, mime: "text/html", expected: "Lunar water rate") == nil, "Substrings inside unrelated words must not validate a headline")
        try expect(!ResearchPolicy.isSpecific(URL(string: "https://example.com/")!), "Publisher homepage cannot replace an article")
        try expect(!ResearchPolicy.isSpecific(URL(string: "https://example.com/search?q=moon")!), "Search results cannot replace a source")
        try expect(!source.owns(URL(string: "https://example.com.evil.test/story")!), "Publisher ownership uses host boundaries")
        try expect(source.owns(URL(string: "https://news.example.com/story")!), "Publisher-owned subdomains are accepted")
        var secondary = story; secondary.official = false
        try expect(ResearchPolicy.permits(secondary), "Source quality is decided by tiers, not by hiding every non-official page")
        secondary = story; secondary.url = "https://news.google.com/articles/abc"
        try expect(!ResearchPolicy.permits(secondary), "Search and aggregator redirect pages are never the article")
        secondary = story; secondary.url = "https://www.bing.com/news/apiclick.aspx?url=x"
        try expect(!ResearchPolicy.permits(secondary), "Search engine pages are never the article")
        try expect(SafeURL.article("https://127.0.0.1/private") == nil && SafeURL.article("https://example.com/a?api_key=secret") == nil, "Reject private and credential-bearing source URLs")

        let terms = NewsCategory.terms("SpaceX, commercial space；商业航天\nSPACEX")
        try expect(terms == ["SpaceX", "commercial space", "商业航天"], "Normalize bilingual keywords and remove duplicates")
        let topic = NewsCategory(id: "custom-space", title: "商业航天", icon: "sparkles", keywords: ["lunar water", "商业航天"])
        story.summary = "Original lunar water observations."
        try expect(topic.matches(story), "Custom keywords retrieve matching original publications")
        let ai = NewsCategory(id: "custom-ai", title: "AI", icon: "sparkles", keywords: ["AI"])
        var noise = story; noise.title = "Chair said something"; noise.summary = ""; noise.source = "Publisher"
        try expect(!ai.matches(noise), "AI keyword must not match chair or said")
        noise.title = "AI research announcement"
        try expect(ai.matches(noise), "Short keywords match full words")
        let defaults = NewsCategory(id: "science", title: "Science", icon: "moon")
        try expect(defaults.matches(story), "A preset with no keywords keeps its existing category rule")

        let protected = ProtectedText("NVIDIA announces GPU chips with OpenAI and SpaceX.")
        try expect(!protected.masked.contains("NVIDIA") && !protected.masked.contains("OpenAI") && !protected.masked.contains("GPU"), "Company names and acronyms are masked before system translation")
        let translated = protected.masked.replacingOccurrences(of: "announces", with: "发布").replacingOccurrences(of: "chips with", with: "芯片，合作伙伴包括").replacingOccurrences(of: " and ", with: " 和 ")
        let restored = protected.restore(translated)
        try expect(restored?.contains("NVIDIA") == true && restored?.contains("GPU") == true && restored?.contains("OpenAI") == true && restored?.contains("SpaceX") == true, "Restore protected names exactly while translating ordinary text")
        try expect(protected.restore("英伟达发布了芯片") == nil, "Reject a translation that loses protected terminology")
        let marker = protected.replacements[0].marker
        try expect(protected.restore(translated + marker) == nil, "Reject duplicate translation markers")
        let repeated = ProtectedText("Nvidia and NVIDIA use GPU. NVIDIA grows.")
        try expect(repeated.restore(repeated.masked) == repeated.original, "Repeated names preserve their original spelling and capitalization")
        let customTerm = ProtectedText("A Dragonfly-7 satellite enters orbit.", additionalTerms: "Dragonfly-7")
        try expect(!customTerm.masked.contains("Dragonfly-7") && customTerm.restore(customTerm.masked) == customTerm.original, "Protect user-defined technical terms")
        let shortTerm = ProtectedText("AI should not match chair.")
        try expect(shortTerm.masked.contains("chair"), "Protect acronyms only at word boundaries")
        let chineseCompany = ProtectedText("英伟达发布了新的芯片。")
        try expect(chineseCompany.restore(chineseCompany.masked) == chineseCompany.original && !chineseCompany.masked.contains("英伟达"), "Keep company names in their original script")
        let oldPreferences = try JSONDecoder().decode(Preferences.self, from: Data("{\"days\":14,\"chinese\":false,\"fontScale\":1.2,\"enabledCategories\":[\"ai\",\"ai\"]}".utf8))
        try expect(oldPreferences.language == .english && oldPreferences.days == 14 && oldPreferences.fontScale == 1.2 && oldPreferences.enabledCategories == ["ai"], "Migrate old preferences without losing reading settings")
        let newPreferences = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(oldPreferences))
        try expect(newPreferences == oldPreferences, "Save and restore the new language preferences")
        let invalidPreferences = try JSONDecoder().decode(Preferences.self, from: Data("{\"days\":999,\"hour\":99,\"minute\":-2,\"fontScale\":100}".utf8))
        try expect(invalidPreferences.days == 7 && invalidPreferences.hour == 23 && invalidPreferences.minute == 0 && invalidPreferences.fontScale == 1.5, "Clamp malformed saved settings to valid UI ranges")
        let key = TranslationText.cacheKey(url: story.url, field: "title", text: "Old title", target: "zh-Hans", glossary: "")
        try expect(key != TranslationText.cacheKey(url: story.url, field: "title", text: "New title", target: "zh-Hans", glossary: ""), "A changed article at the same URL must not reuse an old translation")
        try expect(key != TranslationText.cacheKey(url: story.url, field: "title", text: "Old title", target: "en", glossary: ""), "Translations are isolated by target language")
        try expect(key != TranslationText.cacheKey(url: story.url, field: "title", text: "Old title", target: "zh-Hans", glossary: "title"), "Changing protected terms invalidates affected translation cache entries")
        try expect(TranslationText.language(of: "The company announced a new research program today.") == "en" && TranslationText.language(of: "今天发布了一项新的科学研究，介绍了最新的实验结果。") == "zh-Hans", "Detect English and Chinese article text for two-way translation")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DailyNewsBugle-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let topics = TopicStorage(url: directory.appendingPathComponent("topics.json"))
        try topics.save([topic])
        try expect(topics.read(defaults: [defaults]) == [topic], "New and edited topics survive relaunch")
        try topics.save([])
        try expect(topics.read(defaults: [defaults]).isEmpty, "Deleting every topic must not restore defaults on relaunch")
        let legacy = Data("{\"updatedAt\":100,\"sources\":[],\"articles\":[{\"title\":\"Existing news\",\"url\":\"https://example.com/existing\",\"official\":true,\"category\":\"science\",\"source\":\"Publisher\",\"summary\":\"Existing summary\",\"publishedAt\":90}]}".utf8)
        let storage = CacheStorage(directory: directory)
        try legacy.write(to: storage.cacheURL)
        try expect(storage.read()?.articles.first?.verifiedAt == nil, "Old unverified cache entries do not acquire verification")
        try storage.save(NewsCache(updatedAt: now, sources: [], articles: [story]))
        let backup = try Data(contentsOf: directory.appendingPathComponent("news-before-1.3.0.json"))
        try expect(backup == legacy, "Preserve an exact backup of the existing cache")

        let iso = ISO8601DateFormatter().string(from: now.addingTimeInterval(-30))
        let rss = Data("<rss><channel><item><title>Lunar mission discovers water deposits</title><link>https://example.com/story?utm_source=rss</link><pubDate>\(iso)</pubDate><description>Original observations</description></item><item><title>Undated</title><link>https://example.com/undated</link></item></channel></rss>".utf8)
        let parsed = try RSSParser(source: source).parse(rss)
        try expect(parsed.count == 1 && parsed[0].url == story.url, "Exclude undated entries and remove tracking parameters")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeNewsProtocol.self]
        let http = NewsHTTP(session: URLSession(configuration: config))
        FakeNewsProtocol.replies = [
            "/story": [.init(status: 200, data: html), .init(status: 200, data: denied)],
            "/repair": [.init(status: 404, data: Data()), .init(status: 200, data: html)],
            "/redirect": [.init(status: 200, data: html, final: "https://example.com/")],
            "/external": [.init(status: 200, data: html, final: "https://unrelated.test/story")],
            "/retry": [.init(status: 503, data: Data()), .init(status: 200, data: html)],
            "/feed": [.init(status: 200, data: rss, mime: "application/rss+xml")],
            "/missing": [.init(status: 404, data: Data())]
        ]
        let checker = LinkVerifier(http: http)
        let first = await checker.checked(story)
        let cached = await checker.checked(story)
        try expect(first?.verifiedAt != nil && cached != nil && FakeNewsProtocol.requests["/story"] == 1, "Cache only successful document checks")
        let broken = await checker.checked(story, force: true)
        try expect(broken == nil && FakeNewsProtocol.requests["/story"] == 2, "Manual retry bypasses positive cache and removes now-broken pages")
        story.url = "https://example.com/repair"
        let missing = await checker.checked(story)
        let repaired = await checker.checked(story, force: true)
        try expect(missing == nil && repaired != nil, "Manual retry bypasses negative cache and recovers a repaired original")
        story.url = "https://example.com/redirect"
        let homepage = await checker.checked(story, force: true)
        try expect(homepage == nil, "Reject a successful redirect to the publisher homepage")
        story.url = "https://example.com/external"
        let external = await checker.checked(story, force: true)
        try expect(external == nil, "Reject redirects outside the original publisher")
        story.url = "https://example.com/retry"
        let retry = await checker.checked(story, force: true)
        try expect(retry != nil && FakeNewsProtocol.requests["/retry"] == 2, "Retry a transient server failure before dropping the article")
        let loader = FeedLoader(http: http)
        let fallback = await loader.load(FeedSource(id: "fallback", name: source.name, category: "science", official: true, urls: ["https://example.com/missing", "https://example.com/feed"]), days: 7)
        try expect(fallback?.articles.count == 1, "Try the next official feed endpoint after a failure")
        let secondaryFeed = await loader.load(FeedSource(id: "secondary", name: "Media", category: "science", official: false, urls: ["https://example.com/feed"]), days: 7)
        try expect(secondaryFeed == nil, "No secondary feed can silently enter the official publication pool")
        let catalog = try Catalog.load(from: URL(fileURLWithPath: CommandLine.arguments[1]))
        try expect(catalog.categories.count == 21 && catalog.sources.allSatisfy(\.official), "Keep preset topics and enforce the first-party source catalog")
        try expect(!catalog.sources.contains { $0.name.contains("BBC") || $0.name.contains("Guardian") }, "Do not label media summaries as original evidence")
        try expect(catalog.categories.first { $0.id == "visa" }?.queries?.contains("CPT curricular practical training") == true && catalog.categories.first { $0.id == "visa" }?.register == true, "The visa topic searches the web for CPT and OPT")

        // Source tiers
        try expect(SourceAuthority.verdict(for: "www.uscis.gov").tier == .primary && SourceAuthority.verdict(for: "studyinthestates.dhs.gov").tier == .primary, "Government sites are tier 1")
        try expect(SourceAuthority.verdict(for: "isso.virginia.edu").tier == .primary && SourceAuthority.verdict(for: "openai.com").tier == .primary, "Universities and company newsrooms are tier 1")
        try expect(SourceAuthority.verdict(for: "www.reuters.com").tier == .authoritative && SourceAuthority.verdict(for: "www.bbc.co.uk").publisher == "BBC", "Wire services and major outlets are tier 2")
        try expect(SourceAuthority.verdict(for: "www.visaverge.com").tier == .general && SourceAuthority.verdict(for: "www.msn.com").tier == .general, "Smaller trade sites and syndicators are tier 3")
        try expect(SourceAuthority.verdict(for: "unknown-blog.example").tier == .other && SourceAuthority.verdict(for: "en.wikipedia.org").tier == .other && SourceAuthority.verdict(for: "www.reddit.com").tier == .other, "Unknown sites, wikis and forums are tier 4")
        try expect(SourceAuthority.verdict(for: "reuters.com.evil.example").tier == .other && SourceAuthority.verdict(for: "notreuters.com").tier == .other, "Tier rules respect host boundaries")
        let custom = SourceAuthority.overrides("https://www.thepienews.com/news = 2\nbad line\nexample.org: 9\n# comment\nReddit.com, 3")
        try expect(custom == ["thepienews.com": .authoritative, "reddit.com": .general], "Parse custom tier overrides")
        try expect(SourceAuthority.verdict(for: "thepienews.com", overrides: custom).tier == .authoritative && SourceAuthority.verdict(for: "old.reddit.com", overrides: custom).tier == .general, "User overrides beat built-in rules")
        try expect(SourceAuthority.domain(of: "news.bbc.co.uk") == "bbc.co.uk" && SourceAuthority.domain(of: "www.uscis.gov") == "uscis.gov", "Registrable domains handle country suffixes")
        try expect(KeywordMatch.contains("Curricular Practical Training (CPT) for students", "CPT") && !KeywordMatch.contains("The script runs", "CPT") && KeywordMatch.contains("training that is practical", "practical training"), "Topic terms match whole words or all words of a phrase")

        // Web search parsing
        let fixtureNow = ISO8601DateFormatter().date(from: "2026-11-20T18:00:00Z")!
        let bingRSS = Data("<rss><channel><item><title>DHS updates CPT guidance for F-1 students</title><link>http://www.bing.com/news/apiclick.aspx?ref=FexRss&amp;aid=&amp;url=https%3a%2f%2fwww.reuters.com%2fworld%2fus%2fcpt-guidance-2026-11-20%2f&amp;c=1</link><description>Students on F-1 visas get new CPT guidance.</description><pubDate>Fri, 20 Nov 2026 15:04:00 GMT</pubDate></item></channel></rss>".utf8)
        let bingItems = WebSearch.parseBing(bingRSS, topicID: "visa")
        try expect(bingItems.count == 1 && bingItems[0].url == "https://www.reuters.com/world/us/cpt-guidance-2026-11-20/" && bingItems[0].foundBy == "visa", "Unwrap Bing News redirect links and read GMT dates")
        let ddgHTML = "<div class=\"result results_links web-result\"><div class=\"links_main links_deep result__body\"><h2 class=\"result__title\"><a rel=\"nofollow\" class=\"result__a\" href=\"//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.ice.gov%2Fsevis%2Fpractical-training&amp;rut=abc\">Practical Training | ICE</a></h2><a class=\"result__snippet\" href=\"x\">Curricular practical training (<b>CPT</b>) for F-1 students.</a></div></div><div class=\"result--ad\"><div class=\"result__body\"><a class=\"result__a\" href=\"https://duckduckgo.com/y.js?ad_domain=x\">Ad</a></div></div>"
        let ddgItems = WebSearch.parseDuckDuckGo(ddgHTML, topicID: "visa", now: fixtureNow)
        try expect(ddgItems.count == 1 && ddgItems[0].url == "https://www.ice.gov/sevis/practical-training" && ddgItems[0].dateFromPage == true && ddgItems[0].summary.contains("CPT"), "Unwrap DuckDuckGo results, skip ads and require a page date")
        let gdeltJSON = Data("{\"articles\":[{\"url\":\"https://www.insidehighered.com/news/global/2026/11/19/cpt-rule\",\"title\":\"Colleges weigh CPT changes\",\"seendate\":\"20261119T120000Z\",\"domain\":\"insidehighered.com\"},{\"url\":\"https://example.com/no-title\",\"title\":\"\"}]}".utf8)
        let gdeltItems = WebSearch.parseGDELT(gdeltJSON, topicID: "visa")
        try expect(gdeltItems.count == 1 && gdeltItems[0].foundBy == "visa", "Read GDELT results with their dates")
        let blogItem = Article(title: "My take on CPT", url: "https://someone.blogspot.com/2026/11/cpt.html", official: false, category: "visa", source: "", summary: "", publishedAt: fixtureNow, foundBy: "visa")
        let oldItem = Article(title: "Old CPT story", url: "https://www.reuters.com/old", official: false, category: "visa", source: "", summary: "", publishedAt: fixtureNow.addingTimeInterval(-40 * 86400), foundBy: "visa")
        let pool = bingItems + ddgItems + gdeltItems + [blogItem, oldItem]
        let classified = WebSearch.classify(pool, overrides: [:], maxTier: .authoritative, days: 7, now: fixtureNow)
        try expect(classified.count == 3 && classified.first { $0.url.contains("ice.gov") }?.tier == 1 && classified.first { $0.url.contains("reuters") }?.source == "Reuters" && classified.first { $0.url.contains("insidehighered") }?.tier == 2, "Classify web results and keep only the chosen tiers and dates")
        try expect(WebSearch.classify(pool, overrides: [:], maxTier: .primary, days: 7, now: fixtureNow).count == 1, "Tier 1 only keeps primary sources")
        try expect(WebSearch.classify(pool, overrides: [:], maxTier: .other, days: 7, now: fixtureNow).count == 4, "All tiers include blogs but still respect the date range")

        // Page dates and descriptions
        let datedPage = "<html><head><meta property=\"article:published_time\" content=\"2026-11-18T09:30:00Z\"><meta name=\"description\" content=\"ICE explains the student's CPT rules.\"></head></html>"
        try expect(DocumentEvidence.publishedDate(datedPage, now: fixtureNow) == ISO8601DateFormatter().date(from: "2026-11-18T09:30:00Z"), "Read the publication date a page declares")
        try expect(DocumentEvidence.publishedDate("<script type=\"application/ld+json\">{\"datePublished\":\"2026-11-17\"}</script>", now: fixtureNow) != nil, "Read structured-data dates")
        try expect(DocumentEvidence.publishedDate("<time datetime=\"2030-01-01\">future</time>", now: fixtureNow) == nil, "Ignore dates in the future")
        try expect(DocumentEvidence.meta(datedPage, keys: ["description"]) == "ICE explains the student's CPT rules.", "Read page descriptions that contain apostrophes")

        // Verifying web results
        let pageDate = now.addingTimeInterval(-3600)
        let cptBody = String(repeating: "The office explains curricular practical training (CPT) for F-1 students and the practical training steps. ", count: 4)
        let cptHTML = Data(("<html><head><title>Practical training update for F-1 students</title><meta property=\"article:published_time\" content=\"" + ISO8601DateFormatter().string(from: pageDate) + "\"><meta name=\"description\" content=\"How CPT works.\"></head><body><h1>Practical training update for F-1 students</h1><p>" + cptBody + "</p></body></html>").utf8)
        let undatedHTML = Data(("<html><head><title>Practical training update for F-1 students</title></head><body><h1>Practical training update for F-1 students</h1><p>" + cptBody + "</p></body></html>").utf8)
        FakeNewsProtocol.replies["/cpt-update"] = [.init(status: 200, data: cptHTML)]
        FakeNewsProtocol.replies["/undated"] = [.init(status: 200, data: undatedHTML)]
        var webStory = Article(title: "Practical training update for F-1 students", url: "https://example.com/cpt-update", official: false, category: "visa", source: "example.com", summary: "", publishedAt: now, tier: 4, foundBy: "visa", dateFromPage: true)
        let webChecked = await checker.checked(webStory, terms: ["CPT"], force: true)
        try expect(webChecked?.verifiedAt != nil && webChecked?.dateFromPage == nil && abs((webChecked?.publishedAt.timeIntervalSince1970 ?? 0) - pageDate.timeIntervalSince1970) < 2 && webChecked?.summary == "How CPT works.", "Web results take their date and summary from the page")
        try expect(webChecked?.tier == 4 && webChecked?.source == "example.com", "Verified web results keep the tier of the site that serves them")
        let wrongTopic = await checker.checked(webStory, terms: ["H-1B lottery"], force: true)
        try expect(wrongTopic == nil, "A page that never mentions the topic is rejected")
        webStory.url = "https://example.com/undated"
        let undated = await checker.checked(webStory, terms: ["CPT"], force: true)
        try expect(undated == nil, "A result with no date anywhere is rejected")

        // Topic matching and daily selection
        let visaTopic = NewsCategory(id: "visa", title: "留学与签证", icon: "airplane")
        try expect(visaTopic.matches(bingItems[0]) && !defaults.matches(bingItems[0]), "A web result belongs only to the topic whose search found it")
        let primaryStory = Article(title: "Rule published", url: "https://www.federalregister.gov/d/1", official: true, category: "visa", source: "Federal Register", summary: "", publishedAt: fixtureNow.addingTimeInterval(-3600), tier: 1)
        let generalStory = Article(title: "Blog recap", url: "https://example.com/recap", official: false, category: "ai", source: "example.com", summary: "", publishedAt: fixtureNow.addingTimeInterval(-60), tier: 3)
        try expect(ArticleSelection.daily([generalStory, primaryStory]).first == primaryStory, "Within one day, more authoritative stories come first")
        try expect(ArticleSelection.headlineKey("Colleges weigh CPT changes") == ArticleSelection.headlineKey("Colleges Weigh CPT Changes!"), "Syndicated copies share one headline key")
        let tierPreferences = try JSONDecoder().decode(Preferences.self, from: Data("{\"maxTier\":9,\"webSearch\":false,\"sourceOverrides\":\"a.com = 1\"}".utf8))
        try expect(tierPreferences.maxTier == 4 && !tierPreferences.webSearch && tierPreferences.sourceOverrides == "a.com = 1" && Preferences().maxTier == 2, "Save the source range and clamp invalid values")
        print("PASS: \(count) checks — source tiers, web search parsing, page dates, topic persistence, original documents, forced retries and cache compatibility")
    }
}
