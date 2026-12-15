// Ponte com o app nativo (fase 2): o app escuta em 127.0.0.1 e recebe
// a ordem de uso das abas e as miniaturas. Se o app não estiver rodando,
// os envios falham em silêncio e a fase 1 (content script) segue funcionando.

const ENDPOINT = "http://127.0.0.1:47823";
const DEBOUNCE_MS = 150;
/** Depois de uma falha, espera antes de tentar de novo (app provavelmente fechado). */
const BACKOFF_MS = 5000;

export interface NativeTab {
  id: number;
  index: number;
  title: string;
  url: string;
}

export interface NativeState {
  focusedWindowId: number | null;
  windows: { id: number; tabs: NativeTab[] }[];
  /** Abas com um elemento em tela cheia (vídeo etc.): o app sai da tela cheia antes de trocar. */
  fullscreenTabIds: number[];
}

let lastFailure = 0;
let timer: ReturnType<typeof setTimeout> | undefined;

async function post<T>(path: string, body: unknown): Promise<T | undefined> {
  if (Date.now() - lastFailure < BACKOFF_MS) return undefined;
  try {
    const res = await fetch(ENDPOINT + path, {
      method: "POST",
      // text/plain evita preflight de CORS.
      headers: { "Content-Type": "text/plain" },
      body: JSON.stringify(body),
    });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    return (await res.json()) as T;
  } catch {
    lastFailure = Date.now();
    return undefined;
  }
}

/**
 * Agenda o envio do estado completo. `build` monta o estado;
 * `thumbFor` devolve a miniatura em cache que o app pedir.
 */
export function scheduleNativeSync(
  build: () => Promise<NativeState>,
  thumbFor: (tabId: number) => string | undefined,
) {
  clearTimeout(timer);
  timer = setTimeout(async () => {
    const state = await build();
    const res = await post<{ needThumbs?: number[] }>("/state", state);
    for (const id of res?.needThumbs ?? []) {
      const data = thumbFor(id);
      if (data) void post("/thumb", { tabId: id, data });
    }
  }, DEBOUNCE_MS);
}

export function pushThumb(tabId: number, data: string) {
  void post("/thumb", { tabId, data });
}
