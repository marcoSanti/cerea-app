// Tries SealedPolicy.linkGuardScript in Playwright's WebKit (not the Mac's WebKit, and not run in CI).
//
//   CEREA_LINK_PAGES=DIR swift test --package-path Core --filter testWriteTheLinkPages
//   node scripts/test-link-guard.js DIR
//
// PLAYWRIGHT=<path of the playwright or playwright-core package> when it cannot be required by name.
//
// Behaviours: each page is used in an ordinary run and with the script, and both must leave the same
// state, so the engine itself says what is right. Leaks: each link page of HostileCase must make no
// connection with the script, and the report says which of them connect without it.
'use strict';
const http = require('http'), net = require('net'), fs = require('fs'), path = require('path');
const { webkit } = require(process.env.PLAYWRIGHT || 'playwright');

const swift = fs.readFileSync(path.join(__dirname, '../Core/Sources/CereaCore/Sealed/SealedPolicy.swift'), 'utf8');
const at = swift.indexOf('\n', swift.indexOf('public static let linkGuardScript = #"""')) + 1;
const script = swift.slice(at, swift.indexOf('"""#', at));
const csp = "default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; sandbox allow-scripts";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// Under the far end of the page, so that following it scrolls.
const tail = '<div style="height:3000px"></div><p id="x">x</p>';
// What the pages note in window.seen, and what the click left behind.
const state = () => ({
  seen: window.seen || [], hash: location.hash, scrolled: scrollY > 1000, top: scrollY === 0,
  checked: [...document.querySelectorAll('input[type=checkbox],input[type=radio]')].map((e) => e.checked),
  open: [...document.querySelectorAll('details')].map((e) => e.open),
});
const note = 'window.seen=window.seen||[];';
const log = (what) => `${note}seen.push(${what})`;
const run = (code) => `<script>${note}${code}</script>`;
const listen = (id, code, type = 'click') => run(`document.getElementById('${id}').addEventListener('${type}',function(e){${code}})`);
const on = (target, code) => run(`${target}.addEventListener('click',function(e){${code}})`);

// [name, page, what the person or a script does, what may differ from the ordinary run]
const mouse = (selector, options) => (p) => p.click(selector, options);
const call = (code) => (p) => p.evaluate(code);
const byClick = (id) => call(`document.getElementById('${id}').click()`);
const js = '<a id="a" href="javascript:void(window.seen.push(\'ran\'))">go</a>';
const behaviours = [
  ['javascript: link, mouse', run('') + js, mouse('#a')],
  ['javascript: link, click()', run('') + js, byClick('a')],
  ['javascript: link, dispatched', run('') + js, call("document.getElementById('a').dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true}))")],
  ['javascript: link, not cancelable', run('') + js, call("document.getElementById('a').dispatchEvent(new MouseEvent('click'))")],
  ['javascript: link, spelled with a tab', run('') + '<a id="a" href=" JavaScript&#9;:void(window.seen.push(\'ran\'))">go</a>', mouse('#a')],
  ['javascript: link, preventDefault', run('') + js + listen('a', 'e.preventDefault()'), mouse('#a')],
  ['javascript: link, return false', run('') + '<a id="a" href="javascript:void(window.seen.push(\'ran\'))" onclick="return false">go</a>', mouse('#a')],
  ['javascript: address set by the handler', run('') + '<a id="a" href="#x">go</a>' + tail + listen('a', "this.href=\"javascript:void(window.seen.push('late'))\""), mouse('#a')],
  ['defaultPrevented and returnValue unasked', '<a id="a" href="#x">go</a>' + tail + listen('a', 'seen.push(e.defaultPrevented,e.returnValue)') + on('document', 'seen.push(e.defaultPrevented)'), mouse('#a')],
  ['defaultPrevented after preventDefault', '<a id="a" href="#x">go</a>' + tail + listen('a', 'e.preventDefault();seen.push(e.defaultPrevented,e.returnValue)') + on('document', 'seen.push(e.defaultPrevented)'), mouse('#a')],
  ['returnValue=false', '<a id="a" href="#x">go</a>' + tail + listen('a', 'e.returnValue=false;seen.push(e.defaultPrevented)'), mouse('#a')],
  ['dispatchEvent says not canceled', '<a id="a" href="#x">go</a>' + tail, call("window.seen=[document.getElementById('a').dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true}))]")],
  ['dispatchEvent says canceled', '<a id="a" href="#x">go</a>' + tail + listen('a', 'e.preventDefault()'), call("window.seen.push(document.getElementById('a').dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true})))")],
  // A router that leaves alone a click something else has taken.
  ['a router that skips canceled clicks', '<a id="a" href="#x">go</a>' + tail + on('document', "if(!e.defaultPrevented){e.preventDefault();seen.push('routed')}"), mouse('#a')],
  ['fragment link', '<a id="a" href="#x">go</a>' + tail, mouse('#a')],
  ['fragment link, not cancelable', '<a id="a" href="#x">go</a>' + tail, call("document.getElementById('a').dispatchEvent(new MouseEvent('click'))")],
  ['fragment link, right click', '<a id="a" href="#x">go</a>' + tail, mouse('#a', { button: 'right' })],
  ['detached fragment link', tail, call("var a=document.createElement('a');a.href='#x';a.click()")],
  ['bare # with return false', tail + '<a id="a" href="#" onclick="return false">go</a>' + tail, mouse('#a')],
  ['bare # with return false, click()', tail + '<a id="a" href="#" onclick="return false">go</a>', call("scrollTo(0,2000);document.getElementById('a').click()")],
  ['bare # with onclick property returning false', tail + '<a id="a" href="#">go</a>' + run("document.getElementById('a').onclick=function(){return false}"), mouse('#a')],
  ['return false on a parent', tail + '<div onclick="return false"><a id="a" href="#">go</a></div>', mouse('#a')],
  ['bare # alone', tail + '<a id="a" href="#">go</a>', mouse('#a')],
  ['inline handler keeps this and event', '<a id="a" href="#x" onclick="window.seen=[this.id,event.type]">go</a>' + tail, mouse('#a')],
  ['checkbox in a link', run('') + '<a href="#x"><input id="c" type="checkbox">t</a>' + tail + listen('c', 'seen.push(this.checked)') + listen('c', "seen.push('input')", 'input') + listen('c', "seen.push('change')", 'change'), mouse('#c')],
  ['checkbox in a link, twice', '<a href="#x"><input id="c" type="checkbox" checked>t</a>' + tail, call("var c=document.getElementById('c');c.click();new Promise(function(r){setTimeout(r,50)}).then(function(){c.click()})")],
  ['checkbox in a link, preventDefault', '<a href="#x"><input id="c" type="checkbox">t</a>' + tail + listen('c', 'e.preventDefault()'), mouse('#c')],
  ['checkbox in an address link', '<a href="http://127.0.0.1:11111/no" target="_blank"><input id="c" type="checkbox">t</a>', mouse('#c')],
  ['radio in a link', '<a href="#x"><input type="radio" name="r" checked><input id="c" type="radio" name="r">t</a>' + tail, mouse('#c')],
  ['label in a link', '<a href="#x"><label id="l"><input type="checkbox">label text</label></a>' + tail, mouse('#l', { position: { x: 40, y: 5 } })],
  ['label in a link, click()', '<a href="#x"><label id="l"><input type="checkbox">label text</label></a>' + tail, byClick('l')],
  ['label outside, box in a link', '<label id="l" for="c">label text</label> <a href="#x"><input id="c" type="checkbox"></a>' + tail, mouse('#l')],
  ['summary in a link', '<a href="#x"><details><summary id="c">sum</summary>d</details></a>' + tail, mouse('#c')],
  ['text field in a link', '<a href="#x"><input id="c"></a>' + tail, mouse('#c')],
  ['button in a fragment link', '<a href="#x"><button id="c" type="button">go</button></a>' + tail, mouse('#c')],
  ['fragment link in an open shadow root', '<div id="d"></div>' + tail + run("document.getElementById('d').attachShadow({mode:'open'}).innerHTML='<a id=a href=\"#x\">go</a>'"), mouse('#a')],
];

(async () => {
  let connections = 0, html = '', policy = csp;
  const target = net.createServer((s) => { connections++; s.on('error', () => {}); s.destroy(); });
  await new Promise((r) => target.listen(0, '127.0.0.1', r));
  const there = `127.0.0.1:${target.address().port}`;
  const web = http.createServer((q, res) => {
    res.writeHead(200, { 'content-type': 'text/html', 'content-security-policy': policy });
    res.end(html);
  });
  await new Promise((r) => web.listen(0, '127.0.0.1', r));
  const pageURL = `http://127.0.0.1:${web.address().port}/index.html`;
  const browser = await webkit.launch();

  async function visit(body, guarded, act) {
    html = body.split('127.0.0.1:11111').join(there);
    const context = await browser.newContext({ viewport: { width: 600, height: 400 } });
    // As the app does: nothing navigates.
    await context.route('**/*', (r) => (r.request().url().startsWith(pageURL) ? r.continue() : r.abort()));
    if (guarded) await context.addInitScript(script);
    const page = await context.newPage();
    const errors = [];
    page.on('pageerror', (e) => errors.push(e.message));
    connections = 0;
    await page.goto(pageURL);
    await act(page);
    await sleep(500);
    const result = await page.evaluate(state).catch((e) => ({ gone: e.message }));
    await context.close();
    return { result, connections, errors };
  }

  let failed = 0;
  const report = (ok, what, more) => { if (!ok) failed++; console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}${more ? '  ' + more : ''}`); };

  for (const [name, body, act] of behaviours) {
    const plain = await visit(body, false, act);
    const guarded = await visit(body, true, act);
    const same = JSON.stringify(plain.result) === JSON.stringify(guarded.result);
    report(same && guarded.connections === 0 && !guarded.errors.length, name,
      same ? '' : `ordinary ${JSON.stringify(plain.result)} guarded ${JSON.stringify(guarded.result)}`);
    if (guarded.errors.length) console.log('     ' + guarded.errors.join('; '));
  }

  const directory = process.argv[2];
  if (!directory) { console.log('No page directory given: the leak cases were not run.'); }
  for (const file of directory ? fs.readdirSync(directory).filter((f) => f.endsWith('.html')).sort() : []) {
    const body = fs.readFileSync(path.join(directory, file), 'utf8');
    const wait = () => sleep(1500);
    const plain = await visit(body, false, wait);
    const guarded = await visit(body, true, wait);
    report(guarded.connections === 0, `leak ${file.replace('.html', '')}`,
      `connections: ${plain.connections} without the script, ${guarded.connections} with it`);
  }

  await browser.close();
  target.close();
  web.close();
  console.log(failed ? `${failed} FAILED` : 'All passed.');
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
