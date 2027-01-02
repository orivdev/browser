import Foundation
import Testing
@testable import BrowserCore

/// Made-up links from other apps. Only the named services are real hosts.
struct SignInLinkTests {
    @Test(arguments: [
        // Nothing but a place.
        "https://example.com", "http://example.com/", "https://www.example.com/about", "https://example.com:8443/status",
        "https://news.example.com/2026/12/30/how-to-reset-a-router", "https://example.com/blog/why-we-verify-every-login",
        "https://example.com/articles/sign-language-for-beginners", "https://example.com/stories/the-confirmation-hearing",
        "https://example.com/guides/GettingStartedWithSwiftConcurrency2026",
        "https://wiki.example.org/wiki/Password", "https://example.com/docs/oauth", "https://example.com/tags/login",
        "https://example.org/wiki/List_of_NASA_missions_to_Mars",
        // Articles and posts with long numbers.
        "https://news.example.com/article/storm-reaches-the-coast-3f2a9b1c4d5e6f708192a3b4c5d6e7f8",
        "https://news.example.com/content/7c9e6679-7425-40de-944b-e07fc1f90ae7",
        "https://news.example.com/news/articles/c4g8q3x5z7yo", "https://social.example.com/@ana/112233445566778899",
        "https://x.com/example/status/1873012345678901234?s=20&t=Ab3dEf6hIj9kLm2nOp5qRs",
        // Shopping.
        "https://shop.example.com/products/sony-wh1000xm6-b0abc12345?variant=42012345678901",
        "https://shop.example.com/gp/product/B0ABC12345?ref=ppx_yo_dt&th=1&psc=1",
        "https://shop.example.com/dp/B0ABC12345?pf_rd_r=8K2JQ4XW9ZT7M3NB5V6C&pd_rd_w=aB3dE&content-id=amzn1.sym.7c9e6679-7425-40de-944b-e07fc1f90ae7",
        "https://shop.example.com/c/shoes?color=dark-green&size=42&sort=price_asc&page=3",
        "https://shop.example.com/GeForce-RTX-5090-Ti-16GB", "https://shop.example.com/sale?promo_code=SPRING20&country_code=IN&currency=INR",
        // Video and music.
        "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s&list=PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf&index=2",
        "https://youtu.be/dQw4w9WgXcQ?si=Ab3dEf6hIj9kLm2n", "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=3f2a9b1c4d5e6f70",
        "https://video.example.com/123456789/ab12cd34ef?autoplay=1",
        // Search and maps.
        "https://www.google.com/search?q=reset+password&ei=Zk3dZ9aLEoWFhbIPr5yX4Ao&ved=0ahUKEwiGk4b5xN6KAxXFQkEAHS_OBa8Q4dUDCBA&hl=en",
        "https://duckduckgo.com/?q=ana%40example.com&t=osx&ia=web", "https://example.com/search?query=login&lang=en&page=2",
        "https://www.google.com/maps/place/Example+Tower/@48.8583701,2.2944813,17z/data=!3m1!4b1!4m6!3m5!1s0x47e66e2964e34e2d:0x8ddca9ee380ef7e0!8m2",
        // Campaign and click tags, and plain values nobody knows.
        "https://example.com/?utm_source=mail&utm_campaign=Ab3dEf6hIj9kLm2nOp5qRs&fbclid=IwAR0Ab3dEf6hIj9kLm2nOp5qRs",
        "https://example.com/report?mc_eid=3f2a9b1c4d&gclid=Cj0KCQiA4Ab3dEf6hIj9kLm2nOp5qRs&_hsenc=p2ANqtz-8Ab3dEf6hIj9",
        "https://example.com/list?state=open&label=good-first-issue&view=grid", "https://example.com/p?id=12345&ref=newsletter",
        "https://example.com/p?next=2", "https://code.example.com/acme/app/pull/128#issuecomment-2561234567",
        "https://code.example.com/acme/app/commit/3f2a9b1c4d5e", "https://example.com/page#section-2", "https://example.com/page#t=120",
        "https://example.com/page#:~:text=enter%20your%20token=abc", "https://www.npmjs.com/package/react@18.2.0",
        "https://code.example.com/acme/app/commit/3f2a9b1c4d5e6f708192a3b4c5d6e7f83f2a9b1c", "https://code.example.com/acme/app/tree/feature/oauth-login",
        "https://code.example.com/acme/app/blob/3f2a9b1c4d5e6f708192a3b4c5d6e7f83f2a9b1c/README.md#L10-L20",
        "https://code.example.com/acme/app/pull/128/files#diff-3f2a9b1c4d5e6f708192a3b4c5d6e7f83f2a9b1c4d5e6f708192a3b4c5d6e7f8",
        "https://gist.github.com/ana/3f2a9b1c4d5e6f708192a3b4c5d6e7f8", "https://www.npmjs.com/package/oauth",
        // Help and documentation about signing in.
        "https://docs.example.com/en/authentication/keys", "https://example.com/docs/auth/web/start", "https://docs.example.com/payments/checkout",
        "https://developers.example.com/identity/sign-in/web", "https://support.example.com/help/reset-your-password",
        // What shops, maps, news and newsletters add for themselves.
        "https://www.google.com/maps/place/Pier/?g_ep=EgoyMDI2MTIzMC4wIKXMDSoASAFQAw%3D%3D", "https://www.google.com/travel/flights/search?tfs=CBwQAhoeEgoyMDI3LTAxLTE1agcIARIDTUFBcgcIARIDREVM",
        "https://maps.apple.com/place?place-id=I3F2A9B1C4D5E6F70", "https://www.google.com/search?q=ferry&sei=Zk3dZ9aLEoWFhbIPr5yX4Ao",
        "https://shop.example.com/dp/B0ABC12345?dib=eyJ2IjoiMSJ9.Ab3dEf6hIj9kLm2nOp5qRs&dib_tag=se", "https://shop.example.com/dp/B0ABC12345?linkId=3f2a9b1c4d5e6f708192a3b4c5d6e7f8",
        "https://stay.example.com/rooms/123?unique_share_id=7c9e6679-7425-40de-944b-e07fc1f90ae7", "https://social.example.com/r/ferries/comments/1a2b3c?share_id=Ab3dEf6hIj9kLm2nOp5q",
        "https://apple.news/AGq7s1L5aQGSZ8sJKRzzXEg", "https://news.google.com/read/CBMiAb3dEf6hIj9kLm2nOp5qRsTu4Vw",
        "https://news.example.com/2026/12/30/ferry.html?unlocked_article_code=1.Ab3d.Ef6hIj9kLm2nOp5q",
        "https://letters.example.com/p/the-ferry-is-back?r=3f2a9&triedRedirect=true", "https://letters.example.com/p/ferry?_bhlid=3f2a9b1c4d5e6f708192a3b4c5d6e7f83f2a9b1c",
        "https://www.youtube.com/clip/UgkxAb3dEf6hIj9kLm2nOp5qRsTu4VwXyZ01",
        // Services, outside their documents and meetings.
        "https://zoom.us/pricing", "https://www.dropbox.com/features", "https://www.figma.com/community",
        // What a known wrapper leads to decides.
        "https://www.google.com/url?q=https%3A%2F%2Fnews.example.com%2Fstory&sa=D",
        "https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fnews.example.com%2Fstory&data=05%7C02%7Cana%40example.com%7C3f2a9b1c4d5e6f708192&reserved=0",
    ])
    func opensPrivatelyAtOnce(_ address: String) throws {
        #expect(!SignInLink.isLikely(try #require(URL(string: address))))
    }

    @Test(arguments: [
        // Signing in, by name.
        "https://example.com/login", "https://example.com/account/sign_in", "https://example.com/Sign-In.aspx", "https://example.com/wp-login.php",
        "https://login.example.com/", "https://accounts.google.com/", "https://example.com/oauth2/authorize?client_id=app",
        "https://example.com/sso/acme", "https://example.com/auth/callback",
        // One-time links.
        "https://example.com/verify?token=abc123", "https://example.com/email/verify/8241", "https://example.com/confirm-your-email",
        "https://example.com/activate/2f6a", "https://example.com/reset-password?u=7", "https://example.com/account/reset",
        "https://example.com/magic-link/continue", "https://example.com/accept-invite/acme", "https://example.com/invite/acme",
        "https://example.com/join/team-blue", "https://example.com/unsubscribe", "https://example.com/blog/verify/8241",
        "https://app.example.com/l/Ab3dEf6hIj9kLm2nOp5qRs8t", "https://example.com/s/7c9e6679-7425-40de-944b-e07fc1f90ae7",
        "https://example.com/go/hbGciOiJIUzI1NiJ9.zdWIiOiI3In0.Ab3-xY9_kLmN8pQr2sT5",
        "https://click.example.com/track/Ab3dEf6hIj9kLm2nOp5qRs8tUv1w", "https://example.com/p/Ab3dEf6hIj9kLm2nOp5qRs8tUv",
        "https://app.example.com/l/Ab3dEf6hIj9kLm2n", "https://docs.example.com/login", "https://developer.example.com/account",
        "https://support.example.com/auth/v3/signin", "https://example.com/start?redirect=home",
        // Names of parameters.
        "https://example.com/?code=482913", "https://example.com/start?access_token=abc", "https://example.com/start?inviteCode=blue",
        "https://example.com/start?oobCode=abc", "https://example.com/start?email=ana", "https://example.com/start?ticket=ST-12",
        "https://files.example.com/plan.pdf?X-Amz-Signature=3f2a", "https://files.example.com/plan.pdf?sig=ab&expires=1767139200",
        "https://example.com/start?returnTo=home", "https://example.com/start?redirect_uri=app", "https://example.com/cart;jsessionid=1A2B",
        // Values of parameters nobody knows.
        "https://example.com/start?x=ana%40example.com", "https://example.com/start?next=%2Fbilling", "https://example.com/start?x=https%3A%2F%2Fexample.org",
        "https://example.com/start?k=Ab3dEf6hIj9kLm2nOp5q", "https://example.com/start?Ab3dEf6hIj9kLm2nOp5q",
        "https://example.com/start?id=7c9e6679-7425-40de-944b-e07fc1f90ae7", "https://example.com/start?t=Ab3dEf6hIj9kLm2nOp5qRs",
        // Mail click trackers.
        "https://click.example.com/?qs=3f2a9b1c4d5e6f708192a3b4c5d6e7f83f2a9b1c", "https://url7.example.com/ls/click?upn=u001.Ab3dEf6hIj9kLm2nOp5qRs-2B",
        "https://example.us1.list-manage.com/track/click?u=3f2a9b1c4d5e6f708192a3b4c&id=3f2a9b1c4d&e=5e6f708192",
        // After the "#".
        "https://example.com/#access_token=abc&type=recovery", "https://app.example.com/#/reset/abc", "https://app.example.com/#/start?token=abc",
        "https://files.example.com/d/plan#Ab3dEf6hIj9kLm2nOp5qRs",
        // Documents, calendars and meetings.
        "https://docs.google.com/document/d/1a/edit", "https://drive.google.com/file/d/1a/view", "https://calendar.google.com/calendar/event?eid=1",
        "https://meet.google.com/abc-defg-hij", "https://acme.sharepoint.com/:w:/s/plan", "https://teams.microsoft.com/l/meetup-join/1",
        "https://us02web.zoom.us/j/81234567890", "https://www.dropbox.com/scl/fi/1/plan.pdf", "https://www.notion.so/acme/Plan",
        "https://www.figma.com/design/1/Plan", "https://acme.atlassian.net/browse/APP-12",
        // A known wrapper around one.
        "https://www.google.com/url?q=https%3A%2F%2Fexample.com%2Fverify%3Ftoken%3Dabc&sa=D",
        "https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.com%2Fverify%3Ftoken%3Dabc&data=05&reserved=0",
        "https://eur01.safelinks.protection.outlook.com/?url=javascript%3Aalert(1)&data=Ab3dEf6hIj9kLm2nOp5qRs",
    ])
    func asksFirst(_ address: String) throws {
        #expect(SignInLink.isLikely(try #require(URL(string: address))))
    }

    @Test func aWrapperLeadsToOneSite() throws {
        func inside(_ text: String) throws -> String? { SignInLink.destination(inside: try #require(URL(string: text)))?.absoluteString }
        let wrapper = "https://eur01.safelinks.protection.outlook.com/?data=05&url="
        #expect(try inside(wrapper + "https%3A%2F%2Fexample.com%2Fa%3Fb%3Dc") == "https://example.com/a?b=c")
        #expect(try inside(wrapper + "https%3A%2F%2Fexample.com%2F&url=https%3A%2F%2Fother.example%2F") == nil)
        #expect(try inside("https://safelinks.protection.outlook.com.example/?url=https%3A%2F%2Fexample.com") == nil)
        #expect(try inside("https://example.com/?url=https%3A%2F%2Fother.example") == nil)
    }

    @Test func aUserNameInFrontOfTheSiteIsLeftOut() throws {
        func address(_ text: String) throws -> String? { ExternalLinkRouting.address(of: try #require(URL(string: text)))?.absoluteString }
        #expect(try address("https://example.com/a?b=c%20d#e") == "https://example.com/a?b=c%20d#e")
        #expect(try address("https://name@example.com/a?b=c%20d#e") == "https://example.com/a?b=c%20d#e")
        #expect(try address("https://bank.example:secret@example.com:8443/") == "https://example.com:8443/")
        #expect(try address("https://name@example.com:99999/") == nil)
        #expect(try address("ftp://name@example.com/") == nil)
        #expect(try address("file:///tmp/page") == nil)
    }
}
