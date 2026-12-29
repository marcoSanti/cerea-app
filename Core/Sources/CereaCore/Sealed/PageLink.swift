import Foundation

/// How the sealed view learns of a link the user clicked. What may then be offered to them, and how its
/// address is shown, is `ExternalLink`. Nothing here opens anything.
public enum PageLink {
    /// The name of the handler `watchScript` posts to, known only in its own content world.
    public static let messageName = "pageLink"

    /// Run in a content world of the app's own, which the page's scripts cannot reach: it tells the app
    /// which web link a click of the user was on. It reads the event only: the click is canceled, and
    /// stays canceled, by `SealedPolicy.linkGuardScript`. A click made by script is not trusted and is
    /// not reported.
    public static let watchScript = #"""
    (function(){
      function ask(event){
        if(!event.isTrusted||event.button===2) return;
        var path=event.composedPath(), link=null;
        for(var i=0;i<path.length&&!link;i++){
          if(path[i].nodeType===1&&path[i].localName==='a') link=path[i];
        }
        if(!link) return;
        var raw=link.getAttribute('href')||link.getAttributeNS('http://www.w3.org/1999/xlink','href')||'';
        if(!/^\s*https?:/i.test(raw)) return;
        var href=link.href;
        if(typeof href!=='string'){try{href=new URL(raw.trim()).href;}catch(e){return;}}
        window.webkit.messageHandlers.pageLink.postMessage(href);
      }
      window.addEventListener('click',ask,true);
      window.addEventListener('auxclick',ask,true);
    })();
    """#
}
