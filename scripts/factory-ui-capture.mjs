#!/usr/bin/env node
// Capture what a UI change actually looks like: open a page in headless Chromium, take a screenshot per
// viewport, and record console errors, page errors and failed requests. A reviewer (a different agent, or a
// human) then LOOKS at the images; this script only produces the evidence. Needs Node 18+ and the
// `playwright` (or `playwright-core`) package. Nothing is installed or downloaded by this script.
//
// Usage: node scripts/factory-ui-capture.mjs URL [--out DIR] [--viewport WxH]... [--full-page] [--wait MS]
//                                             [--selector CSS]... [--allow-host HOST]...
//        node scripts/factory-ui-capture.mjs --serve DIR [PATH] ...   (serve a built folder on a loopback port)
// Browser binary: $OPEN_FACTORY_BROWSER if set, else Playwright's own. Add --no-sandbox only in a container
// by setting OPEN_FACTORY_BROWSER_NO_SANDBOX=1.
// URL must be http(s)://localhost, 127.0.0.1 or [::1] unless the host is named with --allow-host. file: URLs are
// refused (a page could embed any local file, .env included); use --serve DIR, which serves only DIR, never
// dotfiles. Sub-requests to other hosts are aborted and listed in the report. This is a convenience guard, NOT an
// egress boundary: redirects, WebSockets and DNS prefetch may not be intercepted. Rely on the sandbox allowlist
// (docs/unattended.md) for that.
// Writes DIR/shot-<WxH>.png and DIR/report.json. Exit 0 captured and clean, 1 captured with console/page
// errors, failed requests or a missing, hidden or off-screen --selector, any blocked request or HTTP error, 2 usage error, 3 playwright or
// browser unavailable, 4 capture failed (page unreachable, timeout).
import { mkdirSync, writeFileSync, readFileSync, statSync, realpathSync } from 'node:fs';
import { createServer } from 'node:http';
import { join, resolve } from 'node:path';
import { createRequire } from 'node:module';

const args = process.argv.slice(2);
const opt = { serve: '', out: '.factory/ui-review', viewports: [], full: false, wait: 500, selectors: [], hosts: [] };
let url = '';
for (let i = 0; i < args.length; i++) {
  const a = args[i];
  const next = () => { if (i + 1 >= args.length) usage('missing value for ' + a); return args[++i]; };
  if (a === '--out') opt.out = next();
  else if (a === '--serve') opt.serve = next();
  else if (a === '--viewport') opt.viewports.push(next());
  else if (a === '--full-page') opt.full = true;
  else if (a === '--wait') opt.wait = Number(next());
  else if (a === '--selector') opt.selectors.push(next());
  else if (a === '--allow-host') opt.hosts.push(next());
  else if (a.startsWith('-')) usage('unknown option ' + a);
  else if (!url) url = a;
  else usage('only one URL');
}
function usage(msg) { console.error('error: ' + msg + '\nusage: node scripts/factory-ui-capture.mjs URL [--out DIR] [--viewport WxH]... [--full-page] [--wait MS] [--selector CSS]... [--allow-host HOST]...'); process.exit(2); }
if (!url && !opt.serve) usage('give a URL or --serve DIR');
if (!Number.isFinite(opt.wait) || opt.wait < 0 || opt.wait > 60000) usage('--wait must be 0..60000');
if (!opt.viewports.length) opt.viewports = ['1280x800', '390x844'];
const sizes = opt.viewports.map((v) => { const m = /^(\d{2,5})x(\d{2,5})$/.exec(v); if (!m || +m[1] > 8000 || +m[2] > 8000) usage('bad viewport ' + v); return { w: +m[1], h: +m[2], name: v }; });

const MIME = { html: 'text/html', js: 'text/javascript', mjs: 'text/javascript', css: 'text/css', json: 'application/json', svg: 'image/svg+xml', png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', woff2: 'font/woff2', txt: 'text/plain' };
let server;
if (opt.serve) {
  let root;
  try { root = realpathSync(resolve(opt.serve)); if (!statSync(root).isDirectory()) throw 0; } catch { usage('--serve: not a directory: ' + opt.serve); }
  server = createServer((req, res) => {
    try {
      const rel = decodeURIComponent(new URL(req.url, 'http://x').pathname);
      let f = realpathSync(join(root, rel));
      if (statSync(f).isDirectory()) f = join(f, 'index.html');
      f = realpathSync(f);
      const inside = f === root || f.startsWith(root + '/') || f.startsWith(root + '\\');
      const dot = f.slice(root.length).split(/[\\/]/).some((seg) => seg.startsWith('.'));
      if (!inside || dot) { res.writeHead(403).end('forbidden'); return; }
      res.writeHead(200, { 'content-type': MIME[f.split('.').pop().toLowerCase()] || 'application/octet-stream' }).end(readFileSync(f));
    } catch { res.writeHead(404).end('not found'); }
  });
  await new Promise((ok) => server.listen(0, '127.0.0.1', ok));
  const p = url && url.startsWith('/') ? url : '/' + (url || '');
  url = 'http://127.0.0.1:' + server.address().port + p;
}
let u;
try { u = new URL(url); } catch { usage('not a URL: ' + url); }
const local = (h) => ['localhost', '127.0.0.1', '[::1]', '::1'].includes(h);
const okHost = (h) => local(h) || opt.hosts.includes(h);
if (!((u.protocol === 'http:' || u.protocol === 'https:') && okHost(u.hostname))) usage('refusing ' + u.protocol + '//' + u.hostname + ' (local only, no file: URLs; pass --allow-host to permit a host)');
const noQuery = (x) => String(x).replace(/[?#].*$/, '');

let pw;
for (const name of ['playwright', 'playwright-core']) {
  for (const base of [join(process.cwd(), 'noop.js'), import.meta.url]) {   // project install first, then NODE_PATH/global
    try { pw = createRequire(base)(name); break; } catch { /* try next */ }
  }
  if (pw) break;
}
if (!pw) {
  console.error('playwright is not installed. Run `npm i -D playwright && npx playwright install chromium` yourself, or set up a browser in your sandbox, then retry. Without it the UI cannot be inspected: report the UI change as UNVERIFIED.'); process.exit(3);
}

const out = resolve(opt.out);
mkdirSync(out, { recursive: true });
writeFileSync(join(out, '.gitignore'), '*\n');   // evidence stays out of commits (it can show private data)
const report = { url: noQuery(url), captured: [], console_errors: [], page_errors: [], failed_requests: [], blocked_requests: [], missing_selectors: [] };
let browser;
try {
  const launch = { headless: true, args: process.env.OPEN_FACTORY_BROWSER_NO_SANDBOX === '1' ? ['--no-sandbox'] : [] };
  if (process.env.OPEN_FACTORY_BROWSER) launch.executablePath = process.env.OPEN_FACTORY_BROWSER;
  browser = await pw.chromium.launch(launch);
} catch (e) { console.error('could not start a browser: ' + String(e.message).split('\n')[0]); process.exit(3); }

try {
  for (const s of sizes) {
    const ctx = await browser.newContext({ viewport: { width: s.w, height: s.h }, serviceWorkers: 'block' });
    await ctx.route('**/*', (route) => {
      const r = new URL(route.request().url());
      if (r.protocol === 'data:' || r.protocol === 'blob:' || ((r.protocol === 'http:' || r.protocol === 'https:') && okHost(r.hostname))) return route.continue();
      report.blocked_requests.push(r.protocol + '//' + r.hostname); blocked.add(route.request()); return route.abort();
    });
    const page = await ctx.newPage();
    page.on('console', (m) => { if (m.type() === 'error') report.console_errors.push({ viewport: s.name, text: m.text().slice(0, 300) }); });
    page.on('pageerror', (e) => report.page_errors.push({ viewport: s.name, text: String(e.message).slice(0, 300) }));
    const blocked = new WeakSet();
    page.on('requestfailed', (r) => { if (!blocked.has(r)) report.failed_requests.push({ viewport: s.name, url: noQuery(r.url()).slice(0, 200), reason: r.failure()?.errorText }); });
    const resp = await page.goto(url, { waitUntil: 'load', timeout: 30000 });
    if (resp && resp.status() >= 400) report.failed_requests.push({ viewport: s.name, url: noQuery(url), reason: 'HTTP ' + resp.status() });
    if (opt.wait) await page.waitForTimeout(opt.wait);
    for (const sel of opt.selectors) {
      let el;
      try { el = await page.$(sel); } catch { console.error('invalid --selector: ' + sel); await browser.close(); process.exit(2); }
      if (!el) { report.missing_selectors.push({ viewport: s.name, selector: sel }); continue; }
      const b = await el.boundingBox();
      const inView = !!b && b.x >= 0 && b.y >= 0 && b.x + b.width <= s.w + 1 && (opt.full || b.y + b.height <= s.h + 1);
      (report.selectors ||= []).push({ viewport: s.name, selector: sel, visible: await el.isVisible(), box: b, in_viewport: inView });
    }
    const file = join(out, 'shot-' + s.name + '.png');
    await page.screenshot({ path: file, fullPage: opt.full });
    report.captured.push({ viewport: s.name, file });
    await ctx.close();
  }
} catch (e) { console.error('capture failed: ' + String(e.message).split('\n')[0]); await browser.close(); process.exit(4); }
await browser.close();
if (server) server.close();
writeFileSync(join(out, 'report.json'), JSON.stringify(report, null, 2) + '\n');
const dirty = report.console_errors.length + report.page_errors.length + report.failed_requests.length + report.blocked_requests.length + report.missing_selectors.length + (report.selectors || []).filter((x) => !x.visible || !x.in_viewport).length;
console.log(JSON.stringify({ captured: report.captured.map((c) => c.file), console_errors: report.console_errors.length, page_errors: report.page_errors.length, failed_requests: report.failed_requests.length, blocked_requests: report.blocked_requests.length, missing_selectors: report.missing_selectors.length, offscreen_selectors: (report.selectors || []).filter((x) => !x.visible || !x.in_viewport).length, report: join(out, 'report.json') }));
process.exit(dirty ? 1 : 0);
