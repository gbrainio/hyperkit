// Builds the Hyperkit site into _site/.
//
//   npm run build            # write _site/
//   npm run serve            # build, then serve it at http://localhost:4400/
//
// The home page is templates/index.html. Every other page is a markdown file
// from the repository (the README, docs/*.md, the LICENSE), rendered into
// templates/doc.html: the file stays the source, the site only frames it.
//
// Share cards: each page carries one (`.og-card` in templates/layout.html),
// hidden on the page and shown alone while OpenGraph+ captures it. With
// OGPLUS_ID set, og:image is OpenGraph+'s capture of the page. Without it,
// the build draws the same card itself with Chrome, when Chrome is there, so
// a page never shares as a bare link.

import { readFileSync, readdirSync, writeFileSync, mkdirSync, rmSync, cpSync, existsSync, mkdtempSync, statSync } from "node:fs";
import { dirname, join, posix, extname } from "node:path";
import { fileURLToPath } from "node:url";
import { createServer } from "node:http";
import { spawn } from "node:child_process";
import { tmpdir } from "node:os";
import { Marked } from "marked";
import hljs from "highlight.js/lib/common";
import elixir from "highlight.js/lib/languages/elixir";

hljs.registerLanguage("elixir", elixir);

const SITE = dirname(fileURLToPath(import.meta.url));
const REPO = join(SITE, "..");
const OUT = join(SITE, "_site");

const ORIGIN = process.env.SITE_ORIGIN || "https://hyperkit.app";
const BASE = process.env.SITE_BASE || "/";
const OGPLUS = process.env.OGPLUS_ID || ""; // e.g. "abc123de", from `ogplus site create`
const GITHUB = "https://github.com/hyperkitapp/hyperkit";

// The pages, in reading order. A markdown page's heading and lede come from
// its own `# Title` and first paragraph unless the page names its own (a
// title the site's voice can't carry, such as one with an em dash).
const DOCS = [
  { src: "README.md", path: "docs/", nav: "Guide", kicker: "Guide", heading: "The Hyperkit guide",
    label: "Guide" },
  { src: "docs/protocol.md", path: "docs/protocol/", nav: "Protocol", kicker: "Reference",
    heading: "The Hyperkit protocol", label: "Reference",
    lede: "What a server says and what the app does with it: attributes, meta tags, response headers and four window events. Written for Rails, Laravel and any server that is not Phoenix." },
  { src: "docs/interfaces.md", path: "docs/interfaces/", nav: "Interfaces", kicker: "Reference",
    heading: "The two transports", label: "Reference",
    lede: "What LiveView's JavaScript runtime and WebKit each fire, what each cannot see, and the narrow protocol between them." },
  { src: "docs/extensions.md", path: "docs/extensions/", nav: "Extensions", kicker: "Reference",
    heading: "Extensions", label: "Reference",
    lede: "What the app adds to HTML that a browser cannot do on the device, starting with speech to text: its four parts and where each lives." },
  { src: "LICENSE", path: "license/", nav: "License", kicker: "License", heading: "MIT License",
    label: "License", lede: "Hyperkit's code is free to use, change and ship, with the copyright notice kept.", plain: true },
];

const HOME = {
  path: "", template: "index.html", label: "Open source", nav: "home",
  title: "Hyperkit: native apps from the HTML you already render",
  og_title: "Native apps from the HTML you already render",
  description: "Your pages stay HTML in a web view. The tab bar, navigation stacks, sheets, toolbar, sidebar and Mac windows are drawn by SwiftUI, from attributes a browser ignores.",
};

// The other pages written as HTML templates.
const PAGES = [
  HOME,
  { path: "how-it-works/", template: "how.html", label: "How it works", nav: "how",
    title: "How Hyperkit works", og_title: "How Hyperkit works",
    description: "The page declares its native frame with attributes, meta tags and headers a browser ignores. The app reads them from two places, resolves them in one, and draws the platform's own chrome." },
  { path: "start/", template: "start.html", label: "Quick start", nav: "start",
    title: "Quick start · Hyperkit", og_title: "From a web app to a running app",
    description: "Hand the work to a coding agent with one prompt, or add the package, write the app and mark up what your server already renders." },
];

// Pages written in markdown that are not docs: About, and every file in
// content/articles, newest first. An article's file name is its date and
// its address: 2026-12-14-some-title.md is /articles/some-title/.
const ABOUT = { src: "site/content/about.md", path: "about/", kicker: "About", label: "About", nav: "about" };
// The features, in the order of their files: 01-the-bar.md is
// /features/the-bar/. A file may name its card's label in its first line:
// <!-- label: The bar -->.
const FEATURES = readdirSync(join(SITE, "content", "features"))
  .filter((f) => /^\d{2}-.+\.md$/.test(f)).sort()
  .map((f) => {
    const src = `site/content/features/${f}`;
    const label = (readFileSync(join(REPO, src), "utf8").match(/^<!-- label: (.+?) -->/) || [])[1] || f.slice(3, -3);
    return { src, label, path: `features/${f.slice(3, -3)}/`, nav: "features" };
  });
const ARTICLES = readdirSync(join(SITE, "content", "articles"))
  .filter((f) => /^\d{4}-\d{2}-\d{2}-.+\.md$/.test(f)).sort().reverse()
  .map((f) => ({ src: `site/content/articles/${f}`, date: f.slice(0, 10), path: `articles/${f.slice(11, -3)}/`,
    kicker: "Article", label: "Article", nav: "articles" }));

// ---------------------------------------------------------------- templates

const tpl = (name) => readFileSync(join(SITE, "templates", name), "utf8");
const esc = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);

// One pass, so nothing a value carries (a `{{` in a code sample) is read as
// a tag: {{name}} escaped, {{{name}}} as is, {{> diagram}} an SVG include.
function render(template, vars) {
  return template.replace(/\{\{\{(\w+)\}\}\}|\{\{> ([\w-]+)\}\}|\{\{(\w+)\}\}/g, (_, raw, inc, name) => {
    if (inc) return tpl(`diagrams/${inc}.svg`).trim();
    const key = raw || name;
    if (!(key in vars)) throw new Error(`template needs {{${key}}}`);
    return raw ? vars[key] : esc(vars[key]);
  });
}

// ---------------------------------------------------------------- markdown

const slug = (s) => s.toLowerCase().replace(/<[^>]+>/g, "").replace(/&[a-z]+;/g, "").replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");

// A link in a markdown file points where the file sits in the repository.
// One to another rendered file becomes its page; any other relative link
// goes to the file on GitHub.
function linkFor(href, fromSrc) {
  if (/^([a-z]+:|#|\/\/)/i.test(href)) return href;
  const [path, hash] = href.split("#");
  const resolved = posix.normalize(posix.join(posix.dirname(fromSrc), path));
  const page = [...DOCS, ABOUT, ...ARTICLES, ...FEATURES].find((d) => d.src === resolved);
  if (page) return BASE + page.path + (hash ? `#${hash}` : "");
  return `${GITHUB}/blob/main/${resolved}${hash ? `#${hash}` : ""}`;
}

function markdown(src) {
  const toc = [];
  const seen = new Map();
  const marked = new Marked({
    gfm: true,
    renderer: {
      heading({ tokens, depth }) {
        const html = this.parser.parseInline(tokens);
        let id = slug(html) || "section";
        const n = seen.get(id) || 0; seen.set(id, n + 1); if (n) id += `-${n}`;
        if (depth === 2 || depth === 3) toc.push({ depth, id, html });
        return `<h${depth} id="${id}"><a class="anchor" href="#${id}" aria-hidden="true" tabindex="-1">#</a>${html}</h${depth}>\n`;
      },
      code({ text, lang }) {
        const language = (lang || "").split(/\s/)[0];
        const known = language && hljs.getLanguage(language);
        const body = known ? hljs.highlight(text, { language }).value : esc(text);
        return `<pre class="code"><code class="hljs${known ? ` language-${language}` : ""}">${body}</code></pre>\n`;
      },
      link({ href, title, tokens }) {
        const text = this.parser.parseInline(tokens);
        const url = linkFor(href, src);
        return `<a href="${esc(url)}"${title ? ` title="${esc(title)}"` : ""}>${text}</a>`;
      },
    },
  });

  const text = readFileSync(join(REPO, src), "utf8");
  // The file's own title and first paragraph become the page's head.
  let h1 = null, first = null;
  const tokens = marked.lexer(text);
  const i = tokens.findIndex((t) => t.type === "heading" && t.depth === 1);
  if (i >= 0) { h1 = tokens[i].text; tokens.splice(i, 1); }
  const j = tokens.findIndex((t) => t.type === "paragraph");
  if (j >= 0 && j <= 1) { first = marked.parser([tokens[j]]); tokens.splice(j, 1); }
  // Tables scroll inside their own frame on a phone, never the page.
  const body = marked.parser(tokens).replace(/<table>/g, '<div class="table-wrap"><table>').replace(/<\/table>/g, "</table></div>");
  return { h1, first, body, toc };
}

// ---------------------------------------------------------------- pages

const pageUrl = (path) => ORIGIN + BASE + path;
const ogImage = (path) => OGPLUS ? `https://${OGPLUS}.ogplus.net${BASE}${path}` : `${ORIGIN}${BASE}og/${path ? slug(path) : "home"}.png`;
const firstSentences = (html, max = 180) => {
  // Entities are decoded here, once: the result is escaped again where it is used.
  const plain = html.replace(/<[^>]+>/g, "").replace(/\s+/g, " ")
    .replace(/&#39;/g, "'").replace(/&quot;/g, '"').replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&amp;/g, "&").trim();
  // A sentence ends at . ! or ? followed by a space or the end, so "Info.plist" is one word.
  const parts = plain.split(/(?<=[.!?])\s+/).map((p) => p + " ");
  let out = "";
  for (const p of parts) { if ((out + p).trim().length > max) break; out += p; }
  return (out || plain.slice(0, max)).trim();
};

function layout(page, content) {
  return render(tpl("layout.html"), {
    title: page.title, description: page.description, url: pageUrl(page.path),
    og_title: page.og_title, og_label: page.label, og_sub: page.og_sub, og_image: ogImage(page.path),
    base: BASE, body_class: page.body_class || "",
    ...Object.fromEntries(["features", "how", "docs", "start", "articles", "about"].map((n) => [`nav_${n}`,
      (page.nav || (page.path.startsWith("docs/") || page.path.startsWith("license/") ? "docs" : "")) === n ? ' aria-current="page"' : ""])),
    content,
  });
}

function write(path, html) {
  const file = join(OUT, path, "index.html");
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, html);
}

rmSync(OUT, { recursive: true, force: true });
mkdirSync(OUT, { recursive: true });
cpSync(join(SITE, "static"), OUT, { recursive: true });

const built = [];

// The features: each a page that stands alone (a link to send), in a set
// with a previous and a next; the home page and /features/ show them all.
const featureCards = FEATURES.map((f) => {
  const md = markdown(f.src);
  f.heading = md.h1; f.md = md;
  f.lede = md.first ? firstSentences(md.first, 240) : "";
  return `    <article class="bet">
      <p class="bet-label">${esc(f.label)}</p>
      <h3><a href="${BASE}${f.path}">${esc(f.heading)}</a></h3>
      <p>${esc(f.lede)}</p>
    </article>`;
}).join("\n");
const diagrams = (html) => html.replace(/<p>\{\{&gt; ([\w-]+)\}\}<\/p>/g, (_, name) => `<figure class="diagram">${tpl(`diagrams/${name}.svg`).trim()}</figure>`);
FEATURES.forEach((f, n) => {
  const prev = FEATURES[n - 1], next = FEATURES[n + 1];
  const content = render(tpl("feature.html"), {
    kicker: `Feature ${n + 1} of ${FEATURES.length} · ${f.label}`, heading: f.heading,
    lede: f.lede ? `      <p class="doc-lede">${esc(firstSentences(f.md.first, 400))}</p>` : "",
    body: diagrams(f.md.body), base: BASE,
    prev: prev ? `      <a class="prev" href="${BASE}${prev.path}"><span>Previous</span>← ${esc(prev.heading)}</a>` : `      <a class="prev" href="${BASE}features/"><span>All</span>← Features</a>`,
    next: next ? `      <a class="next" href="${BASE}${next.path}"><span>Next</span>${esc(next.heading)} →</a>` : `      <a class="next" href="${BASE}start/"><span>Try it</span>Quick start →</a>`,
  });
  write(f.path, layout({
    path: f.path, label: f.label, nav: "features", title: `${f.heading} · Hyperkit`, og_title: f.heading,
    description: firstSentences(esc(f.lede || HOME.description), 300), og_sub: firstSentences(esc(f.lede), 180), body_class: "docs",
  }, content));
  built.push(f.path);
});
{
  const content = `<section class="section page-head">
  <header class="section-head">
    <p class="num">Features</p>
    <h1 id="page-title">What a page can declare</h1>
    <p>Each one is told through the same app, a grocery delivery service, and each one is something a browser ignores.</p>
  </header>
  <div class="bets features">
${featureCards}
  </div>
</section>`;
  const page = { path: "features/", label: "Features", nav: "features", title: "Features · Hyperkit", og_title: "What a page can declare",
    description: "Tabs, the bar, sheets and windows, previews, warm screens, panes, pictures and files, dictation and purchases, each declared by the page." };
  write(page.path, layout({ ...page, og_sub: page.description, body_class: "page" }, content));
  built.push(page.path);
}

// The template pages. The starter prompt is one file in the repository;
// the quick start shows it and copies it.
const prompt = readFileSync(join(REPO, "PROMPT.md"), "utf8").trim();
for (const page of PAGES) {
  const content = render(tpl(page.template), { base: BASE, prompt, features: featureCards });
  write(page.path, layout({ ...page, og_sub: page.description, body_class: page === HOME ? "home" : "page" }, content));
  built.push(page.path);
}

// About and the articles: a markdown file in an article's frame, with no
// docs column beside it.
const dateWords = (d) => new Date(`${d}T12:00:00Z`).toLocaleDateString("en-US", { year: "numeric", month: "long", day: "numeric", timeZone: "UTC" });
for (const page of [ABOUT, ...ARTICLES]) {
  const md = markdown(page.src);
  const heading = md.h1;
  const lede = md.first ? firstSentences(md.first, 400) : "";
  const content = render(tpl("article.html"), {
    kicker: page.date ? `Article · ${dateWords(page.date)}` : page.kicker, heading,
    lede: lede ? `      <p class="doc-lede">${esc(lede)}</p>` : "",
    source: page.src, source_url: `${GITHUB}/blob/main/${page.src}`, edit_url: `${GITHUB}/edit/main/${page.src}`,
    body: md.body, base: BASE,
  });
  write(page.path, layout({
    path: page.path, label: page.label, nav: page.nav, title: `${heading} · Hyperkit`, og_title: heading,
    description: firstSentences(esc(lede || HOME.description), 300), og_sub: firstSentences(esc(lede || ""), 180), body_class: "docs",
  }, content));
  built.push(page.path);
}

// The articles' index.
{
  const list = ARTICLES.map((a) => {
    const md = markdown(a.src);
    return `    <li class="article-item">
      <p class="num">${esc(dateWords(a.date))}</p>
      <h2><a href="${BASE}${a.path}">${esc(md.h1)}</a></h2>
      <p>${esc(md.first ? firstSentences(md.first, 240) : "")}</p>
    </li>`;
  }).join("\n");
  const content = `<section class="section page-head">
  <header class="section-head">
    <p class="num">Articles</p>
    <h1 id="page-title">Articles</h1>
    <p>Why Hyperkit is the way it is, and how it compares with what came before. Each one is a markdown file in the repository.</p>
  </header>
  <ol class="articles">
${list}
  </ol>
</section>`;
  const page = { path: "articles/", label: "Articles", nav: "articles", title: "Articles · Hyperkit", og_title: "Articles",
    description: "Why Hyperkit is the way it is, and how it compares with what came before." };
  write(page.path, layout({ ...page, og_sub: page.description, body_class: "page" }, content));
  built.push(page.path);
}

// The markdown pages.
DOCS.forEach((doc, n) => {
  let heading, ledeHtml, body, toc = [];
  if (doc.plain) {
    heading = doc.heading;
    body = `<pre class="plain">${esc(readFileSync(join(REPO, doc.src), "utf8"))}</pre>`;
  } else {
    const md = markdown(doc.src);
    heading = doc.heading || md.h1;
    ledeHtml = md.first;
    body = md.body;
    toc = md.toc;
  }
  const lede = doc.lede || (ledeHtml ? firstSentences(ledeHtml, 400) : "");
  const tocHtml = toc.length
    ? `    <p class="doc-side-label">On this page</p>\n    <ol class="toc">\n${toc.map((t) => `      <li class="toc-${t.depth}"><a href="#${t.id}">${t.html}</a></li>`).join("\n")}\n    </ol>`
    : "";
  const nav = DOCS.map((d) => `      <a href="${BASE}${d.path}"${d === doc ? ' aria-current="page"' : ""}>${esc(d.nav)}</a>`).join("\n");
  const next = DOCS[n + 1]
    ? `      <a class="next" href="${BASE}${DOCS[n + 1].path}"><span>Next</span>${esc(DOCS[n + 1].heading)} →</a>`
    : `      <a class="next" href="${BASE}"><span>Back to</span>The overview →</a>`;
  const content = render(tpl("doc.html"), {
    kicker: doc.kicker, heading, lede: lede ? `      <p class="doc-lede">${esc(lede)}</p>` : "",
    source: doc.src, source_url: `${GITHUB}/blob/main/${doc.src}`, edit_url: `${GITHUB}/edit/main/${doc.src}`,
    doc_nav: nav, toc: tocHtml, body, next,
  });
  const og_sub = firstSentences(esc(lede || ""), 180);
  write(doc.path, layout({
    path: doc.path, label: doc.label, title: `${heading} · Hyperkit`, og_title: heading,
    description: firstSentences(esc(lede || HOME.description), 300), og_sub, body_class: "docs",
  }, content));
  built.push(doc.path);
});

console.log(`built ${built.length} pages into _site/ (served at ${BASE}): ${built.map((p) => "/" + p).join(" ")}`);

// ---------------------------------------------------------------- serving and cards

function serve(port) {
  const types = { ".html": "text/html; charset=utf-8", ".css": "text/css", ".svg": "image/svg+xml", ".png": "image/png", ".webp": "image/webp", ".woff2": "font/woff2", ".txt": "text/plain" };
  return createServer((req, res) => {
    let p = decodeURIComponent(new URL(req.url, "http://x").pathname);
    if (!p.startsWith(BASE)) { res.writeHead(302, { location: BASE }); return res.end(); }
    p = join(OUT, p.slice(BASE.length));
    if (existsSync(p) && statSync(p).isDirectory()) p = join(p, "index.html");
    if (!existsSync(p)) { res.writeHead(404); return res.end("not found"); }
    res.writeHead(200, { "content-type": types[extname(p)] || "application/octet-stream" });
    res.end(readFileSync(p));
  }).listen(port);
}

const chromePath = [process.env.CHROME, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "/usr/bin/google-chrome", "/usr/bin/chromium"].find((c) => c && existsSync(c));

async function drawCards() {
  if (OGPLUS || !chromePath) {
    console.log(OGPLUS ? "cards: OpenGraph+ captures them" : "cards: no Chrome here, so pages share the site card");
    return;
  }
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const port = 4900 + Math.floor(Math.random() * 400);
  const server = serve(port);
  const dbg = port + 500;
  const chrome = spawn(chromePath, ["--headless=new", "--hide-scrollbars", "--no-sandbox", `--remote-debugging-port=${dbg}`, `--user-data-dir=${mkdtempSync(join(tmpdir(), "cards-"))}`, "about:blank"], { stdio: "ignore" });
  try {
    let target;
    for (let i = 0; i < 60 && !target; i++) { await sleep(200); target = await fetch(`http://127.0.0.1:${dbg}/json`).then((r) => r.json()).then((l) => l.find((t) => t.type === "page")).catch(() => null); }
    const ws = new WebSocket(target.webSocketDebuggerUrl);
    await new Promise((r) => ws.addEventListener("open", r));
    let id = 0; const wait = new Map();
    ws.addEventListener("message", (e) => { const m = JSON.parse(e.data); wait.get(m.id)?.(m.result); });
    const send = (method, params = {}) => new Promise((r) => { const i = ++id; wait.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
    // The size OpenGraph+ captures at, drawn at 1.5x: a 1200 x 627 card.
    await send("Emulation.setDeviceMetricsOverride", { width: 800, height: 418, deviceScaleFactor: 1.5, mobile: false });
    await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-reduced-motion", value: "reduce" }] });
    mkdirSync(join(OUT, "og"), { recursive: true });
    for (const path of built) {
      await send("Page.navigate", { url: `http://127.0.0.1:${port}${BASE}${path}` });
      await sleep(900);
      await send("Runtime.evaluate", { expression: "document.documentElement.setAttribute('data-ogplus', '')" });
      await sleep(500);
      const { data } = await send("Page.captureScreenshot", { format: "png" });
      writeFileSync(join(OUT, "og", `${path ? slug(path) : "home"}.png`), Buffer.from(data, "base64"));
    }
    ws.close();
    console.log(`cards: drew ${built.length} into _site/og/`);
  } finally {
    chrome.kill("SIGKILL");
    server.close();
  }
}

await drawCards();

if (process.argv.includes("--serve")) {
  serve(4400);
  console.log(`serving http://localhost:4400${BASE}`);
}
