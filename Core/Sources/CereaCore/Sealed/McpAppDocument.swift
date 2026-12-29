import Foundation

/// The documents of an app's page in the sealed web view. As in the web interface, the page stands in
/// a frame of its own (scripts only, an opaque origin) inside a document of the app's, so that the
/// page's `window.parent` is not the page, and only what that frame posts is read.
public enum McpAppDocument {
    /// The largest page that is drawn.
    public static let maxPageBytes = 2 * 1024 * 1024
    /// The frame's id in the wrapper.
    public static let frameID = "view"

    /// What the page may reach, from what its app declares. Never Cerea's own origin. Declared frame
    /// hosts are left out: the app shows no frames from other sites inside a page.
    public static func policy(_ app: McpApp, ownOrigins: [String]) -> SealedPolicy {
        SealedPolicy(kind: .mcpApp, connect: app.network?.connect ?? [], resources: app.network?.resources ?? [],
                     ownOrigins: ownOrigins)
    }

    /// The first script of the page: it reports what goes wrong (web: DIAG_SHIM of mcpApp.ts).
    static let diagnosticsShim = #"(function(){var n=0,seen={},MAX=300,CAP=20;function t(v){try{v=String(v==null?"":v)}catch(e){v=""}return v.slice(0,MAX)}function send(kind,message,source,line){try{message=t(message);source=t(source);line=typeof line==="number"?line:0;var key=kind+"|"+message+"|"+source+"|"+line;if(n>=CAP||seen[key])return;seen[key]=1;n++;window.parent.postMessage({cereaDiag:{kind:kind,message:message,source:source,line:line}},"*")}catch(e){}}window.addEventListener("error",function(e){try{var el=e.target;if(el&&el!==window&&el.tagName){send("resource","Failed to load <"+String(el.tagName).toLowerCase()+">",el.currentSrc||el.src||el.href||"",0)}else{send("error",e.message||(e.error&&e.error.message)||"Error",e.filename,e.lineno)}}catch(x){}},true);window.addEventListener("unhandledrejection",function(e){try{var r=e.reason;send("rejection",r&&r.message?r.message:r,"",0)}catch(x){}});window.addEventListener("securitypolicyviolation",function(e){try{send("csp",e.violatedDirective+" blocked "+e.blockedURI,e.sourceFile||"",e.lineNumber||0)}catch(x){}})})();"#

    static func attribute(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
    }

    /// The page's own document: the policy first, so nothing in the page runs before it applies.
    public static func page(_ html: String, contentSecurityPolicy: String) -> String {
        "<!doctype html><html><head><meta http-equiv=\"Content-Security-Policy\" content=\"\(attribute(contentSecurityPolicy))\">"
            + "<script>\(diagnosticsShim)</script>" + html
    }

    /// The document the web view loads: nothing but the page's frame.
    public static func wrapper(_ html: String, contentSecurityPolicy: String) -> String {
        "<!doctype html><html><head><meta charset=\"utf-8\"><style>"
            + "html,body{margin:0;padding:0;height:100%;overflow:hidden;background:#ffffff}"
            + "@media (prefers-color-scheme: dark){html,body{background:#1f2937}}"
            + "iframe{border:0;width:100%;height:100%;display:block}</style></head><body>"
            + "<iframe id=\"\(frameID)\" sandbox=\"allow-scripts\" referrerpolicy=\"no-referrer\" srcdoc=\""
            + attribute(page(html, contentSecurityPolicy: contentSecurityPolicy))
            + "\"></iframe></body></html>"
    }

    /// Run in a content world of the app's own, which no page script reaches, in every frame. In the
    /// wrapper it passes on what the page's frame, and only that frame, posts, says when the frame
    /// loads a second document, and stops for good when the frame posts too much or too often. In
    /// every frame it says when the user clicks or types, and in the page's frames whether what is
    /// under the pointer can be scrolled.
    public static let relayScript = #"""
    (function(){
      function send(t){try{window.webkit.messageHandlers.mcp.postMessage(t);}catch(e){}}
      function post(m){send(JSON.stringify(m));}
      function input(e){if(e.isTrusted) post({host:'input'});}
      window.addEventListener('pointerdown',input,true);
      window.addEventListener('keydown',input,true);
      if(window!==window.top){
        var under=null, told=0, due=false;
        var room=function(){
          due=false;
          var bits=0, root=document.scrollingElement;
          function add(n){
            if(n.scrollTop>0) bits|=1;
            if(n.scrollTop+n.clientHeight<n.scrollHeight-1) bits|=2;
          }
          for(var n=under;n;n=n.parentNode||n.host){
            if(n.nodeType!==1||n===root||n.scrollHeight<=n.clientHeight+1) continue;
            var o=getComputedStyle(n).overflowY;
            if(o==='auto'||o==='scroll') add(n);
          }
          if(root&&root.scrollHeight>root.clientHeight+1&&getComputedStyle(root).overflowY!=='hidden'
             &&!(document.body&&getComputedStyle(document.body).overflowY==='hidden')) add(root);
          if(bits===told) return;
          told=bits;
          try{window.webkit.messageHandlers.mcpRoom.postMessage(bits);}catch(e){}
        };
        var later=function(){if(!due){due=true;setTimeout(room,30);}};
        var over=function(e){under=e.composedPath()[0];later();};
        window.addEventListener('mouseover',over,true);
        window.addEventListener('wheel',over,{capture:true,passive:true});
        window.addEventListener('scroll',later,{capture:true,passive:true});
        window.addEventListener('mouseout',function(e){if(!e.relatedTarget){under=null;told=-1;}},true);
      }
      if(window!==window.top) return;
      function frame(){return document.getElementById('view');}
      var loads=0;
      document.addEventListener('load',function(e){
        if(e.target!==frame()) return;
        loads++;
        if(loads>1) post({host:'navigated'});
      },true);
      var burst=BURST, rate=RATE, most=MOST, tokens=burst, at=performance.now(), stopped=false;
      function flood(){stopped=true;post({host:'flood'});}
      window.addEventListener('message',function(e){
        var f=frame();
        if(stopped||!f||e.source!==f.contentWindow) return;
        var now=performance.now();
        tokens=Math.min(burst,tokens+(now-at)*rate/1000);
        at=now;
        if(tokens<1) return flood();
        tokens-=1;
        var m=e.data;
        if(!m||typeof m!=='object') return;
        var out=m.jsonrpc==='2.0'?{page:m}:(m.cereaDiag&&typeof m.cereaDiag==='object'?{diag:m.cereaDiag}:null);
        if(!out) return;
        var text;
        try{text=JSON.stringify(out);}catch(x){return;}
        // In UTF-8 bytes, as the app counts them: never fewer than the string's length, at most three times it.
        if(text.length>most||(text.length*3>most&&new TextEncoder().encode(text).length>most)) return flood();
        send(text);
      });
    })();
    """#
        .replacingOccurrences(of: "BURST", with: String(Int(McpAppBucket.burst)))
        .replacingOccurrences(of: "RATE", with: String(Int(McpAppBucket.perSecond)))
        .replacingOccurrences(of: "MOST", with: String(MCPAppBridge.maxMessageBytes))

    /// The script that hands a message to the page's frame, to run in the relay's world.
    public static func send(_ message: String) -> String {
        "(function(){var f=document.getElementById('\(frameID)');if(f&&f.contentWindow)"
            + "f.contentWindow.postMessage(JSON.parse(\(SealedDocuments.scriptString(message))),'*');})(); 0"
    }

    /// What a page is told about how the chat looks (web: mcpAppTheme.ts).
    public static let styleVariables: [String: String] = {
        func pair(_ light: String, _ dark: String) -> String { "light-dark(\(light), \(dark))" }
        return [
            "--color-background-primary": pair("#ffffff", "#1f2937"),
            "--color-background-secondary": pair("#f9fafb", "#111827"),
            "--color-background-tertiary": pair("#f3f4f6", "#374151"),
            "--color-background-inverse": pair("#111827", "#f9fafb"),
            "--color-background-info": pair("#eff6ff", "#1e3a8a"),
            "--color-background-danger": pair("#fef2f2", "#7f1d1d"),
            "--color-background-success": pair("#f0fdf4", "#14532d"),
            "--color-background-warning": pair("#fffbeb", "#78350f"),
            "--color-text-primary": pair("#111827", "#f9fafb"),
            "--color-text-secondary": pair("#4b5563", "#d1d5db"),
            "--color-text-tertiary": pair("#6b7280", "#9ca3af"),
            "--color-text-inverse": pair("#f9fafb", "#111827"),
            "--color-text-info": pair("#1d4ed8", "#93c5fd"),
            "--color-text-danger": pair("#b91c1c", "#fca5a5"),
            "--color-text-success": pair("#15803d", "#86efac"),
            "--color-text-warning": pair("#b45309", "#fcd34d"),
            "--color-border-primary": pair("#d1d5db", "#4b5563"),
            "--color-border-secondary": pair("#e5e7eb", "#374151"),
            "--color-ring-primary": pair("#2563eb", "#60a5fa"),
            "--font-sans": "ui-sans-serif, system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif",
            "--font-mono": "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace",
            "--font-text-sm-size": "0.875rem",
            "--font-text-md-size": "1rem",
            "--border-radius-sm": "0.375rem",
            "--border-radius-md": "0.5rem",
            "--border-radius-lg": "0.75rem",
            "--border-width-regular": "1px",
        ]
    }()
}
