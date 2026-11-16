import Foundation

let fccFeed = """
<rss version="2.0"><channel>
  <title>FCC Recent Releases</title>
  <item><title>Order & Notice</title><description>.</description><link>https://www.fcc.gov/edoc/10</link></item>
  <item><title>Proposed amendment</title><description>Open for comments &amp; replies</description><link>https://www.fcc.gov/edoc/11</link></item>
  <item><title>Duplicate</title><link>https://www.fcc.gov/edoc/11</link></item>
</channel></rss>
"""
let fcc = try RadioNewsParser.parse(Data(fccFeed.utf8), source: .fcc)
precondition(fcc.map(\.title) == ["Order & Notice", "Proposed amendment"])
precondition(fcc[0].excerpt.isEmpty && fcc[0].published == nil)
precondition(fcc[1].excerpt == "Open for comments & replies")

let arrlFeed = """
<rss version="2.0"><channel>
  <item>
    <title>ARRL News</title>
    <description><![CDATA[<p><span>Station</span>&nbsp;activity &amp; events</p>]]></description>
    <link>http://www.arrl.org/news/view/example</link>
    <pubDate>Mon, 09 Nov 2026 10:48:00 -0600</pubDate>
  </item>
  <item><title>Wrong host</title><link>https://www.arrl.org.example.net/news</link></item>
</channel></rss>
"""
let arrl = try RadioNewsParser.parse(Data(arrlFeed.utf8), source: .arrl)
precondition(arrl.count == 1 && arrl[0].excerpt == "Station activity & events")
precondition(arrl[0].url.scheme == "https" && arrl[0].published != nil)

do {
    _ = try RadioNewsParser.parse(Data("<html>Service unavailable</html>".utf8), source: .fcc)
    preconditionFailure("A server error page must not replace cached headlines")
} catch {
    precondition((error as? URLError)?.code == .cannotDecodeContentData)
}
print("PASS: FCC ampersand repair, feed order, deduplication, ARRL date and plain text, and publisher link validation")
