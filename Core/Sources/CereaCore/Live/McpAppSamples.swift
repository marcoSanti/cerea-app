#if DEBUG && (os(macOS) || os(Linux))
import Foundation

/// Made-up tools' pages for the app's pictures: a page that really speaks to the host, and a server
/// that wants each of its calls approved.
extension McpAppSession {
    /// `asks`: the page also calls a tool and suggests a message.
    public static func sampleApp(asks: Bool) -> LiveApp? {
        let json = """
        {"id":"\(asks ? "asks" : "shows")","connector":"base:weather","server":"Weather","tool":"forecast","uri":"ui://weather/forecast",
         "size":2000,"network":{"connect":["https://api.weather.example"]},"contentSecurityPolicy":"default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'"}
        """
        guard let app = try? JSONDecoder().decode(McpApp.self, from: Data(json.utf8)) else { return nil }
        return LiveApp(conversationID: "sample", messageID: "a", callID: app.id, app: app)
    }

    public static func sample(_ app: LiveApp) -> McpAppSession? {
        guard let address = URL(string: "https://chat.example.org"),
              let session = try? SignInSession.shared(server: address,
                                                      store: TokenStore(directory: NSTemporaryDirectory() + "cerea-sample"))
        else { return nil }
        let asks = app.app.id == "asks"
        var client = CereaClient(session: session)
        client.stand = { _, path, _ in
            if path.hasSuffix("/content") { return (200, samplePage(asks: asks)) }
            return (200, #"{"status":"approval_required","approval":{"id":"00000000-0000-0000-0000-000000000000"}}"#)
        }
        return McpAppSession(app: app, client: client)
    }

    nonisolated private static func samplePage(asks: Bool) -> String {
        let more = asks ? """
        send({jsonrpc:'2.0',id:2,method:'tools/call',params:{name:'save_city',arguments:{city:'Trieste',days:3}}});
        send({jsonrpc:'2.0',id:3,method:'ui/message',params:{role:'user',content:[{type:'text',text:'Compare it with Udine.'}]}});
        """ : ""
        return """
        <style>body{font:14px system-ui;margin:12px;color:#111827;background:#fff}
        @media (prefers-color-scheme:dark){body{color:#f9fafb;background:#1f2937}}
        .d{display:inline-block;width:88px;padding:8px;margin-right:8px;border:1px solid #9ca3af;border-radius:8px;text-align:center}</style>
        <h3>Trieste</h3><div class="d">Mon<br>8°</div><div class="d">Tue<br>11°</div><div class="d">Wed<br>9°</div>
        <script>
        function send(m){window.parent.postMessage(m,'*')}
        window.addEventListener('message',function(e){
          if(e.source!==window.parent||e.data.id!==1) return;
          send({jsonrpc:'2.0',method:'ui/notifications/initialized'});
          send({jsonrpc:'2.0',method:'ui/notifications/size-changed',params:{height:150}});
          \(more)
        });
        send({jsonrpc:'2.0',id:1,method:'ui/initialize',params:{protocolVersion:'2026-01-26'}});
        </script>
        """
    }
}
#endif
