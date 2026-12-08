// The shared check page: swipe between Verdict and Evidence, flip the verdict card, search the sources,
// open a source or where it started, share. No framework; the page is already rendered by the server.
(() => {
  const D = JSON.parse(document.getElementById("check-data").textContent);
  const $ = (s, el = document) => el.querySelector(s);
  const $$ = (s, el = document) => [...el.querySelectorAll(s)];
  const body = document.body, root = document.documentElement;
  const pager = $("#pager"), bottomBar = $("#bottom-bar"), bottomInput = $("#bottom-bar input");
  const desk = matchMedia("(min-width: 960px)");
  const buzz = (ms = 8) => navigator.vibrate && navigator.vibrate(ms);
  const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

  let toastTimer;
  function toast(msg) {
    const t = $("#toast");
    t.textContent = msg;
    t.classList.add("on");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => t.classList.remove("on"), 2200);
  }

  // ---- Sides (phone): the pager's scroll drives everything, so a swipe and a tap feel the same.
  let side = "verdict";
  function setSide(s) {
    if (s === side) return;
    side = s;
    body.classList.toggle("side-verdict", s === "verdict");
    body.classList.toggle("side-evidence", s === "evidence");
    $$(".toggle button").forEach((b) => b.setAttribute("aria-selected", String(b.dataset.side === s)));
    const ph = s === "evidence" ? "Search the sources" : "Ask a follow-up";
    bottomInput.placeholder = ph;
    bottomInput.setAttribute("aria-label", ph);
    bottomInput.type = s === "evidence" ? "search" : "text";
    $("#verdict").inert = !desk.matches && s !== "verdict";
    $("#evidence").inert = !desk.matches && s !== "evidence";
    history.replaceState(null, "", s === "evidence" ? "#evidence" : location.pathname + location.search);
    buzz(6);
  }
  function go(s, smooth = true) {
    if (desk.matches) {
      if (s === "evidence") $("#evidence").scrollIntoView({ behavior: smooth ? "smooth" : "auto" });
      return;
    }
    pager.scrollTo({ left: s === "evidence" ? pager.clientWidth : 0, behavior: smooth ? "smooth" : "auto" });
  }
  pager.addEventListener("scroll", () => {
    if (desk.matches) return;
    const ev = Math.max(0, Math.min(1, pager.scrollLeft / Math.max(pager.clientWidth, 1)));
    root.style.setProperty("--ev", ev.toFixed(3));
    setSide(ev > 0.5 ? "evidence" : "verdict");
  }, { passive: true });
  $$(".toggle button").forEach((b) => b.addEventListener("click", () => go(b.dataset.side)));
  desk.addEventListener("change", () => { root.style.setProperty("--ev", "0"); $("#verdict").inert = $("#evidence").inert = false; });
  $("#evidence").inert = !desk.matches;
  if (location.hash === "#evidence") requestAnimationFrame(() => go("evidence", false));

  // ---- The verdict card flips to show the parts.
  const flip = $("#flip");
  const turn = () => {
    flip.classList.toggle("flipped");
    flip.setAttribute("aria-label", flip.classList.contains("flipped") ? "Each part, answered. Tap to flip back." : "Verdict card. Tap to see each part.");
    buzz(10);
  };
  flip.addEventListener("click", turn);
  flip.addEventListener("keydown", (e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); turn(); } });

  // ---- Menu
  const menu = $("#menu"), menuBtn = $("#menu-btn");
  const closeMenu = () => { menu.hidden = true; menuBtn.setAttribute("aria-expanded", "false"); };
  menuBtn.addEventListener("click", (e) => {
    e.stopPropagation();
    menu.hidden = !menu.hidden;
    menuBtn.setAttribute("aria-expanded", String(!menu.hidden));
  });
  document.addEventListener("click", (e) => { if (!menu.contains(e.target)) closeMenu(); });

  // ---- Sharing: the full check is a link; the card is the picture.
  async function copyLink() {
    try { await navigator.clipboard.writeText(D.url); toast("Link copied"); } catch { prompt("Copy this link", D.url); }
  }
  async function shareCheck() {
    if (navigator.share) {
      try { await navigator.share({ title: D.headline, text: `Is it true? “${D.claim}”`, url: D.url }); return; } catch (e) { if (e.name === "AbortError") return; }
    }
    copyLink();
  }
  async function shareCard() {
    toast("Getting the card…");
    try {
      const blob = await (await fetch(D.card)).blob();
      const file = new File([blob], "limbo-check.png", { type: "image/png" });
      if (navigator.canShare && navigator.canShare({ files: [file] })) {
        await navigator.share({ files: [file], title: D.headline, url: D.url });
        return;
      }
      const a = Object.assign(document.createElement("a"), { href: URL.createObjectURL(blob), download: "limbo-check.png" });
      a.click();
      toast("Card saved");
    } catch (e) {
      if (e.name !== "AbortError") toast("Couldn't get the card");
    }
  }

  // ---- Search: loose matching, so "addicted" finds "addiction" and "70" finds "70%".
  const STOP = new Set("a an and are as at be by did do does for from has have how i in is it its of on or that the this to was were what when where which who why with you your about".split(" "));
  const stem = (w) => w.replace(/(ions?|ings?|ed|es|s|ly|y)$/, "") || w;
  const words = (s) => (String(s || "").toLowerCase().match(/[\p{L}\p{N}]+/gu) || []).filter((w) => !STOP.has(w));
  const keys = (s) => words(s).map(stem).filter((w) => w.length > 1);
  function matches(qk, text) {
    const tk = keys(text);
    let n = 0;
    for (const q of qk) if (tk.some((t) => t === q || (q.length >= 3 && (t.startsWith(q) || q.startsWith(t) && t.length >= 4)))) n++;
    return n;
  }
  const docs = $$(".source").map((el) => {
    const s = D.sources[+el.dataset.ref];
    return { el, kind: "source", text: [s.name, s.title, s.passage, s.tells, s.kind_name, s.maker].join(" "), orig: new Map() };
  }).concat($$(".doc").map((el) => ({ el, kind: "doc", text: el.dataset.search, orig: new Map() })));
  function highlight(d, qk) {
    $$("q, .tells, b, summary > span:first-child", d.el).forEach((n) => {
      if (!d.orig.has(n)) d.orig.set(n, n.textContent);
      const raw = d.orig.get(n);
      n.innerHTML = !qk ? esc(raw) : raw.split(/([\p{L}\p{N}%]+)/u).map((w) => {
        const k = stem(w.toLowerCase().replace(/%$/, ""));
        return k.length > 1 && qk.some((q) => k === q || (q.length >= 3 && (k.startsWith(q) || q.startsWith(k) && k.length >= 4))) ? `<mark>${esc(w)}</mark>` : esc(w);
      }).join("");
    });
  }
  function search(q) {
    const qk = keys(q);
    const box = $("#results");
    let hits = 0;
    for (const d of docs) {
      const n = qk.length ? matches(qk, d.text) : 1;
      d.el.classList.toggle("hide", qk.length > 0 && n === 0);
      if (qk.length && n) { hits++; if (d.kind === "doc") d.el.open = true; }
      highlight(d, qk.length ? qk : null);
    }
    const on = qk.length > 0;
    $$(".settle").forEach((c) => c.classList.toggle("hide", on && !$$(".doc:not(.hide)", c).length));
    const srcLabel = $("#src-label");
    if (srcLabel) srcLabel.classList.toggle("hide", on && !$$(".source:not(.hide)").length);
    if (!on) { box.hidden = true; return 0; }
    box.hidden = false;
    box.innerHTML = hits
      ? `<span>${hits} ${hits === 1 ? "place mentions" : "places mention"} “${esc(q)}”</span><button data-act="clear">Show all</button>`
      : `<span>Nothing in these sources mentions “${esc(q)}”.</span><button data-act="clear">Show all</button>`;
    return hits;
  }
  const clearSearch = () => { $$("input[name=q]").forEach((i) => { if (i.type === "search") i.value = ""; }); search(""); };

  // ---- Follow-ups. The web page can't answer them yet, so it says so and points to what the sources say.
  function ask(q) {
    q = q.trim();
    if (!q) return;
    q = q[0].toUpperCase() + q.slice(1);
    if (!/[?.!]$/.test(q)) q += "?";
    const qk = keys(q);
    const n = qk.length ? docs.filter((d) => matches(qk, d.text)).length : 0;
    const card = document.createElement("div");
    card.className = "wcard you";
    card.innerHTML = `<p class="label">You asked</p><p class="q">${esc(q)}</p>` +
      (n ? `<p><button class="link" data-find="${esc(q)}">${n} ${n === 1 ? "place in the evidence speaks" : "places in the evidence speak"} to this →</button></p>` : "") +
      `<p class="dim">Limbo answers follow-ups in the app. This page can only search what the check already found.</p>`;
    $("#thread").append(card);
    card.scrollIntoView({ behavior: "smooth", block: "nearest" });
    buzz(8);
  }
  function findInEvidence(q) {
    $$("form[data-mode=search] input").forEach((i) => (i.value = q));
    if (!desk.matches) { bottomInput.value = q; go("evidence"); }
    else $("#evidence").scrollIntoView({ behavior: "smooth" });
    search(q);
  }

  function submit(mode, input) {
    const q = input.value;
    if (mode === "search") { search(q); input.blur(); return; }
    // Asking on the Verdict side: if it reads like a search (one or two words), search instead.
    input.value = "";
    input.blur();
    if (keys(q).length <= 2 && !/\?\s*$/.test(q)) return findInEvidence(q);
    ask(q);
  }
  $$("form.bar").forEach((f) => {
    const input = $("input", f);
    const mode = () => f.dataset.mode || (side === "evidence" ? "search" : "ask");
    f.addEventListener("submit", (e) => { e.preventDefault(); submit(mode(), input); });
    input.addEventListener("input", () => { if (mode() === "search") search(input.value); });
    input.addEventListener("focus", () => body.classList.add("typing"));
    input.addEventListener("blur", () => setTimeout(() => body.classList.remove("typing"), 120));
  });

  // ---- Sheets: one source, or where the story started.
  const sheet = $("#sheet"), sheetBody = $("#sheet-body");
  let lastFocus;
  function openSheet(html) {
    lastFocus = document.activeElement;
    sheetBody.innerHTML = html;
    sheet.hidden = false;
    $(".close", sheet).focus();
    buzz(6);
  }
  function closeSheet() { sheet.hidden = true; lastFocus && lastFocus.focus(); }
  const ne = '<svg viewBox="0 0 24 24" style="width:15px;height:15px"><path d="M7 17L17 7M8 7h9v9"/></svg>';
  function sourceSheet(s) {
    return `<div style="display:flex;gap:8px;align-items:center">${s.kind_name ? `<span class="chip" style="--c:${esc(s.color)}">${esc(s.kind_name)}</span>` : ""}${s.date ? `<span class="mono dim">${esc(s.date)}</span>` : ""}</div>
      <h3 id="sheet-title">${esc(s.name)}</h3>${s.title && s.title !== s.name ? `<p class="sub">${esc(s.title)}</p>` : ""}
      ${s.passage ? `<div class="paper"><p class="mono">WHAT IT SAYS, WORD FOR WORD</p>“${esc(s.passage)}”</div>` : ""}
      ${s.tells ? `<div class="sec"><p class="label">What it tells us</p><p>${esc(s.tells)}</p></div>` : ""}
      ${s.maker ? `<div class="sec"><p class="label">Who made it</p><p>${esc(s.maker)}</p>${s.stake ? `<p class="dim">${esc(s.stake)}</p>` : ""}</div>` : ""}
      <a class="pill" href="${esc(s.url)}" target="_blank" rel="noopener nofollow">Read it yourself ${ne}</a>`;
  }
  function startedSheet() {
    const o = D.origin;
    const trail = D.trail.map((s) => `<li><button data-src="${esc(s.ref)}" style="--c:${esc(s.color)}"><span class="dot"></span><span style="flex:1"><b>${esc(s.name)}</b>${s.tells ? `<span class="t">${esc(s.tells)}</span>` : ""}</span><svg class="ne" viewBox="0 0 12 12"><path d="M4.5 3l3 3-3 3"/></svg></button></li>`).join("");
    return `<p class="label">Where it started</p><h3 id="sheet-title">${esc(D.started)}</h3>
      ${D.who && D.who !== D.started ? `<p class="sub">${esc(D.who)}</p>` : ""}
      ${D.changed.length ? `<div class="sec"><p class="label">What changed on the way</p>${D.changed.map((c) => `<p>${esc(c)}</p>`).join("")}</div>` : ""}
      ${trail ? `<div class="sec"><p class="label">The trail back, newest first</p><ul class="trail">${trail}</ul></div>` : ""}
      ${o ? `<a class="pill" href="${esc(o.url)}" target="_blank" rel="noopener nofollow">Go to where it started ${ne}</a>` : ""}`;
  }
  const byRef = (ref) => D.sources.find((s) => s.ref === ref);

  // ---- One click handler for everything with a data-act.
  document.addEventListener("click", (e) => {
    const t = e.target.closest("[data-act],[data-ref],[data-q],[data-find],[data-src]");
    if (!t) return;
    if (t.dataset.ref !== undefined && t.classList.contains("source")) return openSheet(sourceSheet(D.sources[+t.dataset.ref]));
    if (t.dataset.src) { const s = byRef(t.dataset.src); if (s) openSheet(sourceSheet(s)); return; }
    if (t.dataset.q) return ask(t.dataset.q);
    if (t.dataset.find) return findInEvidence(t.dataset.find);
    switch (t.dataset.act) {
      case "share-check": closeMenu(); return shareCheck();
      case "copy-link": closeMenu(); return copyLink();
      case "share-card": return shareCard();
      case "to-evidence": return go("evidence");
      case "started": return openSheet(startedSheet());
      case "close": return closeSheet();
      case "clear": return clearSearch();
    }
  });
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") { if (!sheet.hidden) closeSheet(); closeMenu(); }
  });
})();
