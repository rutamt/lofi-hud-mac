import AppKit

/// A small window that shows release notes (markdown) in the app, with up to two buttons.
/// Used both for "update available" and for "what's new" after updating.
@MainActor
final class ReleaseNotesWindow: NSObject, NSWindowDelegate {
    struct Button {
        let title: String
        let action: () -> Void
    }

    private static var current: ReleaseNotesWindow?

    private let window: NSWindow
    private var primary: Button?
    private var secondary: Button?

    static func show(title: String, subtitle: String, markdown: String?,
                     primary: Button, secondary: Button? = nil) {
        current?.window.close()
        let w = ReleaseNotesWindow(title: title, subtitle: subtitle, markdown: markdown,
                                   primary: primary, secondary: secondary)
        current = w
        w.window.center()
        NSApp.activate()
        w.window.makeKeyAndOrderFront(nil)
    }

    private init(title: String, subtitle: String, markdown: String?, primary: Button, secondary: Button?) {
        self.primary = primary
        self.secondary = secondary
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 460),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "LoFi HUD"
        window.isReleasedWhenClosed = false
        super.init()
        window.delegate = self

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 20, weight: .bold)
        let sub = NSTextField(labelWithString: subtitle)
        sub.font = .systemFont(ofSize: 12)
        sub.textColor = .secondaryLabelColor

        let text = NSTextView()
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: 0, height: 6)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textStorage?.setAttributedString(
            Self.render(markdown ?? "No release notes were published for this version."))
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let main = NSButton(title: primary.title, target: self, action: #selector(primaryTapped))
        main.bezelStyle = .rounded
        main.keyEquivalent = "\r"
        var buttons: [NSView] = [main]
        if let secondary {
            let other = NSButton(title: secondary.title, target: self, action: #selector(secondaryTapped))
            other.bezelStyle = .rounded
            other.keyEquivalent = "\u{1b}"
            buttons.insert(other, at: 0)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let row = NSStackView(views: [spacer] + buttons)
        row.spacing = 10

        let stack = NSStackView(views: [heading, sub, scroll, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(12, after: sub)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        window.contentView = content
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            row.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])
    }

    @objc private func primaryTapped() { finish(primary) }
    @objc private func secondaryTapped() { finish(secondary) }

    private func finish(_ button: Button?) {
        primary = nil
        secondary = nil
        window.close()
        button?.action()
    }

    func windowWillClose(_ notification: Notification) {
        if Self.current === self { Self.current = nil }
    }

    // MARK: Markdown rendering

    /// Headings, bullets, numbered lists, code blocks and inline bold/italic/code/links.
    static func render(_ markdown: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var inCode = false
        var lastBlank = true

        func para(indent: CGFloat = 0, hanging: CGFloat = 0, before: CGFloat = 0, after: CGFloat = 4) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.firstLineHeadIndent = indent
            p.headIndent = indent + hanging
            p.paragraphSpacingBefore = before
            p.paragraphSpacing = after
            return p
        }

        for raw in markdown.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode {
                out.append(NSAttributedString(string: raw + "\n", attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                    .foregroundColor: NSColor.labelColor,
                    .paragraphStyle: para(indent: 10),
                ]))
                continue
            }
            if line.isEmpty { lastBlank = true; continue }

            let base = NSFont.systemFont(ofSize: 13)
            if line.hasPrefix("#") {
                let level = line.prefix { $0 == "#" }.count
                let text = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                if level <= 2, text.lowercased().hasPrefix("lofi hud") { continue }  // the window title says this
                let size: CGFloat = level <= 2 ? 16 : 14
                out.append(inline(text + "\n", font: .systemFont(ofSize: size, weight: .bold),
                                  style: para(before: lastBlank && out.length > 0 ? 10 : 0, after: 4)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                out.append(inline("•\t" + line.dropFirst(2) + "\n", font: base, style: bulletStyle(prefix: "•")))
            } else if let marker = line.range(of: #"^\d+\.\s"#, options: .regularExpression) {
                let number = String(line[marker]).trimmingCharacters(in: .whitespaces)
                out.append(inline("\(number)\t" + line[marker.upperBound...] + "\n", font: base, style: bulletStyle(prefix: number)))
            } else {
                out.append(inline(line + "\n", font: base, style: para(after: 6)))
            }
            lastBlank = false
        }
        return out
    }

    private static func bulletStyle(prefix: String) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = 6
        p.headIndent = 24
        p.tabStops = [NSTextTab(textAlignment: .left, location: 24)]
        p.paragraphSpacing = 4
        return p
    }

    /// Applies inline markdown (bold, italic, code, links) on top of `font`.
    private static func inline(_ text: String, font: NSFont, style: NSParagraphStyle) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let parsed = (try? AttributedString(
            markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in parsed.runs {
            var f = font
            var traits: NSFontDescriptor.SymbolicTraits = []
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
                if intent.contains(.emphasized) { traits.insert(.italic) }
                if intent.contains(.code) {
                    f = .monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
                }
            }
            if !traits.isEmpty {
                let d = f.fontDescriptor.withSymbolicTraits(traits.union(f.fontDescriptor.symbolicTraits))
                f = NSFont(descriptor: d, size: f.pointSize) ?? f
            }
            var attrs: [NSAttributedString.Key: Any] = [
                .font: f, .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
            ]
            if let link = run.link { attrs[.link] = link }
            result.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attrs))
        }
        return result
    }
}
