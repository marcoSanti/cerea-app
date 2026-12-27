import Foundation

/// What a page made by a model, or an MCP app's page, may load in a web view: nothing, apart from
/// its own scheme and the hosts it declares. These are the texts only; the web view that enforces
/// them is the app's. Policies follow Cerea's src/lib/utils/previewSrcdoc.ts and mcpApp.ts.
///
/// Several layers, because none covers everything in WebKit:
/// - the CSP, sent as a real response header by a WKURLSchemeHandler (so `sandbox` works, which a
///   `<meta>` policy ignores: https://www.w3.org/TR/CSP3/#meta-element);
/// - a WKContentRuleList that blocks every load but the page's own scheme and declared hosts
///   (https://developer.apple.com/documentation/webkit/wkcontentrulelist);
/// - a script that removes the peer-connection constructors, since neither of the above applies to
///   WebRTC (https://bugs.webkit.org/show_bug.cgi?id=176638 asks for a public switch);
/// - a script that cancels link clicks, and a host allow-list for the web view, since a click on a
///   link makes WebKit connect to its target whatever the above say (see `linkGuardScript`).
public struct SealedPolicy: Equatable, Sendable {
    public static let scheme = "cerea-sealed"

    public enum Kind: Sendable { case artifact, mcpApp, editor }

    public var kind: Kind
    public private(set) var connectDomains: [String]
    public private(set) var resourceDomains: [String]
    public private(set) var frameDomains: [String]
    /// Declared sources that were refused, for the log.
    public private(set) var dropped: [String]

    /// The sites a page of the assistant's may load script from, as in the web interface (PREVIEW_CSP):
    /// models write pages that expect these libraries. No request, picture, font or frame.
    public static let scriptHosts = ["https://cdn.tailwindcss.com", "https://unpkg.com", "https://cdn.jsdelivr.net"]
    public static let styleHosts = ["https://cdn.tailwindcss.com"]

    private var scripts: [String] { kind == .artifact ? Self.scriptHosts : [] }
    private var styles: [String] { kind == .artifact ? Self.styleHosts : [] }

    private static let maxDomains = 32

    /// `ownOrigins`: where Cerea itself is served. A page may never be given it.
    public init(kind: Kind, connect: [String] = [], resources: [String] = [], frames: [String] = [], ownOrigins: [String] = []) {
        self.kind = kind
        var dropped: [String] = []
        func clean(_ list: [String]) -> [String] {
            var kept: [String] = []
            for raw in list {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard Self.isDomainSource(value), !Self.covers(value, ownOrigins) else { dropped.append(String(value.prefix(80))); continue }
                if !kept.contains(value), kept.count < Self.maxDomains { kept.append(value) }
            }
            return kept
        }
        connectDomains = clean(connect)
        resourceDomains = clean(resources)
        frameDomains = clean(frames)
        self.dropped = dropped
    }

    private struct Source { var scheme: String; var wildcard: Bool; var host: String; var port: Int? }

    /// https or wss, an optional `*.` first label (then at least two more labels), an optional port.
    /// Nothing else: no path, no keyword, no quote or separator.
    private static func parse(_ value: String) -> Source? {
        guard value.utf8.count <= 253, let mark = value.range(of: "://") else { return nil }
        let scheme = String(value[..<mark.lowerBound])
        guard scheme == "https" || scheme == "wss" else { return nil }
        var rest = String(value[mark.upperBound...])
        var port: Int?
        if let colon = rest.firstIndex(of: ":") {
            let digits = rest[rest.index(after: colon)...]
            guard !digits.isEmpty, digits.count <= 5, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let p = Int(digits), p > 0, p <= 65535 else { return nil }
            port = p
            rest = String(rest[..<colon])
        }
        let wildcard = rest.hasPrefix("*.")
        if wildcard { rest.removeFirst(2) }
        let labels = rest.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }) else { return nil }
        return Source(scheme: scheme, wildcard: wildcard, host: rest, port: port)
    }

    public static func isDomainSource(_ value: String) -> Bool { parse(value) != nil }

    private static func covers(_ value: String, _ ownOrigins: [String]) -> Bool {
        guard let source = parse(value) else { return false }
        return ownOrigins.contains { origin in
            guard let own = URLComponents(string: origin), let host = own.host?.lowercased() else { return false }
            let ownPort = own.port ?? (own.scheme == "http" ? 80 : 443)
            if source.wildcard { return host == source.host || host.hasSuffix("." + source.host) }
            return host == source.host && (source.port ?? 443) == ownPort
        }
    }

    /// The hosts a proxy must let through (`ProxyConfiguration.excludedDomains`).
    public var declaredHosts: [String] {
        var hosts: [String] = []
        for value in connectDomains + resourceDomains + frameDomains + scripts {
            if let s = Self.parse(value), !hosts.contains(s.host) { hosts.append(s.host) }
        }
        return hosts
    }

    /// The app's own document editor (`Shared/EditorWebView.swift`): its own files and the document's
    /// pictures from its own scheme and nothing else; no script written in a page and no evaluation.
    /// `Editor/test/run.mjs` reads this line and tries the page under it: keep it on one line.
    public static let editorPolicy = "default-src 'none'; script-src cerea-sealed:; style-src 'unsafe-inline' cerea-sealed:; img-src data: cerea-sealed:; font-src cerea-sealed:; media-src 'none'; connect-src 'none'; frame-src 'none'; worker-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'; sandbox allow-scripts"

    public var contentSecurityPolicy: String {
        if kind == .editor { return Self.editorPolicy }
        let own = Self.scheme + ":"
        let resource = resourceDomains.isEmpty ? "" : " " + resourceDomains.joined(separator: " ")
        let script = scripts.map { " " + $0 }.joined(), style = styles.map { " " + $0 }.joined()
        let connect = connectDomains.isEmpty ? "'none'" : connectDomains.joined(separator: " ")
        let frame = frameDomains.isEmpty ? "'none'" : frameDomains.joined(separator: " ")
        // Artifacts are compiled in the page (Babel), so they need eval; MCP apps are not given it.
        let eval = kind == .artifact ? " 'unsafe-eval' 'wasm-unsafe-eval'" : ""
        return [
            "default-src 'none'",
            "script-src 'unsafe-inline'\(eval) \(own)\(resource)\(script)",
            "style-src 'unsafe-inline' \(own)\(resource)\(style)",
            "img-src data: blob: \(own)\(resource)",
            "media-src data: blob:\(resource)",
            "font-src data:\(resource)",
            "worker-src blob:",
            "connect-src \(connect)",
            "frame-src \(frame)",
            "object-src 'none'",
            "base-uri 'none'",
            "form-action 'none'",
            // An opaque origin: no cookies or storage, no popups, no top navigation, no dialogs.
            "sandbox allow-scripts",
        ].joined(separator: "; ")
    }

    public func responseHeaders(mimeType: String, length: Int) -> [String: String] {
        var headers = [
            "Content-Type": mimeType.hasPrefix("text/") || mimeType.hasSuffix("javascript") ? mimeType + "; charset=utf-8" : mimeType,
            "Content-Length": String(length),
            "Content-Security-Policy": contentSecurityPolicy,
            "X-Content-Type-Options": "nosniff",
            "X-DNS-Prefetch-Control": "off",
            "Referrer-Policy": "no-referrer",
            "Cache-Control": "no-store",
        ]
        // The sandboxed editor page has an opaque origin, and fonts are asked for across origins.
        if kind == .editor { headers["Access-Control-Allow-Origin"] = "*" }
        return headers
    }

    /// The hosts the web view may contact at all, for WebKit's private
    /// `WKWebViewConfiguration._allowedNetworkHosts`: nil when a wildcard is declared, which that
    /// list cannot express. It is compared with a URL's host, exactly, and it is the one check that
    /// a preconnect also goes through:
    /// https://github.com/WebKit/WebKit/blob/main/Source/WebKit/WebProcess/Network/WebLoaderStrategy.cpp
    /// https://github.com/WebKit/WebKit/blob/main/Source/WebCore/page/NetworkLoadPolicy.cpp
    public var networkHostAllowList: [String]? {
        let wildcard = (connectDomains + resourceDomains + frameDomains).contains { Self.parse($0)?.wildcard == true }
        return wildcard ? nil : declaredHosts
    }

    /// A page of the assistant's is opened only where every layer can be put on it. Two of them are
    /// WebKit's private switches, which a later macOS could drop.
    public static func canSeal(webRTCSwitch: Bool, hostList: Bool) -> Bool { webRTCSwitch && hostList }

    /// A frame's document written in the page (`<iframe srcdoc>`): the one load besides the page's own.
    /// It loads nothing, and the frame inherits the page's policy and sandbox and gets the same user
    /// scripts. Never in the main frame, and never with a target that is not a frame (a new window).
    public static func isFrameDocument(_ url: URL?, isMainFrame: Bool?) -> Bool {
        isMainFrame == false && url?.absoluteString == "about:srcdoc"
    }

    private static func escapeFilter(_ host: String) -> String { host.replacingOccurrences(of: ".", with: "\\.") }

    /// The content rule list, as WebKit's JSON. Block everything, then un-block what is allowed.
    /// WebKit's `url-filter` has no `|` or `{n}`.
    /// https://developer.apple.com/documentation/safariservices/creating-a-content-blocker
    public var contentRuleList: String {
        var allowed = ["^\(Self.scheme):", "^data:", "^blob:"]
        for value in connectDomains + resourceDomains + frameDomains {
            guard let s = Self.parse(value) else { continue }
            let host = (s.wildcard ? "[^/:@]+\\." : "") + Self.escapeFilter(s.host)
            // `/` must follow the port, so `https://allowed.host:x@elsewhere` does not match.
            let port = s.port.map { $0 == 443 ? "" : ":\($0)" } ?? "(:[0-9]+)?"
            let filter = "^\(s.scheme)://\(host)\(port)/"
            if !allowed.contains(filter) { allowed.append(filter) }
        }
        var rules: [[String: Any]] = [["trigger": ["url-filter": ".*"], "action": ["type": "block"]]]
        rules += allowed.map { ["trigger": ["url-filter": $0], "action": ["type": "ignore-previous-rules"]] }
        rules += scripts.compactMap(Self.parse).map {
            ["trigger": ["url-filter": "^https://\(Self.escapeFilter($0.host))/", "resource-type": ["script", "style-sheet"]],
             "action": ["type": "ignore-previous-rules"]]
        }
        let data = (try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Run at document start in every frame: takes away the WebRTC and WebTransport constructors, in
    /// frames made by script too, blocks `window.open`, and refuses `<link>` relations that connect.
    /// A second line of defence only: a page has other ways to make such a link.
    public static let guardScript = """
    (function(){
      var define=Object.defineProperty, descriptor=Object.getOwnPropertyDescriptor, apply=Reflect.apply;
      var names=['RTCPeerConnection','webkitRTCPeerConnection','RTCDataChannel','RTCIceTransport','RTCDtlsTransport','RTCSctpTransport','WebTransport'];
      var blockedRels=/\\b(?:preconnect|dns-prefetch|prefetch|preload|modulepreload)\\b/i;
      var scrubbed=new WeakSet();
      function scrub(w){
        if(!w||scrubbed.has(w)) return;
        try{scrubbed.add(w);}catch(e){}
        for(var i=0;i<names.length;i++){
          try{define(w,names[i],{value:undefined,configurable:false,writable:false});}catch(e){}
        }
        // Assigned, not fixed: a page may have a function of its own called `open`.
        try{w.open=function(){return null;};}catch(e){}
        try{
          var linkProto=w.HTMLLinkElement&&w.HTMLLinkElement.prototype;
          if(linkProto){
            var relDesc=descriptor(linkProto,'rel');
            if(relDesc&&relDesc.set){
              define(linkProto,'rel',{configurable:false,enumerable:true,get:relDesc.get,set:function(v){
                if(typeof v==='string'&&blockedRels.test(v)) return;
                apply(relDesc.set,this,[v]);
              }});
            }
          }
          var elProto=w.Element&&w.Element.prototype;
          if(elProto){
            var origSetAttr=elProto.setAttribute;
            if(origSetAttr){
              define(elProto,'setAttribute',{configurable:false,enumerable:true,value:function(k,v){
                if(this.localName==='link'&&typeof k==='string'&&k.toLowerCase()==='rel'&&typeof v==='string'&&blockedRels.test(v)) return;
                return apply(origSetAttr,this,arguments);
              }});
            }
          }
          var iframeProto=w.HTMLIFrameElement&&w.HTMLIFrameElement.prototype;
          if(iframeProto){
            var cwDesc=descriptor(iframeProto,'contentWindow');
            if(cwDesc&&cwDesc.get){
              define(iframeProto,'contentWindow',{configurable:false,enumerable:true,get:function(){
                var cw=apply(cwDesc.get,this,[]);
                if(cw) scrub(cw);
                return cw;
              }});
            }
            var cdDesc=descriptor(iframeProto,'contentDocument');
            if(cdDesc&&cdDesc.get){
              define(iframeProto,'contentDocument',{configurable:false,enumerable:true,get:function(){
                var cd=apply(cdDesc.get,this,[]);
                if(cd&&cd.defaultView) scrub(cd.defaultView);
                return cd;
              }});
            }
          }
          var nodeProto=w.Node&&w.Node.prototype;
          if(nodeProto){
            ['appendChild','insertBefore','replaceChild'].forEach(function(m){
              var orig=nodeProto[m];
              if(!orig) return;
              define(nodeProto,m,{configurable:false,enumerable:true,value:function(){
                var res=apply(orig,this,arguments);
                try{
                  for(var i=0;i<w.frames.length;i++){ scrub(w.frames[i]); }
                }catch(e){}
                return res;
              }});
            });
          }
        }catch(e){}
      }
      scrub(window);
    })();
    """

    /// Run at document start in every frame: no click on a link does what WebKit does with one.
    ///
    /// WebKit opens a connection to the target of a clicked `<a>` or `<area>`
    /// (https://bugs.webkit.org/show_bug.cgi?id=232147) inside the element's default event handler,
    /// whatever the navigation policy, content rules or CSP then say:
    /// https://github.com/WebKit/WebKit/blob/main/Source/WebCore/html/HTMLAnchorElement.cpp
    /// A canceled click has no default handler, and a canceled flag cannot be taken back. So every
    /// click on a link is canceled, before the page's handlers run.
    ///
    /// Afterwards the script does what the click would have done, when that cannot connect to
    /// anything: it follows a fragment, runs a `javascript:` address, or ticks the checkbox, radio
    /// button, label or `<summary>` inside the link. It reads the address after the handlers have
    /// run. The page's handlers see its own cancellation only (`defaultPrevented`, `returnValue`,
    /// `return false`). These controls are not simply left to WebKit: a handler that turns the
    /// checkbox into a text field gets the link followed after all.
    ///
    /// A detached link has no window above it, and a script's click event need not be cancelable,
    /// so `click()` and `dispatchEvent` are covered too: an event that cannot be canceled is
    /// replaced by a copy that can. `document.open` would remove the listener.
    ///
    /// What it cannot cover, being a script in the page's own world:
    /// - a link in a closed shadow root made by markup (`<template shadowrootmode="closed">`), which
    ///   hides it from `window`: a person's click on it, or keyboard activation, gets through;
    /// - a frame in which no script runs (`<iframe sandbox>`): a person's click in it gets through;
    /// - a frame or document that this script does not reach, or a way of activating a link that
    ///   is not a click event.
    /// The host allow-list (`networkHostAllowList`) is what closes these; it is private API.
    public static let linkGuardScript = #"""
    (function(){
      var W=window, D=document, apply=Reflect.apply, define=Object.defineProperty, descriptor=Object.getOwnPropertyDescriptor, assign=Object.assign;
      function get(proto,name){var d=proto&&descriptor(proto,name);return d&&d.get;}
      function set(proto,name){var d=proto&&descriptor(proto,name);return d&&d.set;}
      var type=get(Event.prototype,'type'), cancelable=get(Event.prototype,'cancelable'), prevented=get(Event.prototype,'defaultPrevented');
      var prevent=Event.prototype.preventDefault, pathOf=Event.prototype.composedPath, Click=W.MouseEvent, Plain=W.Event;
      var parentOf=get(Node.prototype,'parentNode'), connected=get(Node.prototype,'isConnected'), documentOf=get(Node.prototype,'ownerDocument');
      var hostOf=get(W.ShadowRoot&&W.ShadowRoot.prototype,'host');
      var slotOfElement=get(Element.prototype,'assignedSlot'), slotOfText=get(Text.prototype,'assignedSlot'), nameOf=get(Element.prototype,'localName');
      var controlOf=get(W.HTMLLabelElement&&W.HTMLLabelElement.prototype,'control');
      var input=W.HTMLInputElement&&W.HTMLInputElement.prototype;
      var inputType=get(input,'type'), checkedOf=get(input,'checked'), check=set(input,'checked'), indeterminate=set(input,'indeterminate');
      var details=W.HTMLDetailsElement&&W.HTMLDetailsElement.prototype, openOf=get(details,'open'), open=set(details,'open');
      var getAttribute=Element.prototype.getAttribute, getAttributeNS=Element.prototype.getAttributeNS;
      var trim=String.prototype.trim, replace=String.prototype.replace, slice=String.prototype.slice, lower=String.prototype.toLowerCase;
      var readyState=get(Document.prototype,'readyState'), currentScript=get(Document.prototype,'currentScript');
      var later=W.setTimeout, scrollTo=W.scrollTo, byId=Document.prototype.getElementById, scrollIntoView=Element.prototype.scrollIntoView;
      var listen=EventTarget.prototype.addEventListener, dispatch=EventTarget.prototype.dispatchEvent;
      var click=HTMLElement.prototype.click, attach=Element.prototype.attachShadow;
      var states=new WeakMap(), stateOf=WeakMap.prototype.get, keep=WeakMap.prototype.set;
      var ours=new WeakSet(), isOurs=WeakSet.prototype.has, mine=WeakSet.prototype.add;

      function read(getter,node){try{return getter?apply(getter,node,[]):null;}catch(e){return null;}}
      /* The href of an HTML, SVG or MathML link; null for anything else. */
      function hrefOf(node){
        var name=read(nameOf,node);
        if(name!=='a'&&name!=='area') return null;
        var h=apply(getAttribute,node,['href']);
        if(h===null) h=apply(getAttributeNS,node,['http://www.w3.org/1999/xlink','href']);
        return h===null?null:apply(trim,h,[]);
      }
      /* The next node up, through slots and shadow hosts. */
      function up(node){return read(slotOfElement,node)||read(slotOfText,node)||read(parentOf,node)||read(hostOf,node);}
      function chain(node){var list=[];while(node){list[list.length]=node;node=up(node);}return list;}
      /* The link that a click on `node` would activate. */
      function linkAbove(node,label){
        while(node){
          if(hrefOf(node)!==null) return node;
          if(label&&controlOf){var c=read(controlOf,node);if(c){var v=linkAbove(c,false);if(v) return v;}}
          node=up(node);
        }
        return null;
      }

      /* An inline handler's `return false` cancels without calling anything, so it is noted here. */
      function watch(node,name){
        try{
          var handler=node[name];
          if(typeof handler!=='function'||apply(isOurs,ours,[handler])) return;
          var watched=function(event){
            var result=apply(handler,this,arguments);
            if(result===false){var s=apply(stateOf,states,[event]);if(s&&s.cancelable) s.canceled=true;}
            return result;
          };
          apply(mine,ours,[watched]);
          node[name]=watched;
        }catch(e){}
      }
      /* Cancels the event, and from then on tells the page only what the page itself canceled. */
      function guard(event,nodes){
        var s=apply(stateOf,states,[event]);
        var first=!s;
        if(first) s={canceled:apply(prevented,event,[])===true, cancelable:apply(cancelable,event,[])===true, seen:false, planned:false};
        apply(prevent,event,[]);
        if(!first) return s;
        apply(keep,states,[event,s]);
        try{
          define(event,'preventDefault',{configurable:true,value:function(){if(s.cancelable) s.canceled=true;}});
          define(event,'defaultPrevented',{configurable:true,get:function(){return s.canceled;}});
          define(event,'returnValue',{configurable:true,get:function(){return !s.canceled;},set:function(v){if(!v&&s.cancelable) s.canceled=true;}});
          var name='on'+apply(type,event,[]);
          for(var i=0;i<nodes.length;i++) watch(nodes[i],name);
        }catch(e){}
        return s;
      }

      function tick(box,value){
        if(read(checkedOf,box)===value) return;
        apply(check,box,[value]);
        apply(indeterminate,box,[false]);
        if(read(connected,box)!==true) return;
        apply(dispatch,box,[new Plain('input',{bubbles:true,composed:true})]);
        apply(dispatch,box,[new Plain('change',{bubbles:true})]);
      }
      /* What a click does when a control inside the link takes it: the link is then not followed.
         `undone`: the event is over, so what it changed beforehand has been put back. */
      function control(nodes,link,undone){
        for(var i=0;i<nodes.length&&nodes[i]!==link;i++){
          var node=nodes[i], name=read(nameOf,node);
          if(name==='input'){
            var kind=read(inputType,node);
            if(kind!=='checkbox'&&kind!=='radio') return null;
            var value=read(checkedOf,node);
            if(undone) value=kind==='radio'||!value;
            return function(){tick(node,value);};
          }
          if(name==='button'||name==='select'||name==='textarea') return null;
          if(name==='label'){
            var target=read(controlOf,node);
            if(target){
              /* A click that came from the control itself is not passed on to it again. */
              for(var j=0;j<i;j++) if(nodes[j]===target) return null;
              return function(){apply(press,target,[]);};
            }
          }
          if(name==='summary'){
            var box=read(parentOf,node);
            if(read(nameOf,box)==='details'){var value2=!read(openOf,box);return function(){apply(open,box,[value2]);};}
          }
        }
        return null;
      }
      /* Only what cannot connect to anything: a fragment, or script that is the page's own. */
      function follow(link){
        try{
          var h=hrefOf(link);
          if(h===null) return;
          if(h[0]==='#'){
            if(h.length<2){apply(scrollTo,W,[0,0]);return;}
            W.location.hash=h;
            var target=apply(byId,D,[apply(slice,h,[1])]);
            if(target) apply(scrollIntoView,target,[]);
            return;
          }
          var address=apply(replace,h,[/[\t\n\r]/g,'']);
          if(apply(lower,apply(slice,address,[0,11]),[])!=='javascript:') return;
          /* Another window or frame is out of reach, as it would be without this script. */
          var where=apply(getAttribute,link,['target']);
          if(where&&where!=='_self'&&!((where==='_top'||where==='_parent')&&W.parent===W)) return;
          W.location.href=address;
        }catch(e){}
      }
      /* After the page's handlers: what the click would have done. */
      function plan(s,link,nodes,undone){
        if(s.planned) return;
        var act=control(nodes,link,undone);
        s.planned=true;
        apply(later,W,[function(){
          s.planned=false;
          if(s.canceled) return;
          if(act) act(); else follow(link);
        },0]);
      }

      function onClick(event){
        var path=apply(pathOf,event,[]), link=null;
        for(var i=0;i<path.length&&link===null;i++) if(hrefOf(path[i])!==null) link=path[i];
        if(link===null) return;
        var s=guard(event,path);
        s.seen=true;
        if(apply(type,event,[])==='click') plan(s,link,path,false);
      }
      apply(listen,W,['click',onClick,true]);
      apply(listen,W,['auxclick',onClick,true]);

      /* Fixed on the prototype; a page may still set its own on one object. */
      function fix(proto,name,fn){
        try{define(proto,name,{configurable:false,enumerable:true,get:function(){return fn;},set:function(v){
          if(this!==proto) define(this,name,{configurable:true,enumerable:true,writable:true,value:v});
        }});}catch(e){}
      }
      /* The link a click made by script on `node` would activate. A label in the document passes the
         click on to its control, where the listener sees it. */
      function scripted(node){
        var link=linkAbove(node,false);
        if(link||(read(connected,node)===true&&read(documentOf,node)===D)) return link;
        return linkAbove(node,true);
      }
      /* Dispatches a click on a link, canceled. The listener does the rest, where it hears it. */
      function send(node,event,link,cancelableByPage){
        var nodes=chain(node), s=guard(event,nodes);
        if(!cancelableByPage){s.cancelable=false;s.canceled=false;}
        s.seen=false;
        apply(dispatch,node,[event]);
        if(!s.seen&&apply(type,event,[])==='click') plan(s,link,nodes,true);
        return !s.canceled;
      }
      var copied=['bubbles','composed','detail','view','screenX','screenY','clientX','clientY','ctrlKey','shiftKey','altKey','metaKey','button','buttons','relatedTarget'];
      fix(EventTarget.prototype,'dispatchEvent',function(event){
        var t=null, node=this||W;
        try{t=apply(type,event,[]);}catch(e){}
        var link=t==='click'||t==='auxclick'?scripted(node):null;
        if(!link) return apply(dispatch,this,arguments);
        if(apply(cancelable,event,[])) return send(node,event,link,true);
        /* One that cannot be canceled would be followed: a copy that can be takes its place. */
        var init={cancelable:true};
        for(var i=0;i<copied.length;i++){var v=event[copied[i]];if(v!==undefined) init[copied[i]]=v;}
        send(node,new Click(t,init),link,false);
        return true;
      });
      function press(){
        var link=scripted(this);
        if(!link) return apply(click,this,arguments);
        if(this.disabled===true) return;
        send(this,new Click('click',{bubbles:true,cancelable:true,composed:true}),link,true);
      }
      fix(HTMLElement.prototype,'click',press);
      /* A closed shadow root would hide its links from the listener. */
      if(attach) fix(Element.prototype,'attachShadow',function(init){
        var options=assign({},init);
        options.mode='open';
        return apply(attach,this,[options]);
      });
      fix(Document.prototype,'open',function(){return this;});
      ['write','writeln'].forEach(function(name){
        var original=Document.prototype[name];
        /* Only from a script that is running while the page is parsed: otherwise it reopens the document. */
        fix(Document.prototype,name,function(){
          if(read(readyState,this)==='loading'&&read(currentScript,this)) return apply(original,this,arguments);
        });
      });
    })();
    """#
}
