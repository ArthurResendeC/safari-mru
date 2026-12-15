import css from "./overlay.css";
import { api, type Message, type SwitcherData, type SwitcherTab } from "./types.ts";

/** Tempo segurando Ctrl antes de mostrar o overlay (toque rápido troca direto). */
const OPEN_DELAY_MS = 100;

interface Session {
  /** Passos a partir do tab atual: 1 = anterior na ordem de uso, -1 = o mais antigo. */
  steps: number;
  data?: SwitcherData;
  dataPromise: Promise<SwitcherData | undefined>;
  wantShow: boolean;
  openTimer: ReturnType<typeof setTimeout>;
}

let session: Session | null = null;
let host: HTMLElement | null = null;
let cardsEl: HTMLElement | null = null;

function send<T>(msg: Message): Promise<T | undefined> {
  return (api.runtime.sendMessage(msg) as Promise<T>).catch((e) => {
    console.warn("[SafariMRU]", msg.type, e);
    return undefined;
  });
}

function selectedIndex(s: Session, n: number) {
  return ((s.steps % n) + n) % n;
}

// ---------- ciclo da sessão ----------

function start(shift: boolean) {
  const s: Session = {
    steps: shift ? -1 : 1,
    dataPromise: send<SwitcherData>({ type: "getSwitcherData" }),
    wantShow: false,
    openTimer: setTimeout(() => {
      s.wantShow = true;
      if (s.data) render(s);
    }, OPEN_DELAY_MS),
  };
  session = s;

  s.dataPromise.then((data) => {
    if (session !== s) return;
    if (!data || data.tabs.length < 2) return end();
    s.data = data;
    if (s.wantShow) render(s);
  });
}

function step(delta: number) {
  if (!session) return;
  session.steps += delta;
  if (session.data && host) updateSelection(session);
}

function commit() {
  const s = session;
  if (!s) return;
  end();
  s.dataPromise.then((data) => {
    if (!data || data.tabs.length < 2) return;
    const target = data.tabs[selectedIndex(s, data.tabs.length)];
    if (target) activate(target.id);
  });
}

function activate(tabId: number) {
  send({ type: "activateTab", tabId });
}

/** Fecha sem trocar de tab. */
function end() {
  if (session) clearTimeout(session.openTimer);
  session = null;
  host?.remove();
  host = null;
  cardsEl = null;
}

// ---------- teclado ----------

window.addEventListener(
  "keydown",
  (e) => {
    if (e.key === "Tab" && e.ctrlKey && !e.altKey && !e.metaKey) {
      e.preventDefault();
      e.stopImmediatePropagation();
      if (!session) start(e.shiftKey);
      else step(e.shiftKey ? -1 : 1);
      return;
    }
    if (!session) return;
    if (e.key === "Escape") {
      e.preventDefault();
      e.stopImmediatePropagation();
      end();
    } else if (!e.ctrlKey) {
      // O keyup do Control se perdeu: troca mesmo assim.
      commit();
    }
  },
  true,
);

window.addEventListener(
  "keyup",
  (e) => {
    if (session && (e.key === "Control" || !e.ctrlKey)) {
      e.preventDefault();
      commit();
    }
  },
  true,
);

// ---------- tela cheia ----------

// Avisa a extensão quando a página entra ou sai de tela cheia (ex.: vídeo).
// O app nativo usa isso para sair da tela cheia antes de trocar de aba.
function reportFullscreen() {
  const doc = document as Document & { webkitFullscreenElement?: Element | null };
  void send({ type: "fullscreen", active: !!(document.fullscreenElement ?? doc.webkitFullscreenElement) });
}
document.addEventListener("fullscreenchange", reportFullscreen);
document.addEventListener("webkitfullscreenchange", reportFullscreen);

// Evita o overlay preso se a janela perder o foco no meio da sessão.
window.addEventListener("blur", () => end());
document.addEventListener("visibilitychange", () => {
  if (document.hidden) end();
});

// ---------- overlay ----------

function render(s: Session) {
  if (!s.data || host) return;

  host = document.createElement("safari-mru-switcher");
  const root = host.attachShadow({ mode: "closed" });

  const style = document.createElement("style");
  style.textContent = css;
  root.append(style);

  const backdrop = el("div", "backdrop");
  backdrop.addEventListener("mousedown", (e) => {
    if (e.target === backdrop) end();
  });

  const panel = el("div", "panel");
  cardsEl = el("div", "cards");
  for (const tab of s.data.tabs) cardsEl.append(card(tab));
  panel.append(cardsEl);
  backdrop.append(panel);
  root.append(backdrop);

  document.documentElement.append(host);
  updateSelection(s);
}

function card(tab: SwitcherTab) {
  const c = el("div", "card");
  c.addEventListener("click", (e) => {
    e.preventDefault();
    end();
    activate(tab.id);
  });

  const thumb = el("div", "thumb");
  if (tab.thumb) {
    const img = document.createElement("img");
    img.src = tab.thumb;
    img.alt = "";
    // CSP da página pode bloquear data: URLs; nesse caso, só o ícone.
    img.onerror = () => {
      img.remove();
      thumb.append(icon(tab, "icon big-icon"));
    };
    thumb.append(img);
  } else {
    thumb.append(icon(tab, "icon big-icon"));
  }

  const info = el("div", "info");
  const title = el("div", "title");
  title.textContent = tab.title;
  title.title = tab.title;
  info.append(icon(tab, "icon"), title);

  c.append(thumb, info);
  return c;
}

function icon(tab: SwitcherTab, cls: string) {
  const box = el("div", cls);
  const letter = () => {
    box.textContent = hostLetter(tab.url) || tab.title.charAt(0) || "•";
  };
  if (tab.favIconUrl) {
    const img = document.createElement("img");
    img.src = tab.favIconUrl;
    img.alt = "";
    img.onerror = () => {
      img.remove();
      letter();
    };
    box.append(img);
  } else {
    letter();
  }
  return box;
}

function hostLetter(url: string) {
  try {
    return new URL(url).hostname.replace(/^www\./, "").charAt(0);
  } catch {
    return "";
  }
}

function updateSelection(s: Session) {
  if (!cardsEl || !s.data) return;
  const i = selectedIndex(s, s.data.tabs.length);
  const cards = cardsEl.children;
  for (let j = 0; j < cards.length; j++) cards[j].classList.toggle("selected", j === i);

  // Mantém o card selecionado visível (sem scrollIntoView, que rolaria a página).
  const sel = cards[i] as HTMLElement | undefined;
  if (!sel) return;
  const left = sel.offsetLeft - cardsEl.offsetLeft;
  const right = left + sel.offsetWidth;
  if (left < cardsEl.scrollLeft) cardsEl.scrollLeft = left;
  else if (right > cardsEl.scrollLeft + cardsEl.clientWidth)
    cardsEl.scrollLeft = right - cardsEl.clientWidth;
}

function el(tag: string, cls: string) {
  const e = document.createElement(tag);
  e.className = cls;
  return e;
}
