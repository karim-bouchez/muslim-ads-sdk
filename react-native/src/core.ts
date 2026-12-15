/**
 * Muslim Ads client core: everything that is not drawing. No React, no React Native, so the same code runs in a React
 * Native app and in a desktop app made of web pages (Electron, Tauri). The rules live on the server: this file asks,
 * counts and opens, it never chooses an ad.
 *
 * Contract: https://muslimads.devndin.com/installer (« Dans une appli ») — every official package does the same.
 */

export const VERSION = "1.0.0";
export const DEFAULT_API_URL = "https://muslimads.devndin.com";

export type Platform = "ios" | "android" | "desktop";

/** A rectangle in fractions of the displayed ad, from its top-left corner. */
export interface Zone { x: number; y: number; w: number; h: number }

/** App Store or Google Play page the click leads to. */
export interface AdStore { kind: "app_store" | "play"; id: string; url: string }

/** An ad to show (unknown fields from the server are ignored). */
export interface Ad {
  key: string;
  /** The ad's id, `null` for the Muslim Ads default ad. */
  ad: string | null;
  img: string;
  w: number;
  h: number;
  alt: string;
  click: string;
  imp: string;
  info: string;
  lang: string;
  dir: "ltr" | "rtl";
  house: boolean;
  radius: number;
  badge: Zone;
  mark: Zone & { src: string; svg?: string };
  store?: AdStore;
  own?: boolean;
  /** When we received it: an `imp` is worth one hour, a preloaded ad ten minutes. */
  receivedAt: number;
}

export type Answer =
  | { kind: "ad"; ad: Ad }
  /** The slot is asleep: the publisher's own ad stays, and its view is counted with `imp`. */
  | { kind: "sleep"; imp: string; receivedAt: number }
  /** Nothing to show this time (`no_ad`, `paused`, `pending`, `no_language`, `network`, `timeout`, `http_503`…). */
  | { kind: "empty"; reason: string };

export interface MuslimAdsError {
  /** `invalid_slot`, `too_many_slots`, `unknown_site`, `http_400` or `http_413`: a mistake in the app's code. */
  code: string;
  slot?: string;
  status?: number;
}

export interface KeyValueStorage {
  getItem(key: string): Promise<string | null> | string | null;
  setItem(key: string, value: string): Promise<void> | void;
}

export interface Options {
  /** The app's key in Muslim Ads (`ms_…`). Public: it is not a secret. */
  site: string;
  /** Development build: the default ad shows and nothing is counted. Defaults to the build mode. Never hard-code `true`. */
  test?: boolean;
  /** Defaults to https://muslimads.devndin.com. An empty string turns every ad off (store screenshots). */
  apiUrl?: string;
  /** The language the app is displayed in (`fr`, `en`, `ar`, `fr-FR`…). Defaults to the device's. */
  lang?: string;
  /** The device languages, in the user's order. Defaults to what the platform tells. */
  langs?: () => string[];
  /** In test only: sleeping slots show the default ad. */
  wake?: boolean;
  /** In test only: the default ad comes as `own`, with `store`, or both. */
  sample?: ("own" | "store")[];
  /** Only the errors that are a mistake in the app's code (`MuslimAdsError`). Never the passing ones. */
  onError?: (error: MuslimAdsError) => void;
  /** Opens a link yourself (a browser app opens a new tab). Defaults to the system browser. */
  openUrl?: (url: string, what: "click" | "info" | "store") => void | Promise<void>;
  /** The click leads to a store page: show it in the app and return `true`, or `false` to open `store.url`. */
  onStore?: (store: AdStore) => Promise<boolean>;
  /** Where the per-day view count is kept. Defaults to AsyncStorage (React Native) or localStorage (web). */
  storage?: KeyValueStorage;
}

/** What the entry point (React Native or web) brings. */
export interface Env {
  client: string;
  platform: () => Platform;
  storage: () => KeyValueStorage | null;
  deviceLangs: () => string[];
  defaultTest: () => boolean;
  open: (url: string) => Promise<void>;
}

let env: Env | null = null;
let options: Options | null = null;

export function setEnv(e: Env) { env = e; }

export function configure(o: Options) {
  options = { ...o };
  views.reset();
}

export const configured = () => options;
export const isTest = () => options?.test ?? env?.defaultTest() ?? false;
const apiUrl = () => (options?.apiUrl === undefined ? DEFAULT_API_URL : options.apiUrl.trim().replace(/\/$/, ""));
const now = () => Date.now();

/** The language of the app: the one given, else the device's first, else French. */
export function appLang(lang?: string) {
  return lang || options?.lang || deviceLangs()[0] || "fr";
}

function deviceLangs(): string[] {
  try {
    const list = options?.langs?.() ?? env?.deviceLangs() ?? [];
    return [...new Set(list.filter((l) => typeof l === "string" && l))].slice(0, 10);
  } catch {
    return [];
  }
}

function report(e: MuslimAdsError) {
  try { options?.onError?.(e); } catch { /* the app's handler must not break ads */ }
}

// ─── Sizing ──────────────────────────────────────────────────────────────────

/** `320x50` and `320x100` grow up to 440 points to fill a phone; every other format stays at most its own width. */
export const maxWidth = (w: number) => (w === 320 ? 440 : w);

/** The width to draw the ad at in a place `available` wide: 0 under three quarters of the format (not shown, not counted). */
export function displayWidth(available: number, w: number) {
  if (!(available > 0) || !(w > 0) || available < w * 0.75) return 0;
  return Math.min(available, maxWidth(w));
}

/** The accessibility label of the badge, in the app's language. */
const BADGE_LABELS: Record<string, string> = {
  fr: "Muslim Ads : pourquoi cette pub ?",
  en: "Muslim Ads: why this ad?",
  ar: "Muslim Ads: لماذا هذا الإعلان؟",
  es: "Muslim Ads: ¿por qué este anuncio?",
  de: "Muslim Ads: Warum diese Werbung?",
  it: "Muslim Ads: perché questo annuncio?",
  pt: "Muslim Ads: por que este anúncio?",
  nl: "Muslim Ads: waarom deze advertentie?",
  tr: "Muslim Ads: Neden bu reklam?",
  id: "Muslim Ads: mengapa iklan ini?",
  ms: "Muslim Ads: mengapa iklan ini?",
  ur: "Muslim Ads: یہ اشتہار کیوں؟",
};
export const badgeLabel = (lang: string) => BADGE_LABELS[lang.toLowerCase().split(/[-_]/)[0]] ?? BADGE_LABELS.en;

// ─── viewsByDay ──────────────────────────────────────────────────────────────

/** Per ad, how many impressions were sent each local day: `{ "<ad>": { "2026-12-15": 2 } }`. Stays on the device. */
export type ViewLog = Record<string, Record<string, number>>;

export const VIEWS_KEY = "muslim-ads.views.v2";
const DAYS = 30;
const MAX_ADS = 100;
const READ_TIMEOUT_MS = 300;

const pad = (n: number) => String(n).padStart(2, "0");
/** The device's local day. */
export const localDay = (d: Date) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
const dayNumber = (day: string) => {
  const [y, m, d] = day.split("-").map(Number);
  return Math.round(Date.UTC(y, m - 1, d) / 86_400_000);
};

/** One more impression of `ad` today. Days older than 30 go. */
export function addView(log: ViewLog, ad: string, at: Date): ViewLog {
  const day = localDay(at);
  const next = { ...log, [ad]: { ...(log[ad] ?? {}), [day]: (log[ad]?.[day] ?? 0) + 1 } };
  return pruneViews(next, at);
}

/** Forgets days older than 30 (a day ahead stays: the clock may have gone back), then keeps the 100 ads seen most recently. */
export function pruneViews(log: ViewLog, at: Date): ViewLog {
  const today = dayNumber(localDay(at));
  const rows: [string, Record<string, number>, string][] = [];
  for (const [ad, byDay] of Object.entries(log)) {
    const kept = Object.entries(byDay).filter(([d]) => today - dayNumber(d) < DAYS);
    if (kept.length) rows.push([ad, Object.fromEntries(kept), kept.map(([d]) => d).sort().at(-1)!]);
  }
  rows.sort((x, y) => (x[2] < y[2] ? 1 : x[2] > y[2] ? -1 : 0));
  return Object.fromEntries(rows.slice(0, MAX_ADS).map(([ad, days]) => [ad, days]));
}

/** The `viewsByDay` field: `{ "<ad>": [today, yesterday, …] }`, 30 days, trailing zeros dropped, 100 ads, latest first. */
export function encodeViews(log: ViewLog, at: Date): Record<string, number[]> {
  const today = dayNumber(localDay(at));
  const rows: { ad: string; days: number[]; latest: number }[] = [];
  for (const [ad, byDay] of Object.entries(log)) {
    const days: number[] = [];
    let latest = DAYS;
    for (const [day, n] of Object.entries(byDay ?? {})) {
      const i = today - dayNumber(day);
      if (!(i >= 0 && i < DAYS) || !(n > 0)) continue;
      while (days.length <= i) days.push(0);
      days[i] += Math.floor(n);
      latest = Math.min(latest, i);
    }
    while (days.length && days[days.length - 1] === 0) days.pop();
    if (days.length) rows.push({ ad, days, latest });
  }
  rows.sort((a, b) => a.latest - b.latest || b.days[b.latest] - a.days[a.latest]);
  return Object.fromEntries(rows.slice(0, MAX_ADS).map((r) => [r.ad, r.days]));
}

/** Reads what was stored; anything malformed starts again from nothing. */
export function parseViews(raw: string | null): ViewLog {
  if (!raw) return {};
  try {
    const data: unknown = JSON.parse(raw);
    if (!data || typeof data !== "object" || Array.isArray(data)) return {};
    const out: ViewLog = {};
    for (const [ad, byDay] of Object.entries(data as Record<string, unknown>)) {
      if (!byDay || typeof byDay !== "object" || Array.isArray(byDay)) continue;
      const days: Record<string, number> = {};
      for (const [d, n] of Object.entries(byDay as Record<string, unknown>)) {
        if (/^\d{4}-\d{2}-\d{2}$/.test(d) && typeof n === "number" && Number.isFinite(n) && n > 0) days[d] = Math.floor(n);
      }
      if (Object.keys(days).length) out[ad] = days;
    }
    return out;
  } catch {
    return {};
  }
}

/** The count, read once from storage and then kept in memory; writes go one after the other, nobody waits for them. */
const views = (() => {
  let log: ViewLog | null = null;
  let loading: Promise<ViewLog | null> | null = null;
  let writing: Promise<void> = Promise.resolve();
  const store = () => options?.storage ?? env?.storage() ?? null;
  const load = () => {
    if (log) return Promise.resolve(log);
    const s = store();
    if (!s) return Promise.resolve(null);
    loading ??= Promise.resolve()
      .then(() => s.getItem(VIEWS_KEY))
      .then((raw) => (log ??= parseViews(raw)))
      .catch(() => { loading = null; return null; });
    return loading;
  };
  const save = (next: ViewLog) => {
    log = next;
    const s = store();
    const raw = JSON.stringify(next);
    if (s) writing = writing.then(() => s.setItem(VIEWS_KEY, raw)).catch(() => {});
  };
  return {
    reset() { log = null; loading = null; },
    load,
    /** `null` when storage does not answer in time: the request then goes without the field. */
    async field(): Promise<Record<string, number[]> | null> {
      const l = await Promise.race([load(), new Promise<null>((r) => setTimeout(() => r(null), READ_TIMEOUT_MS))]);
      return l ? encodeViews(l, new Date(now())) : null;
    },
    add(ad: string) {
      void load().then((l) => { if (l) save(addView(log ?? l, ad, new Date(now()))); });
    },
    /** Older per-impression timestamps (`{ "<ad>": [ms, …] }`), merged once, only into an empty count. */
    async importTimestamps(old: Record<string, number[]>) {
      const l = await load();
      if (!l || Object.keys(l).length) return;
      let next: ViewLog = {};
      for (const [ad, times] of Object.entries(old ?? {})) {
        if (!Array.isArray(times)) continue;
        for (const t of times) if (typeof t === "number" && Number.isFinite(t)) next = addView(next, ad, new Date(t));
      }
      save(pruneViews(next, new Date(now())));
    },
  };
})();

/** For apps that kept their own count before the package (`{ "<ad>": [ms, …] }`): merged once, into an empty count only. */
export const importLegacyViews = (old: Record<string, number[]>) => views.importTimestamps(old);

// ─── seen ────────────────────────────────────────────────────────────────────

const HOUR = 3_600_000;
let seen: { ad: string; at: number }[] = [];
function rememberSeen(ad: string) {
  seen = [{ ad, at: now() }, ...seen.filter((s) => s.ad !== ad)].slice(0, 60);
}
function recentlySeen() {
  const since = now() - HOUR;
  seen = seen.filter((s) => s.at >= since);
  return seen.map((s) => s.ad);
}

// ─── The request ─────────────────────────────────────────────────────────────

const TIMEOUT_MS = 5_000;
const BATCH_WINDOW_MS = 50;
const MAX_SLOTS = 10;
const BACKOFF_MS = 60_000;
const CODE_ERRORS = new Set(["invalid_slot", "too_many_slots", "unknown_site"]);

let impressionUrl: string | null = null;

type Asked = { slot: string; format: string; lang: string; done: (a: Answer) => void };
let queue: Asked[] = [];
let timer: ReturnType<typeof setTimeout> | null = null;

/** Slots asking within the same 50 ms leave in one request (one screen, one request). */
function ask(slot: string, format: string, lang: string): Promise<Answer> {
  return new Promise((done) => {
    queue.push({ slot, format, lang, done });
    timer ??= setTimeout(() => {
      timer = null;
      const items = queue;
      queue = [];
      const byLang = new Map<string, Asked[]>();
      for (const i of items) byLang.set(i.lang, [...(byLang.get(i.lang) ?? []), i]);
      for (const group of byLang.values()) {
        for (let i = 0; i < group.length; i += MAX_SLOTS) void serve(group.slice(i, i + MAX_SLOTS));
      }
    }, BATCH_WINDOW_MS);
  });
}

type Raw = Partial<Omit<Ad, "receivedAt">> & { key?: string; error?: string; sleep?: boolean };

async function serve(items: Asked[]) {
  const finish = (a: Answer) => items.forEach((i) => i.done(a));
  const o = options, base = apiUrl();
  if (!o || !env || !base) return finish({ kind: "empty", reason: "off" });
  const test = isTest();
  const viewsByDay = await views.field();
  const langs = deviceLangs();
  const body = {
    site: o.site,
    lang: items[0].lang,
    ...(langs.length && { langs }),
    platform: env.platform(),
    ...(test && { test: true }),
    ...(test && o.wake && { wake: true }),
    ...(test && o.sample?.length && { sample: o.sample }),
    slots: items.map((i) => ({ key: i.slot, format: i.format })),
    ...(recentlySeen().length && { seen: recentlySeen() }),
    ...(viewsByDay && { viewsByDay }),
    client: env.client,
  };
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), TIMEOUT_MS);
  let data: { slots?: Raw[]; impressionUrl?: string };
  try {
    const res = await fetch(`${base}/v1/serve`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
      signal: controller.signal,
    });
    if (!res.ok) {
      if (res.status === 400 || res.status === 413) report({ code: `http_${res.status}`, status: res.status });
      return finish({ kind: "empty", reason: `http_${res.status}` });
    }
    data = await res.json();
  } catch {
    return finish({ kind: "empty", reason: controller.signal.aborted ? "timeout" : "network" });
  } finally {
    clearTimeout(timeout);
  }
  if (typeof data?.impressionUrl === "string") impressionUrl = data.impressionUrl;
  // Answers come in the order the slots were asked.
  items.forEach((item, i) => item.done(readAnswer(data?.slots?.[i], item.slot)));
}

export function readAnswer(raw: Raw | undefined, slot: string, at = now()): Answer {
  if (!raw || typeof raw !== "object") return { kind: "empty", reason: "no_ad" };
  if (raw.sleep === true && typeof raw.imp === "string") return { kind: "sleep", imp: raw.imp, receivedAt: at };
  if (raw.error) {
    if (CODE_ERRORS.has(raw.error)) report({ code: raw.error, slot });
    return { kind: "empty", reason: String(raw.error) };
  }
  const ok = typeof raw.img === "string" && typeof raw.imp === "string" && typeof raw.click === "string"
    && typeof raw.info === "string" && typeof raw.mark?.src === "string" && !!raw.badge && (raw.w ?? 0) > 0 && (raw.h ?? 0) > 0;
  if (!ok) return { kind: "empty", reason: "invalid_answer" };
  return { kind: "ad", ad: { ...(raw as Omit<Ad, "receivedAt">), radius: raw.radius ?? 0, receivedAt: at } };
}

/** Reasons that come from here, not from the server: they say nothing about the slot. */
export const isLocalReason = (r: string) => r === "off" || r === "network" || r === "timeout" || r === "backoff" || r === "invalid_answer" || r.startsWith("http_");

const failedAt = new Map<string, number>();

/** One request for one display of a slot. No new request for a minute after a failure: the slot stays hidden. */
export async function request(slot: string, format: string, lang: string): Promise<Answer> {
  const last = failedAt.get(slot);
  if (last !== undefined && now() - last < BACKOFF_MS) return { kind: "empty", reason: "backoff" };
  const answer = await ask(slot, format, lang);
  if (answer.kind === "empty" && answer.reason !== "off") failedAt.set(slot, now());
  else failedAt.delete(slot);
  return answer;
}

// ─── Preloading ──────────────────────────────────────────────────────────────

const PRELOAD_MAX_AGE_MS = 10 * 60_000;
const preloaded = new Map<string, { ad: Ad; lang: string }>();
const preloading = new Set<string>();

/** Once the ad in place is counted: the ad for the next display of this slot, images included. */
export function preloadNext(slot: string, format: string, lang: string, prefetch: (url: string) => Promise<unknown>) {
  const held = preloaded.get(slot);
  if ((held && held.lang === lang && now() - held.ad.receivedAt < PRELOAD_MAX_AGE_MS) || preloading.has(slot)) return;
  preloading.add(slot);
  request(slot, format, lang)
    .then((a) => {
      if (a.kind !== "ad") return;
      preloaded.set(slot, { ad: a.ad, lang });
      void Promise.all([prefetch(a.ad.img), prefetch(a.ad.mark.src)]).catch(() => {});
    })
    .finally(() => preloading.delete(slot));
}

/** The preloaded ad, if still good for this language (under ten minutes); used once. */
export function takePreloaded(slot: string, lang: string): Ad | undefined {
  const held = preloaded.get(slot);
  preloaded.delete(slot);
  if (!held || held.lang !== lang || now() - held.ad.receivedAt >= PRELOAD_MAX_AGE_MS) return undefined;
  return held.ad;
}

// ─── Impressions ─────────────────────────────────────────────────────────────

const counted = new Set<string>();
let pending: { t: string; w: number; at: number }[] = [];
let sending = false;

/** Half of the ad stayed on screen one second: counted once per `imp`, with the width it was shown at. */
export function adShown(ad: Ad, width: number) {
  if (counted.has(ad.imp)) return;
  counted.add(ad.imp);
  if (ad.ad) {
    rememberSeen(ad.ad);
    if (!isTest()) views.add(ad.ad);
  }
  pending.push({ t: ad.imp, w: Math.round(width), at: ad.receivedAt });
  void flushImpressions();
}

/** The publisher's own ad in a sleeping slot was seen: counted, nothing else. */
export function sleepShown(imp: string, receivedAt: number, width: number) {
  if (counted.has(imp)) return;
  counted.add(imp);
  pending.push({ t: imp, w: Math.round(width), at: receivedAt });
  void flushImpressions();
}

async function flushImpressions(): Promise<void> {
  const url = impressionUrl;
  if (!url || sending) return;
  pending = pending.filter((p) => now() - p.at < HOUR);
  if (!pending.length) return;
  const batch = pending.splice(0, 50);
  sending = true;
  try {
    const res = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ t: batch.map((p) => ({ t: p.t, w: p.w })) }),
    });
    // A 4xx is a refused token: sending it again would change nothing.
    if (res.status >= 500) pending.unshift(...batch);
  } catch {
    pending.unshift(...batch);
    return;
  } finally {
    sending = false;
  }
  if (pending.length) void flushImpressions();
}

// ─── Clicks ──────────────────────────────────────────────────────────────────

const pendingClicks: string[] = [];

async function open(url: string, what: "click" | "info" | "store") {
  try {
    if (options?.openUrl) await options.openUrl(url, what);
    else await env?.open(url);
  } catch { /* nothing can open it: nothing to do */ }
}

async function sendClick(url: string) {
  try {
    const res = await fetch(url, { method: "POST" });
    if (res.status >= 500) return;
  } catch {
    return; // kept, sent again when the app comes back
  }
  const i = pendingClicks.indexOf(url);
  if (i !== -1) pendingClicks.splice(i, 1);
}

/** A tap on the ad: `click` as it is (it counts the click and leads on), or the store page after counting it. */
export async function openAd(ad: Ad) {
  const store = ad.store;
  if (!store) return open(ad.click, "click");
  // Sent before leaving: the app may be suspended as soon as a store opens.
  if (!pendingClicks.includes(ad.click)) {
    pendingClicks.push(ad.click);
    if (pendingClicks.length > 20) pendingClicks.shift();
  }
  await Promise.race([sendClick(ad.click), new Promise((r) => setTimeout(r, 700))]);
  if (options?.onStore && (await options.onStore(store).catch(() => false))) return;
  await open(store.url, "store");
}

/** The badge: why this ad, report it, advertise here. */
export const openInfo = (ad: Ad) => open(ad.info, "info");

/** The app is back in the foreground: what could not leave leaves now. */
export function resumed() {
  void flushImpressions();
  for (const url of [...pendingClicks]) void sendClick(url);
}

// ─── The publisher's own ad in a sleeping slot ───────────────────────────────

const awake = new Map<string, boolean>();
const awakeKey = (slot: string) => `muslim-ads.awake.${slot}`;

/** Has this slot already left its sleep? Once it has, the publisher's own ad never comes back. */
export async function isAwake(slot: string): Promise<boolean> {
  if (awake.has(slot)) return awake.get(slot)!;
  const s = options?.storage ?? env?.storage();
  const v = s ? await Promise.resolve(s.getItem(awakeKey(slot))).catch(() => null) : null;
  awake.set(slot, v === "1");
  return v === "1";
}

export function markAwake(slot: string) {
  if (isTest() || awake.get(slot)) return;
  awake.set(slot, true);
  const s = options?.storage ?? env?.storage();
  if (s) void Promise.resolve(s.setItem(awakeKey(slot), "1")).catch(() => {});
}
