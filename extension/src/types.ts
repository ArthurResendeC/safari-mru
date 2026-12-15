export interface SwitcherTab {
  id: number;
  title: string;
  url: string;
  favIconUrl?: string;
  thumb?: string;
}

export interface SwitcherData {
  tabs: SwitcherTab[];
}

export type Message =
  | { type: "getSwitcherData" }
  | { type: "activateTab"; tabId: number }
  | { type: "fullscreen"; active: boolean };

// O Safari expõe `browser.*` (com Promises) e `chrome.*`. Os tipos de
// @types/chrome já descrevem as versões com Promise da MV3.
export const api: typeof chrome =
  (globalThis as unknown as { browser?: typeof chrome }).browser ?? chrome;
