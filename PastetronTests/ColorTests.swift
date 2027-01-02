import AppKit
import Testing

@testable import Pastetron

@MainActor
struct ColorTests {
    @Test(
        arguments: [
            ("#FF8800", 0xFF8800, 1),
            ("#ff8800", 0xFF8800, 1),
            (" \n#FF8800\t", 0xFF8800, 1),
            ("#123456", 0x123456, 1),
            ("#FF880080", 0xFF8800, 128.0 / 255),
            ("#F80", 0xFF8800, 1),
            ("#12a", 0x1122AA, 1),
            ("#000", 0x000000, 1),
            ("#333", 0x333333, 1),
            ("rgb(255, 136, 0)", 0xFF8800, 1),
            ("RGB(255,136,0)", 0xFF8800, 1),
            ("rgb( 255 136 0 )", 0xFF8800, 1),
            ("rgb(100% 0% 50%)", 0xFF0080, 1),
            ("rgb(255 136 0 / 50%)", 0xFF8800, 0.5),
            ("rgb(255 136 0/.5)", 0xFF8800, 0.5),
            ("rgba(255, 136, 0, 0.25)", 0xFF8800, 0.25),
            ("rgb(300, -5, 0)", 0xFF0000, 1),
            ("hsl(32, 100%, 50%)", 0xFF8800, 1),
            ("hsl(32 100% 50%)", 0xFF8800, 1),
            ("hsl(-120deg 100% 50%)", 0x0000FF, 1),
            ("hsl(0.5turn 100% 25%)", 0x008080, 1),
            ("hsl(200grad 100% 25%)", 0x008080, 1),
            ("hsl(3.14159265rad 100% 50%)", 0x00FFFF, 1),
            ("hsl(none 0% 50%)", 0x808080, 1),
            ("hsla(120, 100%, 50%, 50%)", 0x00FF00, 0.5),
            ("oklch(1 0 0)", 0xFFFFFF, 1),
            ("oklch(0% 0 0)", 0x000000, 1),
            ("oklch(0.62796 0.25768 29.234)", 0xFF0000, 1),
            ("oklch(62.796% 64.42% 29.234deg / 0.5)", 0xFF0000, 0.5),
            ("oklch(0.45201 0.31321 264.052)", 0x0000FF, 1),
        ] as [(String, Int, Double)])
    func recognizesColorCodes(text: String, hex: Int, opacity: Double) throws {
        let code = try #require(ColorCode(text))
        #expect(code.color.hex == hex)
        #expect(code.opacity == opacity)
    }

    @Test(arguments: [
        "", "#", "#123", "#100", "#330", "#FF88", "#FF880", "#FF88000", "#GG8800", "#+F8800", "#ＦＦ８８００", "FF8800",
        "0xFF8800", "orange",
        "see #FF8800", "#FF8800 #FF8800", "color: #FF8800;",
        "rgb()", "rgb(1, 2)", "rgb(1, 2, 3, 4, 5)", "rgb(1 2 3 4)", "rgb(1 2 3 /)", "rgb(1 2 3 / 1 / 1)",
        "rgb(1, 2,, 3)", "rgb(1, 2, 3 / 1)", "rgb(r, g, b)", "rgb(nan 0 0)", "rgb(0x10 0 0)", "rgb(1e999 0 0)",
        "rgb(1, 2, 3", "rgb (1, 2, 3)", "rgb(1, 2, 3))",
        "hsl(10% 10% 10%)", "oklch(0.7, 0.1, 60)", "lab(50% 40 59)", "hwb(194 0% 0%)",
        "#FF8800" + String(repeating: " ", count: 1000),
    ])
    func leavesOtherTextAlone(text: String) {
        #expect(ColorCode(text) == nil)
    }

    @Test func colorsAreATypeOfTheirOwn() {
        func typeName(_ content: CapturedContent) -> String {
            ClipboardItem(content: content, sourceApp: nil, copiedAt: .now).typeName
        }
        #expect(typeName(CapturedContent(text: "#FF8800")) == "Color")
        // Code editors add formatting to what they copy.
        #expect(typeName(CapturedContent(text: "#FF8800", html: Data("<b>#FF8800</b>".utf8))) == "Color")
        #expect(typeName(CapturedContent(text: "#FF8800", urlString: "https://example.com")) == "Link")
        #expect(typeName(CapturedContent(text: "#123")) == "Text")
    }

    @Test func colorsAreRecordedOnceAndCopiedBackUnchanged() throws {
        let environment = try TestEnvironment()
        for text in [" #ff8800\n", "other", " #ff8800\n"] {
            environment.copy([.string: text])
            environment.monitor.check()
        }
        let items = try environment.items()
        #expect(items.map(\.text) == [" #ff8800\n", "other"])
        #expect(items.map(\.typeName) == ["Color", "Text"])

        environment.monitor.copy(items[0])
        #expect(environment.pasteboard.string(forType: .string) == " #ff8800\n")
    }
}
