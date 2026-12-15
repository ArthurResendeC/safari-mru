import { pushThumb, scheduleNativeSync, type NativeState } from "./native.ts";
import { api, type Message, type SwitcherData } from "./types.ts";

const STORAGE_KEY = "mru";
const CAPTURE_DELAY_MS = 150;
const THUMB_WIDTH = 320;

/** Ordem de uso por janela: índice 0 = tab ativo. */
const mru = new Map<number, number[]>();
/** Miniaturas só em memória: somem se o service worker reiniciar. */
const thumbs = new Map<number, string>();

const storage = api.storage.session ?? api.storage.local;

/** Janela em foco, para o app nativo saber qual lista mostrar. */
let focusedWindowId: number | null = null;

/** Abas com um elemento em tela cheia, informadas pelo content script. */
const fullscreenTabs = new Set<number>();

// ---------- persistência ----------

let saveTimer: ReturnType<typeof setTimeout> | undefined;
function save() {
  syncNative();
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => {
    const obj: Record<string, number[]> = {};
    for (const [w, ids] of mru) obj[w] = ids;
    storage.set({ [STORAGE_KEY]: obj }).catch((e) => console.warn("[mru] save", e));
  }, 100);
}

async function hydrate() {
  let stored: Record<string, number[]> = {};
  try {
    const res = await storage.get(STORAGE_KEY);
    stored = (res[STORAGE_KEY] as Record<string, number[]>) ?? {};
  } catch (e) {
    console.warn("[mru] load", e);
  }

  const tabs = await api.tabs.query({});
  const byWindow = new Map<number, chrome.tabs.Tab[]>();
  for (const t of tabs) {
    if (t.id === undefined) continue;
    const list = byWindow.get(t.windowId) ?? [];
    list.push(t);
    byWindow.set(t.windowId, list);
  }

  mru.clear();
  for (const [windowId, wTabs] of byWindow) {
    const alive = new Set(wTabs.map((t) => t.id!));
    const order = (stored[windowId] ?? []).filter((id) => alive.has(id));
    for (const t of wTabs) if (!order.includes(t.id!)) order.push(t.id!);
    const active = wTabs.find((t) => t.active);
    if (active) moveToFront(order, active.id!);
    mru.set(windowId, order);
  }
  try {
    focusedWindowId = (await api.windows.getLastFocused()).id ?? null;
  } catch {
    focusedWindowId = null;
  }
  save();
}

const ready = hydrate();

// ---------- lista MRU ----------

function moveToFront(list: number[], tabId: number) {
  const i = list.indexOf(tabId);
  if (i !== -1) list.splice(i, 1);
  list.unshift(tabId);
}

function removeTab(tabId: number) {
  for (const [w, list] of mru) {
    const i = list.indexOf(tabId);
    if (i !== -1) {
      list.splice(i, 1);
      if (list.length === 0) mru.delete(w);
    }
  }
}

function listFor(windowId: number) {
  let list = mru.get(windowId);
  if (!list) mru.set(windowId, (list = []));
  return list;
}

// ---------- miniaturas ----------

let captureTimer: ReturnType<typeof setTimeout> | undefined;
function scheduleCapture(windowId: number, tabId: number, delay = CAPTURE_DELAY_MS) {
  clearTimeout(captureTimer);
  captureTimer = setTimeout(() => capture(windowId, tabId), delay);
}

async function capture(windowId: number, tabId: number) {
  try {
    const [active] = await api.tabs.query({ active: true, windowId });
    if (active?.id !== tabId) return; // o usuário já trocou de novo
    const raw = await api.tabs.captureVisibleTab(windowId, { format: "jpeg", quality: 50 });
    const thumb = await shrink(raw);
    thumbs.set(tabId, thumb);
    pushThumb(tabId, thumb);
  } catch (e) {
    // Páginas internas, Start Page, sem permissão no site etc.
    console.debug("[mru] capture falhou", tabId, e);
  }
}

async function shrink(dataUrl: string): Promise<string> {
  try {
    const blob = await (await fetch(dataUrl)).blob();
    const bmp = await createImageBitmap(blob);
    const scale = Math.min(1, THUMB_WIDTH / bmp.width);
    const w = Math.round(bmp.width * scale);
    const h = Math.round(bmp.height * scale);
    const canvas = new OffscreenCanvas(w, h);
    canvas.getContext("2d")!.drawImage(bmp, 0, 0, w, h);
    bmp.close();
    const out = await canvas.convertToBlob({ type: "image/jpeg", quality: 0.7 });
    return await blobToDataUrl(out);
  } catch (e) {
    console.debug("[mru] shrink falhou, usando original", e);
    return dataUrl;
  }
}

function blobToDataUrl(blob: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const r = new FileReader();
    r.onload = () => resolve(r.result as string);
    r.onerror = () => reject(r.error);
    r.readAsDataURL(blob);
  });
}

// ---------- eventos de tabs/janelas ----------

api.tabs.onActivated.addListener(async ({ tabId, windowId }) => {
  await ready;
  moveToFront(listFor(windowId), tabId);
  save();
  scheduleCapture(windowId, tabId);
});

api.tabs.onCreated.addListener(async (tab) => {
  await ready;
  if (tab.id === undefined) return;
  const list = listFor(tab.windowId);
  if (!list.includes(tab.id)) {
    // Novo tab entra logo depois do atual; se for ativado, onActivated o leva ao topo.
    list.splice(Math.min(1, list.length), 0, tab.id);
    save();
  }
});

api.tabs.onRemoved.addListener(async (tabId) => {
  await ready;
  removeTab(tabId);
  thumbs.delete(tabId);
  fullscreenTabs.delete(tabId);
  save();
});

api.tabs.onUpdated.addListener(async (tabId, info, tab) => {
  // Página terminou de carregar no tab ativo: atualiza a miniatura.
  if (info.status === "complete" && tab.active) {
    await ready;
    scheduleCapture(tab.windowId, tabId, 300);
  }
  // Título e URL aparecem no overlay nativo.
  if (info.title !== undefined || info.url !== undefined) syncNative();
});

api.tabs.onMoved?.addListener(() => syncNative()); // muda o índice usado pelo app

api.windows?.onFocusChanged.addListener((windowId) => {
  if (windowId === api.windows.WINDOW_ID_NONE) return;
  focusedWindowId = windowId;
  syncNative();
});

api.tabs.onDetached?.addListener(async (tabId) => {
  await ready;
  removeTab(tabId);
  save();
});

api.tabs.onAttached?.addListener(async (tabId, { newWindowId }) => {
  await ready;
  moveToFront(listFor(newWindowId), tabId);
  save();
});

api.windows?.onRemoved.addListener(async (windowId) => {
  await ready;
  mru.delete(windowId);
  save();
});

// ---------- app nativo (fase 2) ----------

function syncNative() {
  scheduleNativeSync(buildNativeState, (id) => thumbs.get(id));
}

async function buildNativeState(): Promise<NativeState> {
  await ready;
  const all = await api.tabs.query({});
  const byWindow = new Map<number, chrome.tabs.Tab[]>();
  for (const t of all) {
    if (t.id === undefined) continue;
    const list = byWindow.get(t.windowId) ?? [];
    list.push(t);
    byWindow.set(t.windowId, list);
  }

  const windows: NativeState["windows"] = [];
  for (const [windowId, wTabs] of byWindow) {
    const info = new Map(wTabs.map((t) => [t.id!, t]));
    const order = (mru.get(windowId) ?? []).filter((id) => info.has(id));
    for (const t of wTabs) if (!order.includes(t.id!)) order.push(t.id!);
    const active = wTabs.find((t) => t.active);
    if (active) moveToFront(order, active.id!);
    windows.push({
      id: windowId,
      tabs: order.map((id) => {
        const t = info.get(id)!;
        return { id, index: t.index, title: t.title || t.url || "Sem título", url: t.url ?? "" };
      }),
    });
  }
  return { focusedWindowId, windows, fullscreenTabIds: [...fullscreenTabs] };
}

// ---------- mensagens do content script ----------

async function getSwitcherData(sender: chrome.runtime.MessageSender): Promise<SwitcherData> {
  await ready;
  const current = sender.tab;
  if (!current?.id) return { tabs: [] };

  const windowTabs = await api.tabs.query({ windowId: current.windowId });
  const info = new Map(windowTabs.map((t) => [t.id!, t]));

  // Confere a lista com o estado real (caso algum evento tenha se perdido).
  const list = listFor(current.windowId);
  for (let i = list.length - 1; i >= 0; i--) if (!info.has(list[i])) list.splice(i, 1);
  for (const t of windowTabs) if (t.id !== undefined && !list.includes(t.id)) list.push(t.id);
  moveToFront(list, current.id);

  return {
    tabs: list.map((id) => {
      const t = info.get(id)!;
      return {
        id,
        title: t.title || t.url || "Sem título",
        url: t.url ?? "",
        favIconUrl: t.favIconUrl,
        thumb: thumbs.get(id),
      };
    }),
  };
}

api.runtime.onMessage.addListener((msg: Message, sender, sendResponse) => {
  const reply = (p: Promise<unknown>) => {
    p.then(sendResponse, (e) => {
      console.warn("[mru]", msg.type, e);
      sendResponse(undefined);
    });
    return true; // resposta assíncrona
  };

  switch (msg.type) {
    case "getSwitcherData":
      syncNative();
      return reply(getSwitcherData(sender));
    case "fullscreen": {
      const tabId = sender.tab?.id;
      if (tabId === undefined) return false;
      if (msg.active) fullscreenTabs.add(tabId);
      else fullscreenTabs.delete(tabId);
      syncNative();
      return false;
    }
    case "activateTab":
      return reply(api.tabs.update(msg.tabId, { active: true }));
  }
  return false;
});
