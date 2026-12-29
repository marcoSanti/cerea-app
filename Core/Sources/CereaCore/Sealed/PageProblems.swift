import Foundation

/// The errors a page of the assistant's raised, and the message that asks for a fix, as the web
/// interface words it (`previewSrcdoc.ts`). What a page says about itself is text it chose: it is
/// kept short, never drawn as anything but text, shown to the user before it goes, and never sent by
/// itself.
public struct PageProblems: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var message: String
        public var stack: String?
        public var count: Int
    }

    public static let maxDistinct = 20
    public static let maxRepeats = 999
    static let maxFieldCharacters = 4000
    static let maxListed = 5
    static let maxStackLines = 5
    static let maxErrorCharacters = 700
    /// What one message of the page may weigh before it is read at all.
    static let maxPayloadBytes = 40_000

    public private(set) var entries: [Entry] = []
    public init() {}
    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }

    /// Takes one report of the page's watch script. False when nothing changed.
    @discardableResult
    public mutating func capture(report: String) -> Bool {
        guard report.utf8.count <= Self.maxPayloadBytes,
              let found = try? JSONSerialization.jsonObject(with: Data(report.utf8)) as? [String: Any] else { return false }
        return capture(message: found["message"] as? String ?? "Error", stack: found["stack"] as? String)
    }

    @discardableResult
    public mutating func capture(message: String, stack: String? = nil) -> Bool {
        let message = Self.clean(message), stack = stack.map(Self.clean).flatMap { $0.isEmpty ? nil : $0 }
        if let at = entries.firstIndex(where: { $0.message == message && $0.stack == stack }) {
            guard entries[at].count < Self.maxRepeats else { return false }
            entries[at].count += 1
            return true
        }
        guard entries.count < Self.maxDistinct else { return false }
        entries.append(Entry(message: message, stack: stack, count: 1))
        return true
    }

    /// Text only: no control characters or those that reorder or hide text, and no longer than a field.
    private static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(maxFieldCharacters) {
            switch scalar.properties.generalCategory {
            case .control: if scalar == "\n" || scalar == "\t" { out.append(scalar) }
            case .format, .privateUse, .lineSeparator, .paragraphSeparator: continue
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    private static func rendered(_ entry: Entry) -> String {
        let shown = entry.count >= maxRepeats ? "\(maxRepeats)+" : String(entry.count)
        let times = entry.count > 1 ? " (repeated \(shown) times)" : ""
        let stack = entry.stack?.split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(maxStackLines).joined(separator: "\n") ?? ""
        let text = entry.message + times + (stack.isEmpty ? "" : "\n" + stack)
        return text.count > maxErrorCharacters ? String(text.prefix(maxErrorCharacters)) + "…" : text
    }

    /// The page's words, set off as quoted lines, so that they read as what the page said and not
    /// as the user's words.
    private static func quoted(_ entry: Entry) -> String {
        rendered(entry).split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
    }

    /// The chat message that asks the assistant to fix them: the web's words in English, around the
    /// page's quoted ones.
    public var fixRequest: String {
        if entries.count <= 1 {
            guard let entry = entries.first else { return "it's not working: Unknown error - can you fix it?" }
            return "it's not working, the page reports:\n\(Self.quoted(entry))\ncan you fix it?"
        }
        let shown = entries.prefix(Self.maxListed)
        let omitted = entries.count - shown.count
        let list = shown.enumerated().map { "\($0.offset + 1).\n\(Self.quoted($0.element))" }.joined(separator: "\n")
        let tail = omitted > 0 ? "\n(+\(omitted) more distinct error\(omitted > 1 ? "s" : ""))" : ""
        return "it's not working, I see \(entries.count) errors:\n\(list)\(tail)\ncan you fix them?"
    }

    // MARK: The scripts

    /// The name the watch script reports under.
    public static let messageName = "pageProblem"
    private static let event = "cereapageproblem"

    /// Run at document start in the page: hands each uncaught error and unhandled rejection to the
    /// watch script, as one string. WebKit tells a page of its own opaque origin "Script error." and
    /// nothing more, so what runs later (timers, event listeners, promises, React's reports) is
    /// caught here first, told, and thrown on. Only code that runs as the page is read stays without
    /// details.
    public static let pageScript = """
    (function(){
      var left = 1200;
      function pass(message, stack) {
        if (left-- <= 0) return;
        try {
          var report = JSON.stringify({ message: String(message).slice(0, 4000),
                                        stack: typeof stack === "string" ? stack.slice(0, 4000) : undefined });
          window.dispatchEvent(new ErrorEvent("\(event)", { message: report }));
        } catch (e) {}
      }
      var told = false;
      var later = window.setTimeout.bind(window);
      // The event of an error told here comes at once, or not at all (a listener of "error" that fails).
      function tell(e) {
        told = true;
        later(function () { told = false; }, 0);
        pass(typeof e === "string" ? e : (e && e.message) || "Script error", e && e.stack);
      }
      var guarded = new WeakMap();
      function guard(f) {
        if (typeof f !== "function") return f;
        var g = guarded.get(f);
        if (!g) {
          g = function () { try { return f.apply(this, arguments); } catch (e) { tell(e); throw e; } };
          guarded.set(f, g);
        }
        return g;
      }
      ["setTimeout", "setInterval", "requestAnimationFrame", "queueMicrotask"].forEach(function (name) {
        var own = window[name];
        if (typeof own !== "function") return;
        window[name] = function (f) {
          var args = Array.prototype.slice.call(arguments);
          args[0] = guard(f);
          return own.apply(window, args);
        };
      });
      var target = window.EventTarget.prototype, add = target.addEventListener, remove = target.removeEventListener;
      target.addEventListener = function (type, f, options) { return add.call(this || window, type, guard(f), options); };
      target.removeEventListener = function (type, f, options) { return remove.call(this || window, type, guard(f), options); };
      if (typeof window.reportError === "function") {
        var report = window.reportError;
        window.reportError = function (e) { tell(e); return report.call(window, e); };
      }
      add.call(window, "error", function (e) {
        if (told) { told = false; return; }
        if (e && !e.error && /^Script error\\.?$/.test(e.message || "")) {
          return pass("A script of the page stopped with an error. The browser gives no details.");
        }
        pass((e && e.message) || "Script error", e && e.error && e.error.stack);
      });
      add.call(window, "unhandledrejection", function (e) {
        var r = e && e.reason;
        pass(typeof r === "string" ? r : (r && r.message) || "Unhandled promise rejection", r && r.stack);
      });
    })();
    """

    /// Run in a world of its own, which the page cannot reach: the only thing that can call the app.
    public static let watchScript = """
    (function(){
      var left = 1200;
      window.addEventListener("\(event)", function (e) {
        var report = e && e.message;
        if (typeof report !== "string" || report.length > \(maxPayloadBytes) || left-- <= 0) return;
        window.webkit.messageHandlers.\(messageName).postMessage(report);
      });
    })();
    """
}
