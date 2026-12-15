/**
 * Muslim Ads for a desktop app made of web pages with React (Electron, Tauri): the same client as React Native, drawn
 * with the DOM. A website uses `pub.js` instead. Contract: https://muslimads.devndin.com/installer (« Dans une appli »).
 */
import { useEffect, useRef, useState, type CSSProperties, type ReactNode } from "react";
import * as core from "./core";
import type { Ad, Answer, KeyValueStorage, Options, Zone } from "./core";

export type { Ad, AdStore, MuslimAdsError, Options, KeyValueStorage } from "./core";
export { importLegacyViews, VERSION } from "./core";

const local: KeyValueStorage | null = (() => {
  try {
    const s = globalThis.localStorage;
    return s ? { getItem: (k) => s.getItem(k), setItem: (k, v) => s.setItem(k, v) } : null;
  } catch {
    return null;
  }
})();

const dev = (() => {
  try {
    return (import.meta as { env?: { DEV?: boolean } }).env?.DEV === true;
  } catch {
    return false;
  }
})();

core.setEnv({
  client: `web/${core.VERSION}`,
  platform: () => "desktop",
  storage: () => local,
  deviceLangs: () => [...(globalThis.navigator?.languages ?? [])],
  defaultTest: () => dev,
  // Tauri does not open `window.open` in the system browser: pass `openUrl` (its opener plugin).
  open: async (url) => { globalThis.open?.(url, "_blank", "noopener"); },
});

if (typeof document !== "undefined") {
  document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") core.resumed(); });
}

export const MuslimAds = {
  /** Once, when the app starts: `MuslimAds.configure({ site: "ms_…" })`. */
  configure: (options: Options) => core.configure(options),
  version: core.VERSION,
};

export interface MuslimAdProps {
  slot: string;
  format: string;
  lang?: string;
  /** Is the view holding the slot the one being looked at? Coming back is a new display; hidden counts nothing. */
  focused?: boolean;
  /** Fetch the next ad once this one is counted (a popup opened often and briefly). */
  preload?: boolean;
  onEmpty?: (reason: string) => void;
  style?: CSSProperties;
  className?: string;
  /** For a `loue-…` slot only: the publisher's own ad, shown while the slot sleeps, never again after. */
  children?: ReactNode;
}

const visible = () => typeof document === "undefined" || document.visibilityState === "visible";

/** Calls `onSeen(width)` once the element has stayed at least half visible for one second, window shown. */
function useSeen(ref: React.RefObject<HTMLElement | null>, active: boolean, onSeen: (width: number) => void) {
  const cb = useRef(onSeen);
  cb.current = onSeen;
  useEffect(() => {
    const el = ref.current;
    if (!active || !el || typeof IntersectionObserver === "undefined") return;
    let half = false;
    let since: number | null = null;
    const io = new IntersectionObserver(([e]) => { half = e.intersectionRatio >= 0.5; }, { threshold: [0, 0.5, 1] });
    io.observe(el);
    const timer = setInterval(() => {
      if (!half || !visible()) { since = null; return; }
      since ??= Date.now();
      if (Date.now() - since >= 1_000) {
        clearInterval(timer);
        io.disconnect();
        cb.current(el.getBoundingClientRect().width);
      }
    }, 500);
    return () => { clearInterval(timer); io.disconnect(); };
  }, [active, ref]);
}

/** The SVG badge is the one made for web views. */
const badgeSrc = (ad: Ad) => ad.mark.svg ?? ad.mark.src;

function prefetch(url: string) {
  return new Promise<boolean>((resolve) => {
    const img = new Image();
    img.onload = () => resolve(true);
    img.onerror = () => resolve(false);
    img.src = url;
  });
}

export function MuslimAd({ slot, format, lang: langProp, focused = true, preload = false, onEmpty, style, className, children }: MuslimAdProps) {
  const lang = core.appLang(langProp);
  const [display, setDisplay] = useState(0);
  const [answer, setAnswer] = useState<Answer | undefined>(undefined);
  const [awake, setAwake] = useState<boolean | null>(null);
  const [ad, setAd] = useState<Ad | null>(null);
  const [available, setAvailable] = useState(0);
  const wasFocused = useRef(focused);
  const place = useRef<HTMLDivElement>(null);

  useEffect(() => {
    if (focused && !wasFocused.current) setDisplay((d) => d + 1);
    wasFocused.current = focused;
  }, [focused]);
  useEffect(() => {
    const again = () => { if (document.visibilityState === "visible") setDisplay((d) => d + 1); };
    document.addEventListener("visibilitychange", again);
    return () => document.removeEventListener("visibilitychange", again);
  }, []);
  useEffect(() => {
    let off = false;
    void core.isAwake(slot).then((a) => { if (!off) setAwake(a); });
    return () => { off = true; };
  }, [slot]);

  useEffect(() => {
    if (!focused || !core.configured()) return;
    const held = core.takePreloaded(slot, lang);
    if (held) { setAnswer({ kind: "ad", ad: held }); return; }
    let off = false;
    void core.request(slot, format, lang).then((a) => { if (!off) setAnswer(a); });
    return () => { off = true; };
  }, [slot, format, lang, display, focused]);

  const onEmptyRef = useRef(onEmpty);
  onEmptyRef.current = onEmpty;
  useEffect(() => {
    if (!answer) return;
    if (answer.kind === "ad" || (answer.kind === "empty" && !core.isLocalReason(answer.reason))) core.markAwake(slot);
    if (answer.kind === "empty") onEmptyRef.current?.(answer.reason);
  }, [answer, slot]);

  // Shown only once the image AND the badge are loaded.
  const served = answer?.kind === "ad" ? answer.ad : null;
  useEffect(() => {
    if (!served) { setAd(null); return; }
    let off = false;
    void Promise.all([prefetch(served.img), prefetch(badgeSrc(served))]).then(([a, b]) => { if (!off) setAd(a && b ? served : null); });
    return () => { off = true; };
  }, [served]);

  useEffect(() => {
    const el = place.current;
    if (!el || typeof ResizeObserver === "undefined") return;
    const ro = new ResizeObserver(([e]) => setAvailable(e.contentRect.width));
    ro.observe(el);
    return () => ro.disconnect();
  }, [ad]);

  const width = ad ? core.displayWidth(available, ad.w) : 0;
  const height = ad && width ? (width * ad.h) / ad.w : 0;
  const box = useRef<HTMLDivElement>(null);
  useSeen(box, !!ad && width > 0 && focused, (w) => {
    if (!ad) return;
    core.adShown(ad, w);
    if (preload) core.preloadNext(slot, format, lang, prefetch);
  });

  const sleeping = answer?.kind === "sleep"
    || (awake !== true && (answer === undefined || (answer.kind === "empty" && core.isLocalReason(answer.reason))));
  const own = useRef<HTMLDivElement>(null);
  useSeen(own, !!children && answer?.kind === "sleep" && focused, (w) => {
    if (answer?.kind === "sleep") core.sleepShown(answer.imp, answer.receivedAt, w);
  });

  if (children && sleeping) return <div ref={own} style={style} className={className}>{children}</div>;
  if (!ad) return null;

  const zone = (z: Zone): CSSProperties => ({ position: "absolute", left: z.x * width, top: z.y * height, width: z.w * width, height: z.h * height });
  return (
    <div ref={place} style={{ width: "100%", display: "flex", justifyContent: "center", ...style }} className={className}>
      {width > 0 && (
        <div ref={box} dir="ltr" lang={ad.lang} style={{ position: "relative", width, height, borderRadius: ad.radius, overflow: "hidden" }}>
          <a
            href={ad.click}
            onClick={(e) => { e.preventDefault(); void core.openAd(ad); }}
            style={{ position: "absolute", inset: 0, display: "block" }}
          >
            <img src={ad.img} alt={ad.alt} draggable={false} style={{ width: "100%", height: "100%", display: "block" }} />
          </a>
          <img src={badgeSrc(ad)} alt="" draggable={false} style={{ ...zone(ad.mark), pointerEvents: "none" }} />
          <a
            href={ad.info}
            aria-label={core.badgeLabel(lang)}
            title={core.badgeLabel(lang)}
            onClick={(e) => { e.preventDefault(); void core.openInfo(ad); }}
            style={zone(ad.badge)}
          />
        </div>
      )}
    </div>
  );
}
