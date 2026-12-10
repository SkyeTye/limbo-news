// The shared check page: share and copy, the header menu, searching the sources, and the "On this page" rail.
// The page is complete without this script; it only adds behavior.
(() => {
  const D = JSON.parse(document.getElementById("check-data").textContent);
  const $ = (s, el = document) => el.querySelector(s);
  const $$ = (s, el = document) => [...el.querySelectorAll(s)];
  const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

  let toastTimer;
  function toast(msg) {
    const t = $("#toast");
    t.textContent = msg;
    t.classList.add("on");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => t.classList.remove("on"), 2200);
  }

  // ---- Header menu
  const menu = $("#menu"), menuBtn = $("#menu-btn");
  const closeMenu = () => { menu.hidden = true; menuBtn.setAttribute("aria-expanded", "false"); };
  menuBtn.addEventListener("click", (e) => {
    e.stopPropagation();
    menu.hidden = !menu.hidden;
    menuBtn.setAttribute("aria-expanded", String(!menu.hidden));
    if (!menu.hidden) menu.firstElementChild.focus();
  });
  document.addEventListener("click", (e) => { if (!menu.contains(e.target)) closeMenu(); });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape" && !menu.hidden) { closeMenu(); menuBtn.focus(); } });

  // ---- Sharing: the check is a link; the card is a picture.
  async function copyLink() {
    try { await navigator.clipboard.writeText(D.url); toast("Link copied"); } catch { prompt("Copy this link", D.url); }
  }
  async function shareCheck() {
    if (navigator.share && matchMedia("(pointer: coarse)").matches) {
      try { await navigator.share({ title: D.headline, text: `Is it true? “${D.claim}”`, url: D.url }); return; }
      catch (e) { if (e.name === "AbortError") return; }
    }
    copyLink();
  }
  async function downloadCard() {
    try {
      const blob = await (await fetch(D.card)).blob();
      const file = new File([blob], "limbo-check.png", { type: "image/png" });
      if (matchMedia("(pointer: coarse)").matches && navigator.canShare && navigator.canShare({ files: [file] })) {
        await navigator.share({ files: [file] });
        return;
      }
      const a = Object.assign(document.createElement("a"), { href: URL.createObjectURL(blob), download: "limbo-check.png" });
      a.click();
      toast("Card downloaded");
    } catch (e) {
      if (e.name !== "AbortError") toast("Couldn't get the card");
    }
  }
  document.addEventListener("click", (e) => {
    const t = e.target.closest("[data-act]");
    if (!t) return;
    closeMenu();
    if (t.dataset.act === "share-check") shareCheck();
    if (t.dataset.act === "copy-link") copyLink();
    if (t.dataset.act === "share-card") downloadCard();
    if (t.dataset.act === "clear") { q.value = ""; search(""); q.focus(); }
  });

  // ---- Search the sources: loose matching, so "addicted" finds "addiction" and "70" finds "70%".
  const q = $("#q");
  const STOP = new Set("a an and are as at be by did do does for from has have how i in is it its of on or that the this to was were what when where which who why with you your about".split(" "));
  const stem = (w) => w.replace(/(ions?|ings?|ed|es|s|ly|y)$/, "") || w;
  const keys = (s) => (String(s || "").toLowerCase().match(/[\p{L}\p{N}]+/gu) || []).filter((w) => !STOP.has(w)).map(stem).filter((w) => w.length > 1);
  const hit = (q, t) => t === q || (q.length >= 3 && (t.startsWith(q) || (q.startsWith(t) && t.length >= 4)));
  const items = $$(".source").map((el) => {
    const s = D.sources[+el.dataset.i];
    return { el, keys: keys([s.name, s.title, s.passage, s.tells, s.kind_name, s.maker].join(" ")), nodes: $$("blockquote, .tells-text, .src-name, .src-title", el).map((n) => [n, n.innerHTML, n.textContent]) };
  });
  function mark(text, qk) {
    return text.split(/([\p{L}\p{N}%]+)/u).map((w) => {
      const k = stem(w.toLowerCase().replace(/%$/, ""));
      return k.length > 1 && qk.some((x) => hit(x, k)) ? `<mark>${esc(w)}</mark>` : esc(w);
    }).join("");
  }
  function search(text) {
    const qk = keys(text);
    let n = 0;
    for (const it of items) {
      const ok = !qk.length || qk.some((x) => it.keys.some((t) => hit(x, t)));
      it.el.classList.toggle("hide", !ok);
      if (ok && qk.length) n++;
      for (const [node, html, plain] of it.nodes) {
        // Only text nodes are rewritten; the source link keeps its icon.
        if (node.classList.contains("src-name")) node.firstChild.textContent = plain;
        else node.innerHTML = qk.length && ok ? mark(plain, qk) : html;
      }
    }
    const box = $("#results");
    box.innerHTML = !qk.length ? "" : n
      ? `${n} of ${items.length} sources mention “${esc(text.trim())}”.<button data-act="clear">Show all</button>`
      : `No source mentions “${esc(text.trim())}”.<button data-act="clear">Show all</button>`;
  }
  if (q) {
    let timer;
    q.addEventListener("input", () => { clearTimeout(timer); timer = setTimeout(() => search(q.value), 120); });
    q.addEventListener("keydown", (e) => { if (e.key === "Escape") { q.value = ""; search(""); } });
  }

  // ---- "On this page": mark the section you're reading.
  const links = $$(".toc a");
  if (links.length && "IntersectionObserver" in window) {
    const byId = new Map(links.map((a) => [a.getAttribute("href").slice(1), a]));
    const io = new IntersectionObserver((entries) => {
      for (const e of entries) if (e.isIntersecting) {
        links.forEach((a) => a.classList.remove("on"));
        byId.get(e.target.id)?.classList.add("on");
      }
    }, { rootMargin: "-30% 0px -60% 0px" });
    byId.forEach((_, id) => { const s = document.getElementById(id); if (s) io.observe(s); });
  }
})();
