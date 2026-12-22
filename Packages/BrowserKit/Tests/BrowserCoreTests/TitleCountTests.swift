import Foundation
import Testing
@testable import BrowserCore

struct TitleCountTests {
    @Test func splitsCountsOnSitesThatShowThem() throws {
        let home = try #require(TitleCount("(3) Home / X", host: "x.com"))
        #expect(home.count == "3" && home.title == "Home / X")
        #expect(TitleCount("(12) Lo-fi beats - YouTube", host: "www.youtube.com")?.title == "Lo-fi beats - YouTube")
        #expect(TitleCount("(99+) Feed | LinkedIn", host: "www.linkedin.com")?.badge == "99+")
        #expect(TitleCount("(1,204) Reddit", host: "reddit.com")?.badge == "99+")
        let mail = try #require(TitleCount("Inbox (12) - Personal - Gmail", host: "mail.google.com"))
        #expect(mail.count == "12" && mail.title == "Inbox - Personal - Gmail")
    }

    @Test func leavesNamesAlone() {
        #expect(TitleCount("(500) Days of Summer (2009) - IMDb", host: "www.imdb.com") == nil)
        #expect(TitleCount("Dune (2021) - IMDb", host: "www.imdb.com") == nil)
        #expect(TitleCount("Dune (2021) - YouTube", host: "www.youtube.com") == nil)
        #expect(TitleCount("(Live) Concert", host: "www.youtube.com") == nil)
        #expect(TitleCount("(3)", host: "x.com") == nil)
        #expect(TitleCount("(0) Home", host: "x.com") == nil)
        #expect(TitleCount("(3) Home", host: "notx.com") == nil)
        #expect(TitleCount("(3) Home", host: nil) == nil)
    }

    @Test func learnsACountFromAChangingTitle() {
        #expect(TitleCount.isCountChange(from: "Team chat", to: "(1) Team chat"))
        #expect(TitleCount.isCountChange(from: "(1) Team chat", to: "(2) Team chat"))
        #expect(TitleCount.isCountChange(from: "(2) Team chat", to: "Team chat"))
        #expect(!TitleCount.isCountChange(from: "(500) Days of Summer", to: "(500) Days of Summer"))
        #expect(!TitleCount.isCountChange(from: "Movies", to: "(500) Days of Summer"))
        #expect(!TitleCount.isCountChange(from: "Team chat", to: "Other chat"))
        #expect(TitleCount("(2) Team chat", host: "chat.example.com", isKnown: true)?.count == "2")
    }
}
