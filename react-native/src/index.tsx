/**
 * Muslim Ads for React Native and Expo: `MuslimAds.configure` once, then `<MuslimAd slot="…" format="…" />` where an ad
 * goes. Contract: https://muslimads.devndin.com/installer (« Dans une appli »).
 */
import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useRef, useState, type ReactNode } from "react";
import {
  AppState,
  Dimensions,
  Image,
  Linking,
  NativeModules,
  Platform,
  Pressable,
  StyleSheet,
  View,
  type StyleProp,
  type ViewStyle,
} from "react-native";
import * as core from "./core";
import type { Ad, Answer, Options, Zone } from "./core";

export type { Ad, AdStore, MuslimAdsError, Options, KeyValueStorage } from "./core";
export { importLegacyViews, VERSION } from "./core";

declare const __DEV__: boolean;

/** The device languages: Intl, and on iOS the full list from the settings when the bridge gives it. */
function deviceLangs(): string[] {
  const out: string[] = [];
  try {
    const apple = NativeModules.SettingsManager?.settings?.AppleLanguages;
    if (Array.isArray(apple)) out.push(...apple);
  } catch { /* not available */ }
  try {
    out.push(Intl.DateTimeFormat().resolvedOptions().locale);
  } catch { /* no Intl */ }
  return out;
}

core.setEnv({
  client: `react-native/${core.VERSION}`,
  platform: () => (Platform.OS === "ios" ? "ios" : Platform.OS === "android" ? "android" : "desktop"),
  storage: () => AsyncStorage,
  deviceLangs,
  defaultTest: () => typeof __DEV__ !== "undefined" && __DEV__,
  open: (url) => Linking.openURL(url),
});

AppState.addEventListener("change", (s) => { if (s === "active") core.resumed(); });

export const MuslimAds = {
  /** Once, when the app starts: `MuslimAds.configure({ site: "ms_…" })`. */
  configure: (options: Options) => core.configure(options),
  version: core.VERSION,
};

export interface MuslimAdProps {
  /** The slot's name, short, lowercase with dashes (`accueil`, `fin-article`). Its format is fixed at its first request. */
  slot: string;
  /** `320x50`, `320x100`, `728x90`, `300x250`, `240x400` or `160x600`. */
  format: string;
  /** The language the app shows now. Defaults to the one given to `configure`, else the device's. */
  lang?: string;
  /**
   * Is the screen holding the slot the one being looked at? Pass `useIsFocused()` for a screen that navigation keeps
   * mounted: coming back is a new display (a new ad), and a hidden screen counts nothing.
   */
  focused?: boolean;
  /** Fetch the next ad once this one is counted, for a screen opened often and briefly. */
  preload?: boolean;
  /** Nothing to show this time (`no_ad`, `no_language`, `pending`, `paused`, `network`…): a fallback network may go here. */
  onEmpty?: (reason: string) => void;
  /** A tap on the ad or its badge, before the link opens (a haptic, an analytics event). */
  onPress?: () => void;
  /** The height the slot takes, and 0 when it shows nothing (to move a floating button above the ad). */
  onSize?: (height: number) => void;
  style?: StyleProp<ViewStyle>;
  /** For a `loue-…` slot only: the publisher's own ad, shown while the slot sleeps, never again after. */
  children?: ReactNode;
}

const HALF = 0.5;
/** The last width measured per slot: the ad gets its size at its first frame. */
const lastWidth = new Map<string, number>();
const ONE_SECOND = 1_000;

/** Calls `onSeen(width)` once the view has stayed at least half on screen for one second, app in the foreground. */
function useSeen(ref: React.RefObject<View | null>, active: boolean, onSeen: (width: number) => void) {
  const cb = useRef(onSeen);
  cb.current = onSeen;
  useEffect(() => {
    if (!active) return;
    let since: number | null = null;
    const timer = setInterval(() => {
      if (AppState.currentState !== "active") { since = null; return; }
      ref.current?.measureInWindow((x, y, width, height) => {
        if (!width || !height) { since = null; return; }
        const win = Dimensions.get("window");
        const visible = Math.max(0, Math.min(x + width, win.width) - Math.max(x, 0)) * Math.max(0, Math.min(y + height, win.height) - Math.max(y, 0));
        if (visible / (width * height) < HALF) { since = null; return; }
        since ??= Date.now();
        if (Date.now() - since >= ONE_SECOND) {
          clearInterval(timer);
          cb.current(width);
        }
      });
    }, 500);
    return () => clearInterval(timer);
  }, [active, ref]);
}

/**
 * One ad slot. Renders nothing while there is nothing to show (no empty frame, never waits): the screen never waits
 * for the ad. On a TV, nothing at all.
 */
export function MuslimAd({ slot, format, lang: langProp, focused = true, preload = false, onEmpty, onPress, onSize, style, children }: MuslimAdProps) {
  const lang = core.appLang(langProp);
  const [display, setDisplay] = useState(0);
  const [answer, setAnswer] = useState<Answer | undefined>(undefined);
  const [awake, setAwake] = useState<boolean | null>(null);
  const [ready, setReady] = useState<Ad | null>(null);
  const [failed, setFailed] = useState<string | null>(null);
  const [available, setAvailable] = useState(() => lastWidth.get(slot) ?? 0);
  const wasFocused = useRef(focused);
  const tv = Platform.isTV;

  // A new display: coming back to the screen, or the app coming back to the foreground.
  useEffect(() => {
    if (focused && !wasFocused.current) setDisplay((d) => d + 1);
    wasFocused.current = focused;
  }, [focused]);
  useEffect(() => {
    const sub = AppState.addEventListener("change", (s) => { if (s === "active") setDisplay((d) => d + 1); });
    return () => sub.remove();
  }, []);

  useEffect(() => {
    let off = false;
    void core.isAwake(slot).then((a) => { if (!off) setAwake(a); });
    return () => { off = true; };
  }, [slot]);

  // One request per display; never while the screen is hidden, never on a TV.
  useEffect(() => {
    if (!focused || tv || !core.configured()) return;
    const held = core.takePreloaded(slot, lang);
    if (held) { setAnswer({ kind: "ad", ad: held }); return; }
    let off = false;
    void core.request(slot, format, lang).then((a) => { if (!off) setAnswer(a); });
    return () => { off = true; };
  }, [slot, format, lang, display, focused, tv]);

  const onEmptyRef = useRef(onEmpty);
  onEmptyRef.current = onEmpty;
  useEffect(() => {
    if (!answer) return;
    // A real answer that is not `sleep` (an ad, `no_ad`, `paused`…) ends the sleep for good; a network failure does not.
    if (answer.kind === "ad" || (answer.kind === "empty" && !core.isLocalReason(answer.reason))) core.markAwake(slot);
    if (answer.kind === "empty") onEmptyRef.current?.(answer.reason);
  }, [answer, slot]);

  // Shown only once the image AND the badge are loaded: without its badge, an ad is not marked as one.
  const served = answer?.kind === "ad" ? answer.ad : null;
  useEffect(() => {
    if (!served) { setReady(null); return; }
    let off = false;
    Promise.all([Image.prefetch(served.img), Image.prefetch(served.mark.src)])
      .then(([a, b]) => { if (!off) setReady(a && b ? served : null); })
      .catch(() => { if (!off) setReady(null); });
    return () => { off = true; };
  }, [served]);

  const ad = ready && failed !== ready.img && failed !== ready.mark.src ? ready : null;
  const width = ad ? core.displayWidth(available, ad.w) : 0;
  const height = ad && width ? (width * ad.h) / ad.w : 0;

  const box = useRef<View>(null);
  useSeen(box, !!ad && width > 0 && focused, (w) => {
    if (!ad) return;
    core.adShown(ad, w);
    if (preload) core.preloadNext(slot, format, lang, (url) => Image.prefetch(url));
  });

  // The publisher's ad: while asleep, and before any real answer (still asking, no network) unless the slot woke before.
  const sleeping = answer?.kind === "sleep"
    || (awake !== true && (answer === undefined || (answer.kind === "empty" && core.isLocalReason(answer.reason))));
  const own = useRef<View>(null);
  useSeen(own, !!children && answer?.kind === "sleep" && focused, (w) => {
    if (answer?.kind === "sleep") core.sleepShown(answer.imp, answer.receivedAt, w);
  });

  const showsOwn = !tv && !!children && sleeping;
  const showsAd = !tv && !showsOwn && !!ad;
  const onSizeRef = useRef(onSize);
  onSizeRef.current = onSize;
  useEffect(() => { if (!showsOwn && !showsAd) onSizeRef.current?.(0); }, [showsOwn, showsAd]);
  const measure = (h: number) => onSizeRef.current?.(h);

  if (tv) return null;
  if (showsOwn) return <View ref={own} collapsable={false} style={style} onLayout={(e) => measure(e.nativeEvent.layout.height)}>{children}</View>;
  if (!ad) return null;

  const zone = (z: Zone) => ({ left: z.x * width, top: z.y * height, width: z.w * width, height: z.h * height });
  return (
    <View style={[styles.place, style]} onLayout={(e) => {
        lastWidth.set(slot, e.nativeEvent.layout.width);
        setAvailable(e.nativeEvent.layout.width);
        measure(e.nativeEvent.layout.height);
      }}>
      {width > 0 && (
        // Served positions are physical (already mirrored for Arabic): no flipping by a right-to-left interface.
        <View
          ref={box}
          collapsable={false}
          accessibilityLanguage={ad.lang}
          style={[styles.box, { width, height, borderRadius: ad.radius, direction: "ltr" }]}
        >
          <Pressable style={StyleSheet.absoluteFill} onPress={() => { onPress?.(); void core.openAd(ad); }} accessibilityRole="link" accessibilityLabel={ad.alt}>
            <Image source={{ uri: ad.img }} style={StyleSheet.absoluteFill} resizeMode="stretch" onError={() => setFailed(ad.img)} />
          </Pressable>
          {/* The badge never takes the touch: its zone (`badge`) is above it. */}
          <View style={[styles.over, zone(ad.mark), { pointerEvents: "none" }]}>
            <Image source={{ uri: ad.mark.src }} style={StyleSheet.absoluteFill} resizeMode="stretch" onError={() => setFailed(ad.mark.src)} />
          </View>
          <Pressable
            style={[styles.over, zone(ad.badge)]}
            onPress={() => { onPress?.(); void core.openInfo(ad); }}
            accessibilityRole="link"
            accessibilityLabel={core.badgeLabel(lang)}
          />
        </View>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  place: { width: "100%", alignItems: "center" },
  box: { overflow: "hidden" },
  over: { position: "absolute" },
});
