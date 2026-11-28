import SwiftUI
import AppCore
#if canImport(WebKit)
import WebKit
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Structured Markdown AST Blocks (Headings, Paragraphs, Code, Tables, LaTeX Math, Quotes)

public enum MarkdownBlock: Identifiable, Equatable {
    case heading(id: Int, level: Int, text: String)
    case paragraph(id: Int, text: String)
    case codeBlock(id: Int, language: String, code: String)
    case table(id: Int, headers: [String], rows: [[String]])
    case mathBlock(id: Int, formula: String)
    case blockquote(id: Int, text: String)
    case bulletList(id: Int, items: [String], ordered: Bool)

    public var id: Int {
        switch self {
        case .heading(let id, _, _),
             .paragraph(let id, _),
             .codeBlock(let id, _, _),
             .table(let id, _, _),
             .mathBlock(let id, _),
             .blockquote(let id, _),
             .bulletList(let id, _, _):
            return id
        }
    }
}

public enum RichMarkdownParser {
    public static func parse(_ raw: String) -> [MarkdownBlock] {
        guard !raw.isEmpty else { return [] }
        let lines = raw.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var nextID = 1
        var i = 0

        func allocID() -> Int {
            defer { nextID += 1 }
            return nextID
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 1. Fenced Code Block ```lang
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                i += 1
                var codeLines: [String] = []
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(id: allocID(), language: lang, code: codeLines.joined(separator: "\n")))
                continue
            }

            // 2. Display Math Block $$ ... $$ or \[ ... \]
            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") {
                let closing = trimmed.hasPrefix("$$") ? "$$" : "\\]"
                if trimmed.count > 4 && trimmed.hasSuffix(closing) {
                    let inner = String(trimmed.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
                    blocks.append(.mathBlock(id: allocID(), formula: inner))
                    i += 1
                    continue
                }
                var mathLines: [String] = []
                let firstRemainder = String(trimmed.dropFirst(2))
                if !firstRemainder.isEmpty { mathLines.append(firstRemainder) }
                i += 1
                while i < lines.count {
                    let l = lines[i].trimmingCharacters(in: .whitespaces)
                    if let endRange = l.range(of: closing) {
                        let before = String(l[..<endRange.lowerBound])
                        if !before.isEmpty { mathLines.append(before) }
                        i += 1
                        break
                    }
                    mathLines.append(lines[i])
                    i += 1
                }
                blocks.append(.mathBlock(id: allocID(), formula: mathLines.joined(separator: "\n")))
                continue
            }

            // 3. Markdown Pipe Table
            if trimmed.hasPrefix("|"),
               i + 1 < lines.count,
               isTableSeparatorLine(lines[i + 1]) {
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(splitTableRow(lines[i]))
                    i += 1
                }
                blocks.append(.table(id: allocID(), headers: headers, rows: rows))
                continue
            }

            // 4. Headings # .. ####
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix(while: { $0 == "#" })
                let level = hashes.count
                if level <= 4, trimmed.dropFirst(level).first == " " {
                    let title = String(trimmed.dropFirst(level + 1))
                    blocks.append(.heading(id: allocID(), level: level, text: title))
                    i += 1
                    continue
                }
            }

            // 5. Blockquotes >
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    let q = lines[i].trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces)
                    quoteLines.append(q)
                    i += 1
                }
                blocks.append(.blockquote(id: allocID(), text: quoteLines.joined(separator: "\n")))
                continue
            }

            // 6. Unordered / Ordered Lists
            if isBulletItem(trimmed) || isOrderedItem(trimmed) {
                let ordered = isOrderedItem(trimmed)
                var listItems: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if ordered && isOrderedItem(t) {
                        if let dotIdx = t.firstIndex(of: ".") {
                            listItems.append(String(t[t.index(after: dotIdx)...]).trimmingCharacters(in: .whitespaces))
                        }
                        i += 1
                    } else if !ordered && isBulletItem(t) {
                        listItems.append(String(t.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.bulletList(id: allocID(), items: listItems, ordered: ordered))
                continue
            }

            // 7. Standard Paragraph
            var paraLines: [String] = []
            while i < lines.count {
                let t = lines[i].trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.hasPrefix("```") || t.hasPrefix("#") || t.hasPrefix(">") || t.hasPrefix("$$") || t.hasPrefix("\\[") || isBulletItem(t) || isOrderedItem(t) {
                    break
                }
                if t.hasPrefix("|") && i + 1 < lines.count && isTableSeparatorLine(lines[i + 1]) {
                    break
                }
                paraLines.append(lines[i])
                i += 1
            }
            if !paraLines.isEmpty {
                blocks.append(.paragraph(id: allocID(), text: paraLines.joined(separator: "\n")))
            } else {
                i += 1
            }
        }

        return blocks
    }

    private static func isBulletItem(_ s: String) -> Bool {
        s.hasPrefix("- ") || s.hasPrefix("* ") || s.hasPrefix("• ")
    }

    private static func isOrderedItem(_ s: String) -> Bool {
        guard let dot = s.firstIndex(of: ".") else { return false }
        let prefix = s[..<dot]
        guard !prefix.isEmpty, prefix.allSatisfy(\.isNumber) else { return false }
        let after = s.index(after: dot)
        return after < s.endIndex && s[after] == " "
    }

    private static func isTableSeparatorLine(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") && trimmed.contains("-") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func splitTableRow(_ row: String) -> [String] {
        var trimmed = row.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

// MARK: - LaTeX to Readable Mathematical Unicode Converter

public enum MathTypographyFormatter {
    public static func prettify(_ rawLatex: String) -> String {
        var s = rawLatex
            .replacingOccurrences(of: "\\(", with: "")
            .replacingOccurrences(of: "\\)", with: "")
        let symbols: [(String, String)] = [
            ("\\alpha", "α"), ("\\beta", "β"), ("\\gamma", "γ"), ("\\delta", "δ"),
            ("\\epsilon", "ε"), ("\\theta", "θ"), ("\\lambda", "λ"), ("\\mu", "μ"),
            ("\\pi", "π"), ("\\sigma", "σ"), ("\\tau", "τ"), ("\\phi", "φ"),
            ("\\omega", "ω"), ("\\Delta", "Δ"), ("\\Sigma", "Σ"), ("\\Omega", "Ω"),
            ("\\infty", "∞"), ("\\approx", "≈"), ("\\neq", "≠"), ("\\leq", "≤"),
            ("\\geq", "≥"), ("\\pm", "±"), ("\\times", "×"), ("\\cdot", "·"),
            ("\\div", "÷"), ("\\rightarrow", "→"), ("\\Rightarrow", "⇒"),
            ("\\leftarrow", "←"), ("\\leftrightarrow", "↔"), ("\\forall", "∀"),
            ("\\exists", "∃"), ("\\in", "∈"), ("\\notin", "∉"), ("\\subset", "⊂"),
            ("\\cup", "∪"), ("\\cap", "∩"), ("\\sum", "∑"), ("\\prod", "∏"),
            ("\\int", "∫"), ("\\partial", "∂"), ("\\nabla", "∇"), ("\\sqrt", "√"),
            ("^2", "²"), ("^3", "³"), ("^n", "ⁿ")
        ]
        for (k, v) in symbols {
            s = s.replacingOccurrences(of: k, with: v)
        }
        // Simplify \frac{a}{b} -> (a)/(b)
        while let fracRange = s.range(of: "\\frac{") {
            let after = s[fracRange.upperBound...]
            guard let closeNum = after.firstIndex(of: "}") else { break }
            let num = String(after[..<closeNum])
            let rest = after[after.index(after: closeNum)...]
            guard rest.hasPrefix("{"),
                  let closeDen = rest.dropFirst().firstIndex(of: "}") else { break }
            let den = String(rest.dropFirst()[..<closeDen])
            let fullEnd = rest.index(after: closeDen)
            s.replaceSubrange(fracRange.lowerBound..<fullEnd, with: "(\(num))⁄(\(den))")
        }
        return s.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")
    }
}

// MARK: - Syntax Highlighter for Code Blocks

public enum CodeSyntaxHighlighter {
    private static let keywords: Set<String> = [
        "func", "let", "var", "struct", "class", "enum", "protocol", "extension", "import",
        "return", "if", "else", "guard", "switch", "case", "default", "for", "while", "in",
        "async", "await", "throws", "try", "catch", "public", "private", "final", "static",
        "init", "self", "nil", "true", "false", "def", "from", "lambda", "yield", "with",
        "const", "function", "export", "interface", "type", "void", "int", "double", "float",
        "auto", "namespace", "template", "typename", "SELECT", "FROM", "WHERE", "INSERT", "JOIN"
    ]

    public static func highlight(_ code: String) -> AttributedString {
        var result = AttributedString(code)
        result.font = .system(size: 13.5, weight: .regular, design: .monospaced)

        let nsString = code as NSString
        let fullRange = NSRange(location: 0, length: nsString.length)

        // Highlight keywords
        if let wordRegex = try? NSRegularExpression(pattern: "\\b[A-Za-z_][A-Za-z0-9_]*\\b") {
            for match in wordRegex.matches(in: code, range: fullRange) {
                let word = nsString.substring(with: match.range)
                if keywords.contains(word) {
                    if let swiftRange = Range(match.range, in: code),
                       let attrRange = Range(swiftRange, in: result) {
                        result[attrRange].foregroundColor = Color(red: 0.78, green: 0.42, blue: 0.96)
                    }
                } else if let first = word.first, first.isUppercase {
                    if let swiftRange = Range(match.range, in: code),
                       let attrRange = Range(swiftRange, in: result) {
                        result[attrRange].foregroundColor = Color(red: 0.25, green: 0.68, blue: 0.92)
                    }
                }
            }
        }

        // Highlight string literals
        if let strRegex = try? NSRegularExpression(pattern: "\"([^\"\\\\]|\\\\.)*\"|'([^'\\\\]|\\\\.)*'") {
            for match in strRegex.matches(in: code, range: fullRange) {
                if let swiftRange = Range(match.range, in: code),
                   let attrRange = Range(swiftRange, in: result) {
                    result[attrRange].foregroundColor = Color(red: 0.36, green: 0.78, blue: 0.48)
                }
            }
        }

        // Highlight single-line comments (// and #)
        if let commentRegex = try? NSRegularExpression(pattern: "(//|#).*$", options: [.anchorsMatchLines]) {
            for match in commentRegex.matches(in: code, range: fullRange) {
                if let swiftRange = Range(match.range, in: code),
                   let attrRange = Range(swiftRange, in: result) {
                    result[attrRange].foregroundColor = .secondary
                }
            }
        }

        return result
    }
}

// MARK: - SwiftUI Rich Markdown View

public struct RichMarkdownView: View {
    public let markdown: String
    public let language: AppLanguage
    public var onCopied: (() -> Void)?

    public init(markdown: String, language: AppLanguage, onCopied: (() -> Void)? = nil) {
        self.markdown = markdown
        self.language = language
        self.onCopied = onCopied
    }

    public var body: some View {
        let blocks = RichMarkdownParser.parse(markdown)
        VStack(alignment: .leading, spacing: 11) {
            ForEach(blocks) { block in
                switch block {
                case .heading(_, let level, let text):
                    Text(inlineAttributed(text))
                        .font(.system(size: headingSize(level), weight: .bold))
                        .padding(.top, level <= 2 ? 4 : 1)

                case .paragraph(_, let text):
                    Text(inlineAttributed(text))
                        .font(.system(size: 16))
                        .lineSpacing(4)
                        .textSelection(.enabled)

                case .codeBlock(_, let lang, let code):
                    CodeBlockCardView(languageLabel: lang, code: code, appLanguage: language, onCopied: onCopied)

                case .table(_, let headers, let rows):
                    MarkdownTableView(headers: headers, rows: rows)

                case .mathBlock(_, let formula):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(MathTypographyFormatter.prettify(formula))
                            .font(.system(size: 16.5, weight: .medium, design: .serif))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                            .textSelection(.enabled)
                    }

                case .blockquote(_, let text):
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.accentColor.opacity(0.75))
                            .frame(width: 3.5)
                        Text(inlineAttributed(text))
                            .font(.system(size: 15.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)

                case .bulletList(_, let items, let ordered):
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(ordered ? "\(idx + 1)." : "•")
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(inlineAttributed(item))
                                    .font(.system(size: 16))
                                    .lineSpacing(3)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
        }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 22
        case 2: return 19
        case 3: return 17.5
        default: return 16.5
        }
    }

    private func inlineAttributed(_ raw: String) -> AttributedString {
        let mathCleaned = raw.contains("\\") || raw.contains("^")
            ? MathTypographyFormatter.prettify(raw)
            : raw
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let parsed = try? AttributedString(markdown: mathCleaned, options: opts) {
            return parsed
        }
        return AttributedString(mathCleaned)
    }
}

public struct CodeBlockCardView: View {
    public let languageLabel: String
    public let code: String
    public let appLanguage: AppLanguage
    public var onCopied: (() -> Void)?
    @State private var justCopied = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(languageLabel.isEmpty ? "code" : languageLabel.lowercased())
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    copyToPasteboard(code)
                    justCopied = true
                    onCopied?()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                        justCopied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(justCopied ? L10n.tr(.copiedToast, language: appLanguage) : L10n.tr(.copyCode, language: appLanguage))
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(justCopied ? .green : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.06))

            ScrollView(.horizontal, showsIndicators: true) {
                Text(CodeSyntaxHighlighter.highlight(code))
                    .padding(12)
                    .textSelection(.enabled)
            }
        }
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
        )
    }
}

public struct MarkdownTableView: View {
    public let headers: [String]
    public let rows: [[String]]

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, h in
                        Text(h)
                            .font(.system(size: 13.5, weight: .semibold))
                            .frame(minWidth: 105, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                    }
                }
                .background(Color.accentColor.opacity(0.12))

                ForEach(Array(rows.enumerated()), id: \.offset) { rIdx, row in
                    Divider()
                    HStack(spacing: 0) {
                        ForEach(0..<headers.count, id: \.self) { cIdx in
                            let val = cIdx < row.count ? row[cIdx] : ""
                            Text(val)
                                .font(.system(size: 13.5))
                                .frame(minWidth: 105, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                        }
                    }
                    .background(rIdx.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.03))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
    }
}

// MARK: - WKWebView Source Reader (Used ONLY when viewing cited web pages — Section 2)

public struct SourceWebReaderSheet: View {
    public let citation: WebCitation
    @Environment(\.dismiss) private var dismiss

    public init(citation: WebCitation) {
        self.citation = citation
    }

    public var body: some View {
        NavigationStack {
            PlatformWebPageView(url: citation.url)
                .navigationTitle(citation.domain)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Link(destination: citation.url) {
                            Image(systemName: "safari")
                        }
                    }
                }
        }
    }
}

#if canImport(WebKit) && os(iOS)
private struct PlatformWebPageView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent() // Zero persistent cookies!
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.load(URLRequest(url: url))
        return webView
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#elseif canImport(WebKit) && os(macOS)
private struct PlatformWebPageView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.load(URLRequest(url: url))
        return webView
    }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
private struct PlatformWebPageView: View {
    let url: URL
    var body: some View { Text(url.absoluteString) }
}
#endif

public func copyToPasteboard(_ text: String) {
    #if canImport(UIKit)
    UIPasteboard.general.string = text
    #endif
}
