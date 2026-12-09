import Foundation
import Testing
@testable import Shelf

/// Raw bytes as `MailMessage.parse` sees them: each byte one Latin-1 character.
private func latin1(_ utf8Text: String) -> String {
    String(data: Data(utf8Text.utf8), encoding: .isoLatin1)!
}

@Suite("MIME headers and parameters")
struct MIMEHeaderTests {
    @Test func splitLowercasesNamesUnfoldsAndKeepsFirstDuplicate() {
        let raw = "From: Ann <ann@example.com>\nSubject: Hello\n  world\nReceived: first\nReceived: second\n\nBody line 1\n\nBody line 2"
        let (headers, body) = MIME.split(raw)
        #expect(headers["from"] == "Ann <ann@example.com>")
        #expect(headers["subject"] == "Hello world")
        #expect(headers["received"] == "first")
        #expect(body == "Body line 1\n\nBody line 2")
    }

    @Test func splitWithoutBody() {
        let (headers, body) = MIME.split("Subject: Only headers")
        #expect(headers["subject"] == "Only headers")
        #expect(body == "")
    }

    @Test func splitKeepsColonsInValues() {
        let (headers, _) = MIME.split("Date: Tue, 27 Oct 2026 18:00:00 +0100\n\n")
        #expect(headers["date"] == "Tue, 27 Oct 2026 18:00:00 +0100")
    }

    @Test func parametersLowercasesTypeAndUnquotes() {
        let (type, params) = MIME.parameters("Text/HTML; charset=\"UTF-8\"; format=flowed")
        #expect(type == "text/html")
        #expect(params == ["charset": "UTF-8", "format": "flowed"])
    }

    @Test func parametersDecodeRFC2231Filenames() {
        let (type, params) = MIME.parameters("attachment; filename*=utf-8''R%C3%A9sum%C3%A9.pdf")
        #expect(type == "attachment")
        #expect(params["filename"] == "Résumé.pdf")
    }

    @Test func parametersIgnorePiecesWithoutEquals() {
        let (type, params) = MIME.parameters("inline; garbage; name=a.txt")
        #expect(type == "inline")
        #expect(params == ["name": "a.txt"])
    }

    @Test func decodeHeaderBase64EncodedWord() {
        let encoded = Data("Hello Wörld".utf8).base64EncodedString()
        #expect(MIME.decodeHeader("=?UTF-8?B?\(encoded)?=") == "Hello Wörld")
    }

    @Test func decodeHeaderQuotedPrintableLatin1WithUnderscores() {
        #expect(MIME.decodeHeader("=?ISO-8859-1?Q?Gr=FC=DFe_aus_Berlin?=") == "Grüße aus Berlin")
    }

    @Test func decodeHeaderJoinsAdjacentEncodedWords() {
        #expect(MIME.decodeHeader("=?UTF-8?Q?Hello_?= =?UTF-8?Q?there?=") == "Hello there")
    }

    @Test func decodeHeaderMixesPlainTextAndEncodedWords() {
        #expect(MIME.decodeHeader("Re: =?utf-8?q?caf=C3=A9?= tomorrow") == "Re: café tomorrow")
    }

    @Test func decodeHeaderRawUTF8Bytes() {
        #expect(MIME.decodeHeader(latin1("Grüße")) == "Grüße")
    }

    @Test func decodeHeaderLeavesPlainASCIIAlone() {
        #expect(MIME.decodeHeader("Weekly report") == "Weekly report")
    }
}

@Suite("MIME bodies")
struct MIMEBodyTests {
    @Test func quotedPrintableWithSoftLineBreak() {
        #expect(MIME.decodeBody("caf=C3=A9 au =\nlait", encoding: "quoted-printable", charset: "utf-8") == "café au lait")
    }

    @Test func quotedPrintableKeepsUnderscores() {
        #expect(MIME.decodeBody("snake_case", encoding: "Quoted-Printable", charset: nil) == "snake_case")
    }

    @Test func quotedPrintableKeepsInvalidEscapes() {
        #expect(MIME.decodeBody("100% =ZZ done", encoding: "quoted-printable", charset: "utf-8") == "100% =ZZ done")
    }

    @Test func base64WithLineBreaks() {
        let encoded = Data("Grüße aus Berlin, bis morgen!".utf8).base64EncodedString(options: .lineLength64Characters)
        let wrapped = String(encoded.prefix(10)) + "\n" + String(encoded.dropFirst(10))
        #expect(MIME.decodeBody(wrapped, encoding: "BASE64", charset: "utf-8") == "Grüße aus Berlin, bis morgen!")
    }

    @Test func base64CutOffMidGroupDecodesWhatIsComplete() {
        // "SGVsbG8gd29y" is "Hello wor"; the trailing "bG" is half a group.
        #expect(MIME.decodeBody("SGVsbG8gd29ybG", encoding: "base64", charset: nil) == "Hello wor")
    }

    @Test func eightBitLatin1Charset() {
        #expect(MIME.decodeBody("Gr\u{FC}\u{DF}e", encoding: "8bit", charset: "iso-8859-1") == "Grüße")
    }

    @Test func windows1252EuroSign() {
        #expect(MIME.decodeBody("5 \u{80}", encoding: nil, charset: "windows-1252") == "5 €")
    }

    @Test func unknownCharsetFallsBackToUTF8() {
        #expect(MIME.decodeBody(latin1("naïve"), encoding: nil, charset: "x-made-up") == "naïve")
    }

    @Test func htmlToTextStripsHeadAndTagsAndDecodesEntities() {
        let html = """
        <html><head><title>T</title><style>p { color: red }</style></head>\
        <body><p>Hi&nbsp;there</p><ul><li>One</li><li>Two</li></ul>A &amp; B &#8364;<br>end</body></html>
        """
        #expect(MIME.htmlToText(html) == "Hi there\n\n• One\n\n• Two\nA & B €\nend")
    }

    @Test func htmlToTextRemovesScriptsAndCollapsesBlankLines() {
        let html = "<div>Top</div><script>\nalert('x')\n</script><br><br><br><br><P>Bottom</P>"
        // Not trimmed: MailMessage.parse trims the joined text.
        #expect(MIME.htmlToText(html) == "Top\n\nBottom\n")
    }

    @Test func htmlToTextDecodesQuotesAndApostrophes() {
        #expect(MIME.htmlToText("&quot;It&#39;s&quot; &lt;ok&gt; &apos;x&apos;") == "\"It's\" <ok> 'x'")
    }
}

@Suite("MailMessage.parse")
struct MailMessageParseTests {
    @Test func multipartPrefersPlainTextAndListsAttachments() {
        let raw = """
        From: =?UTF-8?Q?J=C3=BCrgen?= <j@example.com>\r
        To: me@example.com\r
        Subject: =?UTF-8?B?\(Data("Prüfung morgen".utf8).base64EncodedString())?=\r
        Content-Type: multipart/mixed; boundary="outer"\r
        \r
        This is a multi-part message.\r
        --outer\r
        Content-Type: multipart/alternative; boundary=inner\r
        \r
        --inner\r
        Content-Type: text/plain; charset=utf-8\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        Bis morgen, viel Gl=C3=BCck!\r
        --inner\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <p>HTML version</p>\r
        --inner--\r
        --outer\r
        Content-Type: application/pdf; name="notes.pdf"\r
        Content-Disposition: attachment; filename*=utf-8''Zusammenfassung%20%C3%BC.pdf\r
        Content-Transfer-Encoding: base64\r
        \r
        JVBERi0xLjQK\r
        --outer\r
        Content-Type: image/png\r
        \r
        iVBORw0KGgo=\r
        --outer--\r
        """
        let message = MailMessage.parse(Data(raw.utf8))
        #expect(message.headers["from"] == "Jürgen <j@example.com>")
        #expect(message.headers["subject"] == "Prüfung morgen")
        #expect(message.text == "Bis morgen, viel Glück!")
        #expect(message.attachments == ["Zusammenfassung ü.pdf", "image/png"])
    }

    @Test func htmlOnlyMessageBecomesText() {
        let raw = "Subject: News\nContent-Type: text/html; charset=utf-8\n\n<h1>Title</h1><p>Body &amp; more</p>"
        let message = MailMessage.parse(Data(raw.utf8))
        #expect(message.text == "Title\nBody & more")
        #expect(message.attachments.isEmpty)
    }

    @Test func noContentTypeIsPlainText() {
        let message = MailMessage.parse(Data("Subject: Hi\n\n  Just text.  \n".utf8))
        #expect(message.text == "Just text.")
    }

    @Test func rawLatin1MessageIsDecodedWithItsCharset() {
        var data = Data("Subject: x\nContent-Type: text/plain; charset=iso-8859-1\n\nSch".utf8)
        data.append(0xF6)  // ö in Latin-1
        data.append(contentsOf: Array("n".utf8))
        #expect(MailMessage.parse(data).text == "Schön")
    }

    @Test func summaryCollapsesWhitespaceAndCutsSnippet() {
        var message = MailMessage()
        message.id = "gmail:1:INBOX"
        message.text = "Line one\n\n   line two\t" + String(repeating: "x", count: 400)
        message.headers = ["subject": "S"]
        let summary = message.summary
        #expect(summary["id"] == "gmail:1:INBOX")
        #expect(summary["subject"] == "S")
        #expect(summary["from"] == .null)
        #expect(summary["unread"] == false)
        let snippet = summary["snippet"]?.string ?? ""
        #expect(snippet.hasPrefix("Line one line two xxx"))
        #expect(snippet.count == 300)
    }

    @Test func fullIncludesAttachments() {
        var message = MailMessage()
        message.attachments = ["a.pdf", "b.png"]
        message.threadID = "t1"
        #expect(message.full["attachments"] == ["a.pdf", "b.png"])
        #expect(message.full["thread_id"] == "t1")
    }
}

@Suite("IMAP")
struct IMAPTests {
    @Test func quoteEscapesBackslashesAndQuotes() {
        #expect(IMAPConnection.quote(#"pa"ss\word"#) == #""pa\"ss\\word""#)
        #expect(IMAPConnection.quote("plain") == "\"plain\"")
    }
}
