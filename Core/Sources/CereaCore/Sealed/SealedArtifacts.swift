import Foundation

/// The pages that draw artifacts in the sealed view, as the web's `previewSrcdoc.ts` and
/// `slides/srcdoc.ts` build them. Libraries come from the public sites the policy allows for scripts
/// (`SealedPolicy.scriptHosts`), in the versions the web interface uses; nothing else loads.
extension SealedDocuments {
    static let tailwind = "https://cdn.tailwindcss.com"
    static let react = "https://unpkg.com/react@18/umd/react.production.min.js"
    static let reactDOM = "https://unpkg.com/react-dom@18/umd/react-dom.production.min.js"
    static let babel = "https://unpkg.com/@babel/standalone@7/babel.min.js"
    static let mermaid = "https://cdn.jsdelivr.net/npm/mermaid@11.17.2/dist/mermaid.min.js"
    static let reveal = "https://cdn.jsdelivr.net/npm/reveal.js@5.2.1/dist/reveal.js"
    static let revealMarkdown = "https://cdn.jsdelivr.net/npm/reveal.js@5.2.1/plugin/markdown/markdown.js"
    static let katex = "https://cdn.jsdelivr.net/npm/katex@0.16.47/dist/katex.min.js"
    static let highlight = "https://cdn.jsdelivr.net/npm/@highlightjs/cdn-assets@11.11.1/highlight.min.js"

    private static func script(_ address: String, shared: Bool = false) -> String {
        // `shared`: fetched with CORS, so that the errors thrown in it are told and not muted.
        "<script \(shared ? "crossorigin " : "")src=\"\(address)\"></script>"
    }

    private static func head(_ rest: String) -> String {
        "<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">" + rest
    }

    /// An error of a page, shown in it as text.
    private static let failure = """
    function fail(message) {
      var root = document.getElementById("artifact-root");
      var pre = document.createElement("pre");
      pre.style.cssText = "color:#b91c1c;font:12px/1.5 ui-monospace,monospace;white-space:pre-wrap;padding:16px;margin:0";
      pre.textContent = String(message);
      root.innerHTML = "";
      root.appendChild(pre);
      // Raised again, so that it counts as an error of the page.
      setTimeout(function () { throw new Error(message); }, 0);
    }
    """

    /// An SVG on a white page: SVGs are mostly drawn for one.
    public static func svg(_ source: String) -> String {
        var text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        for pattern in [#"^<\?xml[^>]*>\s*"#, #"^<!doctype[^>]*>\s*"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return head("<style>html { background: #fff; }</style></head><body>") + text + "</body></html>"
    }

    public static func mermaid(_ source: String) -> String {
        head("""
        <style>html, body { margin: 0; min-height: 100%; background: #fff; }
        #artifact-root { display: flex; align-items: center; justify-content: center; min-height: 100vh; padding: 16px; box-sizing: border-box; }
        #artifact-root svg { max-width: 100%; height: auto; }</style></head><body><div id="artifact-root"></div>
        \(script(mermaid))
        <script>(async function () {
        \(failure)
        try {
          mermaid.initialize({ startOnLoad: false, securityLevel: "strict", theme: "neutral" });
          var drawn = await mermaid.render("artifact-diagram", \(scriptString(source)));
          document.getElementById("artifact-root").innerHTML = drawn.svg;
          window.__drawn = true;
        } catch (e) { fail((e && e.message) || e); window.__drawn = false; }
        })();</script></body></html>
        """)
    }

    private static let hooks = ["useState", "useEffect", "useMemo", "useCallback", "useRef", "useReducer", "useContext",
                                "useLayoutEffect", "useId", "useTransition", "useDeferredValue", "useSyncExternalStore",
                                "useImperativeHandle", "Fragment", "createContext", "memo", "forwardRef"]
        .map { "var \($0) = React.\($0);" }.joined(separator: " ")

    /// One component: compiled in the page, imports taken out, its default export drawn.
    public static func react(_ source: String) -> String {
        head("""
        \(script(tailwind))\(script(react, shared: true))\(script(reactDOM, shared: true))\(script(babel))
        <style>html, body { margin: 0; min-height: 100%; background: #fff; }</style></head><body><div id="artifact-root"></div>
        <script>(function () {
        \(failure)
        try {
          var prepared = \(scriptString(source))
            .replace(/^[ \\t]*import[^\\n]*$/gm, "")
            .replace(/^[ \\t]*export\\s+\\{[^}]*\\}\\s*;?[ \\t]*$/gm, "")
            .replace(/\\bexport\\s+default\\s+/, "window.__artifactDefault = ")
            .replace(/^([ \\t]*)export\\s+(const|let|var|function|class)/gm, "$1$2");
          var compiled = Babel.transform(prepared, { filename: "artifact.tsx",
            presets: [["react"], ["typescript", { isTSX: true, allExtensions: true }]] }).code;
          (0, eval)(\(scriptString(hooks)) + "\\n" + compiled);
          var Component = window.__artifactDefault;
          if (typeof Component === "undefined" || Component === null) {
            fail("No default export found. The artifact must use export default for its component.");
            return;
          }
          ReactDOM.createRoot(document.getElementById("artifact-root")).render(React.createElement(Component));
        } catch (e) { fail((e && e.message) || e); }
        })();</script></body></html>
        """)
    }

    // MARK: Slides

    private struct Look { var background: String, text: String, heading: String, muted: String, accent: String, surface: String, dark: Bool }

    private static let looks: [String: Look] = [
        "cerea": Look(background: "#ffffff", text: "#1f2937", heading: "#111827", muted: "#6b7280", accent: "#7008e7", surface: "#f3f4f6", dark: false),
        "cerea-dark": Look(background: "#111827", text: "#e5e7eb", heading: "#ffffff", muted: "#9ca3af", accent: "#a78bfa", surface: "#1f2937", dark: true),
        // reveal.js's own themes, by their colours.
        "white": Look(background: "#ffffff", text: "#222222", heading: "#222222", muted: "#777777", accent: "#2a76dd", surface: "#f0f0f0", dark: false),
        "black": Look(background: "#191919", text: "#ffffff", heading: "#ffffff", muted: "#aaaaaa", accent: "#42affa", surface: "#2b2b2b", dark: true),
        "simple": Look(background: "#ffffff", text: "#000000", heading: "#000000", muted: "#777777", accent: "#00008b", surface: "#f0f0f0", dark: false),
        "moon": Look(background: "#002b36", text: "#93a1a1", heading: "#eee8d5", muted: "#657b83", accent: "#268bd2", surface: "#073642", dark: true),
        "solarized": Look(background: "#fdf6e3", text: "#657b83", heading: "#586e75", muted: "#93a1a1", accent: "#268bd2", surface: "#eee8d5", dark: false),
        "dracula": Look(background: "#282a36", text: "#f8f8f2", heading: "#bd93f9", muted: "#6272a4", accent: "#8be9fd", surface: "#44475a", dark: true),
    ]

    private static func readableOn(_ hex: String) -> String {
        let n = Int(hex.dropFirst(), radix: 16) ?? 0
        let lin = [(n >> 16) & 255, (n >> 8) & 255, n & 255].map { c -> Double in
            let s = Double(c) / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2] > 0.4 ? "#111111" : "#ffffff"
    }

    /// The deck's own choices, then the organisation's, then the theme's; fixed declarations only.
    static func variables(_ deck: Deck, logo: String?) -> String {
        let accent = deck.accent ?? "#7008e7"
        let font = Deck.fonts[deck.font ?? "sans"] ?? ""
        var out = ["--brand-accent:\(accent)", "--brand-on-accent:\(readableOn(accent))", "--brand-font:\(font)"]
        if let logo { out.append("--brand-logo-url:url(\"\(logo)\")") }
        if let theme = deck.theme, let look = looks[theme] {
            let mono = Deck.fonts["mono"] ?? ""
            let linked = deck.accent ?? look.accent
            out += ["--r-background-color:\(look.background)", "--r-main-color:\(look.text)", "--r-heading-color:\(look.heading)",
                    "--r-code-font:\(mono)", "--r-main-font:\(font)", "--r-heading-font:\(font)", "--cerea-accent:\(linked)",
                    "--cerea-muted:\(look.muted)", "--cerea-surface:\(look.surface)", "--r-link-color:\(linked)",
                    "color-scheme:\(look.dark ? "dark" : "light")"]
        }
        return ":root{" + out.joined(separator: ";") + "}"
    }

    /// What reveal.js needs of its own stylesheet to place slides: that sheet is not loaded.
    private static let revealBase = """
    *{box-sizing:border-box}
    .reveal{position:relative;overflow:hidden;touch-action:pinch-zoom}
    .reveal .slides{position:absolute;width:100%;height:100%;inset:0;margin:auto;pointer-events:none;overflow:visible;z-index:1}
    .reveal .slides>section,.reveal .slides>section>section{display:none;position:absolute;width:100%;pointer-events:auto;z-index:10}
    .reveal .slides>section.present,.reveal .slides>section>section.present{display:block;z-index:11}
    .reveal .slides>section.stack{height:100%;padding:0}
    .reveal .slides>section.past,.reveal .slides>section.future,.reveal .slides>section>section.past,.reveal .slides>section>section.future{opacity:0;visibility:hidden}
    .reveal .fragment{opacity:0;visibility:hidden}.reveal .fragment.visible{opacity:1;visibility:visible}
    .reveal.overview .slides section{display:block!important;opacity:1!important;visibility:visible!important;height:720px;cursor:pointer;outline:8px solid rgba(127,127,127,.3)}
    .reveal.overview .slides section.present{outline-color:var(--cerea-accent)}
    .reveal.overview .slides>section.stack{outline:0}
    .reveal .progress{position:absolute;display:block;height:4px;width:100%;bottom:0;left:0;z-index:20}
    .reveal .progress span{display:block;height:100%;width:100%;background:currentColor;transform-origin:0 0;transform:scaleX(0)}
    .reveal .speaker-notes,.reveal .backgrounds .slide-background:not(.present){display:none}
    .reveal>.backgrounds{position:absolute;inset:0}.reveal>.backgrounds .slide-background,.reveal>.backgrounds .slide-background-content{position:absolute;inset:0;background-position:center;background-size:cover}
    .cerea-bar{position:fixed;right:10px;top:10px;z-index:40;display:flex;gap:6px;align-items:center;font:12px system-ui,sans-serif;background:rgba(17,20,28,.7);color:#fff;border-radius:8px;padding:3px 6px;opacity:.35}
    .cerea-bar:hover,.cerea-bar:focus-within{opacity:1}
    .cerea-bar button{font:inherit;background:none;border:0;color:inherit;cursor:pointer;padding:3px 7px;border-radius:5px}
    .cerea-bar button:hover{background:rgba(255,255,255,.2)}
    math[display="block"]{margin:.4em 0}
    """

    /// Formulas are set aside before the Markdown is read and put back as MathML, which needs no
    /// stylesheet; code is coloured; the counter, the arrows and the notes are the page's own.
    private static func runtime(markdown: Bool) -> String {
        """
        (function () {
          var MD = \(markdown);
          var formulas = [];
          var MATH = /(```[\\s\\S]*?```|~~~[\\s\\S]*?~~~|`[^`\\n]*`)|\\\\\\$|\\$\\$([\\s\\S]+?)\\$\\$|\\\\\\[([\\s\\S]+?)\\\\\\]|\\\\\\(([\\s\\S]+?)\\\\\\)|\\$(?!\\s)([^$\\n]+?)(?<!\\s)\\$(?!\\d)/g;
          function setAside(text) {
            return text.replace(MATH, function (raw, code, dd, br, par, one) {
              if (code !== undefined || raw === "\\\\$") return raw;
              var display = dd !== undefined || br !== undefined;
              var tex = dd !== undefined ? dd : br !== undefined ? br : par !== undefined ? par : one;
              formulas.push({ tex: tex, display: display, raw: raw });
              return "@@M" + (formulas.length - 1) + "@@";
            });
          }
          function putBack() {
            var walker = document.createTreeWalker(document.querySelector(".reveal .slides"), NodeFilter.SHOW_TEXT);
            var nodes = [], node;
            while ((node = walker.nextNode())) if (node.nodeValue.indexOf("@@M") >= 0) nodes.push(node);
            nodes.forEach(function (text) {
              var pieces = text.nodeValue.split(/@@M(\\d+)@@/);
              var out = document.createDocumentFragment();
              pieces.forEach(function (piece, i) {
                if (i % 2 === 0) { out.appendChild(document.createTextNode(piece)); return; }
                var f = formulas[Number(piece)];
                var span = document.createElement("span");
                if (window.katex && f && !text.parentNode.closest("pre,code")) {
                  span.innerHTML = katex.renderToString(f.tex, { displayMode: f.display, output: "mathml", throwOnError: false, trust: false, maxExpand: 1000 });
                } else { span.textContent = f ? f.raw : ""; }
                out.appendChild(span);
              });
              text.parentNode.replaceChild(out, text);
            });
          }
          if (MD) { var area = document.querySelector("textarea"); area.textContent = setAside(area.textContent); }
          else {
            var walk = document.createTreeWalker(document.querySelector(".reveal .slides"), NodeFilter.SHOW_TEXT);
            var found = [], n;
            while ((n = walk.nextNode())) if (!n.parentNode.closest("pre,code,style,script")) found.push(n);
            found.forEach(function (t) { t.nodeValue = setAside(t.nodeValue); });
          }
          var deck = new Reveal({ plugins: MD ? [RevealMarkdown] : [], width: 1280, height: 720, margin: MD ? 0.04 : 0,
            minScale: 0.1, maxScale: 2, center: MD, hash: false, history: false, controls: false, progress: true,
            transition: "none", backgroundTransition: "none", mouseWheel: false, respondToHashChanges: false,
            scrollActivationWidth: null, view: null, help: false });
          window.__deck = deck;
          var notes = document.querySelector(".cerea-notes"), count = document.getElementById("cerea-count"), open = false;
          function leaves() {
            var out = [];
            document.querySelectorAll(".reveal .slides > section").forEach(function (top, h) {
              var kids = top.querySelectorAll(":scope > section");
              if (kids.length) kids.forEach(function (_, v) { out.push([h, v]); }); else out.push([h, 0]);
            });
            return out;
          }
          function show() {
            var list = leaves(), at = deck.getIndices(), index = 0;
            list.forEach(function (p, i) { if (p[0] === at.h && p[1] === (at.v || 0)) index = i; });
            count.textContent = (index + 1) + " / " + list.length;
            var slide = deck.getCurrentSlide(), aside = slide && slide.querySelector("aside.notes");
            var text = aside ? aside.textContent.trim() : "";
            notes.textContent = text;
            notes.hidden = !(open && text);
          }
          function toggle() { open = !open; show(); }
          document.getElementById("cerea-prev").addEventListener("click", function () { deck.prev(); });
          document.getElementById("cerea-next").addEventListener("click", function () { deck.next(); });
          document.getElementById("cerea-overview").addEventListener("click", function () { deck.toggleOverview(); });
          document.getElementById("cerea-notes").addEventListener("click", toggle);
          window.addEventListener("keydown", function (e) { if (!e.metaKey && !e.ctrlKey && !e.altKey && (e.key === "n" || e.key === "N")) toggle(); });
          deck.initialize().then(function () {
            if (window.hljs) document.querySelectorAll(".reveal pre code").forEach(function (code) { hljs.highlightElement(code); });
            putBack();
            deck.layout();
            ["slidechanged", "fragmentshown", "fragmenthidden"].forEach(function (name) { deck.on(name, show); });
            show();
          });
        })();
        """
    }

    /// The labels of the page's own buttons, in the app's words.
    public struct SlideLabels: Sendable {
        public var previous: String, next: String, overview: String, notes: String
        public init(previous: String, next: String, overview: String, notes: String) {
            self.previous = previous; self.next = next; self.overview = overview; self.notes = notes
        }
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// `logo`: a `data:` address for a deck that names a file.
    public static func slides(_ source: String, labels: SlideLabels, logo: String? = nil) -> String {
        let deck = Deck.parse(source)
        // Only a data address can show; the deck's own, else what was found for its name.
        let mark = [deck.logo, logo].compactMap { $0.flatMap(Deck.logoName) }.first { $0.hasPrefix("data:") }
        let slides = deck.isHTML ? "<div class=\"slides\">\n\(deck.body)\n</div>"
            : "<div class=\"slides md\"><section data-markdown data-separator=\"\\r?\\n---[ \\t]*\\r?\\n\" data-separator-notes=\"^Note:\"><textarea data-template>"
                + escaped(Deck.expandColumns(deck.body)) + "</textarea></section></div>"
        let image = deck.isHTML ? "" : mark.map { "<img class=\"cerea-logo\" alt=\"\" src=\"\($0)\">" } ?? ""
        let button = { (id: String, label: String, glyph: String) in
            "<button id=\"cerea-\(id)\" title=\"\(escaped(label))\" aria-label=\"\(escaped(label))\">\(glyph)</button>"
        }
        // reveal.js's own themes are colours here: their sheets are not loaded either.
        let theme = switch deck.theme {
        case nil: ""
        case "cerea", "cerea-dark": SlideSheets.cerea
        default: SlideSheets.cerea + ".reveal h1,.reveal h2,.reveal h3{font-weight:700}"
        }
        return head("""
        <style>\(revealBase)</style>
        <style>\(SlideSheets.neutral)</style>
        <style>\(theme)</style>
        <style>\(variables(deck, logo: mark))</style>
        <style>\(SlideSheets.base)</style>
        </head><body>
        <div class="reveal">\(slides)\(image)<div class="cerea-notes" hidden></div></div>
        <div class="cerea-bar">\(button("prev", labels.previous, "‹"))<span id="cerea-count"></span>\(button("next", labels.next, "›"))\(button("overview", labels.overview, "▦"))\(button("notes", labels.notes, "✎"))</div>
        \(script(reveal))\(script(revealMarkdown))\(script(katex))\(script(highlight))
        <script>\(runtime(markdown: !deck.isHTML))</script>
        </body></html>
        """)
    }
}
