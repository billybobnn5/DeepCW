import AppKit

/// The standard About panel with credits for the original DeepCW project.
enum AboutPanel {
    static func show() {
        NSApplication.shared.orderFrontStandardAboutPanel(options: [
            .credits: credits(),
        ])
    }

    private static func credits() -> NSAttributedString {
        let body = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let bold = NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 4

        let result = NSMutableAttributedString()
        func append(_ text: String, font: NSFont = body, link: String? = nil) {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]
            if let link, let url = URL(string: link) {
                attributes[.link] = url
            }
            result.append(NSAttributedString(string: text, attributes: attributes))
        }

        append("A real-time Morse code (CW) decoder powered by a neural network.\n\n")

        append("Based on DeepCW by e04\n", font: bold)
        append("The decoding method and the trained model are the work of e04. ")
        append("This app is a Swift port of web-deep-cw-decoder.\n")
        append("Original repository", link: "https://github.com/e04/web-deep-cw-decoder")
        append("  ·  ")
        append("deepcw.cc", link: "https://deepcw.cc/")
        append("  ·  ")
        append("DeepCW Engine", link: "https://github.com/e04/deepcw-engine")
        append("\n\n")

        append("Third-party software\n", font: bold)
        append("ONNX Runtime", link: "https://github.com/microsoft/onnxruntime")
        append(" © Microsoft, MIT License.\n\n")

        append("macOS port by Peter B Marks, with Claude Code.")
        return result
    }
}
