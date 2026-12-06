import BrowserCore
import Foundation
import Testing

@Suite struct CommandBarSearchTests {
    @Test func siteKeywordsAndPrefixesFindASite() {
        #expect(SiteSearch.match("yt")?.name == "YouTube")
        #expect(SiteSearch.match("YouTube")?.name == "YouTube")
        #expect(SiteSearch.match("you")?.name == "YouTube")
        #expect(SiteSearch.match("youtube.com")?.name == "YouTube")
        #expect(SiteSearch.match("gh")?.name == "GitHub")
        #expect(SiteSearch.match("stack")?.name == "Stack Overflow")
        // Short ordinary text, phrases and unknown sites stay quiet.
        #expect(SiteSearch.match("y") == nil)
        #expect(SiteSearch.match("yo") == nil)
        #expect(SiteSearch.match("youtube cats") == nil)
        #expect(SiteSearch.match("zzzz") == nil)
    }

    @Test func siteSearchAddressesEncodeTheQueryAsData() throws {
        let youtube = try #require(SiteSearch.match("yt"))
        #expect(youtube.url(for: "lo-fi beats & rain")?.absoluteString
                == "https://www.youtube.com/results?search_query=lo-fi%20beats%20%26%20rain")
        #expect(youtube.url(for: "a=b#c?d/e")?.absoluteString
                == "https://www.youtube.com/results?search_query=a%3Db%23c%3Fd%2Fe")
        #expect(youtube.url(for: "   ") == nil)
        let maps = try #require(SiteSearch.match("maps"))
        #expect(maps.url(for: "coffee near me")?.absoluteString == "https://www.google.com/maps/search/coffee%20near%20me")
        #expect(SiteSearch.builtIn.allSatisfy { $0.url(for: "test")?.scheme == "https" })
        #expect(Set(SiteSearch.builtIn.flatMap(\.keywords)).count == SiteSearch.builtIn.flatMap(\.keywords).count)
    }

    @Test func commandMatchingRanksTitleWordsAndKeywords() throws {
        let privateTab = try #require(CommandMatcher.score("priv tab", title: "New Private Tab"))
        #expect(CommandMatcher.score("new private tab", title: "New Private Tab")! > privateTab)
        #expect(CommandMatcher.score("incognito", title: "New Private Tab", keywords: ["incognito"]) != nil)
        #expect(CommandMatcher.score("privte", title: "New Private Tab") == nil)
        #expect(CommandMatcher.score("", title: "New Private Tab") == nil)
        #expect(CommandMatcher.score("réglages", title: "Reglages") != nil)
        let settings = try #require(CommandMatcher.score("settings", title: "Settings"))
        #expect(CommandMatcher.isStrong(settings, query: "settings"))
        #expect(!CommandMatcher.isStrong(try #require(CommandMatcher.score("s", title: "Settings")), query: "s"))
        #expect(CommandMatcher.isStrong(privateTab, query: "priv tab"))
    }
}
