import { test } from "node:test";
import assert from "node:assert/strict";
import * as core from "../src/core.ts";

const A = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const at = (s: string) => new Date(`${s}T12:00:00`);

test("viewsByDay: today first, trailing zeros dropped, older than 30 days gone", () => {
  let log: core.ViewLog = {};
  log = core.addView(log, A, at("2026-12-13"));
  log = core.addView(log, A, at("2026-12-15"));
  log = core.addView(log, A, at("2026-12-15"));
  log = core.addView(log, B, at("2026-11-01"));
  assert.deepEqual(core.encodeViews(log, at("2026-12-15")), { [A]: [2, 0, 1] });
  assert.deepEqual(core.encodeViews(log, at("2026-12-16")), { [A]: [0, 2, 0, 1] });
  assert.deepEqual(core.encodeViews({}, at("2026-12-15")), {});
});

test("viewsByDay: 100 ads at most, the most recently seen first", () => {
  const log: core.ViewLog = {};
  for (let i = 0; i < 120; i++) log[`ad-${i}`] = { [i < 20 ? "2026-12-15" : "2026-12-10"]: 1 };
  const out = core.encodeViews(log, at("2026-12-15"));
  assert.equal(Object.keys(out).length, 100);
  assert.deepEqual(out["ad-0"], [1]);
  assert.deepEqual(Object.keys(core.pruneViews(log, at("2026-12-15"))).length, 100);
});

test("parseViews keeps only well-formed days", () => {
  assert.deepEqual(core.parseViews('{"a":{"2026-12-15":2,"x":3,"2026-12-14":-1},"b":[1]}'), { a: { "2026-12-15": 2 } });
  assert.deepEqual(core.parseViews("not json"), {});
});

test("display width: at most the format, 440 for phone banners, nothing under three quarters", () => {
  assert.equal(core.displayWidth(390, 320), 390);
  assert.equal(core.displayWidth(600, 320), 440);
  assert.equal(core.displayWidth(600, 300), 300);
  assert.equal(core.displayWidth(239, 320), 0);
  assert.equal(core.displayWidth(240, 320), 240);
  assert.equal(core.displayWidth(0, 728), 0);
});

test("badge label by language, English otherwise", () => {
  assert.equal(core.badgeLabel("fr-FR"), "Muslim Ads : pourquoi cette pub ?");
  assert.equal(core.badgeLabel("sv"), "Muslim Ads: why this ad?");
});

test("readAnswer: ad, sleep, errors", () => {
  const ok = { key: "a", ad: A, img: "i", w: 320, h: 50, alt: "", click: "c", imp: "t", info: "w", lang: "fr", dir: "ltr", house: false, radius: 8, badge: { x: 0, y: 0, w: 1, h: 1 }, mark: { x: 0, y: 0, w: 1, h: 1, src: "m" }, future: 1 };
  assert.equal(core.readAnswer(ok as never, "a").kind, "ad");
  assert.deepEqual(core.readAnswer({ key: "a", sleep: true, error: "sleep", imp: "t" } as never, "a", 5), { kind: "sleep", imp: "t", receivedAt: 5 });
  assert.deepEqual(core.readAnswer({ key: "a", error: "no_ad" } as never, "a"), { kind: "empty", reason: "no_ad" });
  assert.deepEqual(core.readAnswer(undefined, "a"), { kind: "empty", reason: "no_ad" });
});

test("one request for slots shown together, with viewsByDay and client; impressions counted once", async () => {
  const calls: { url: string; body: any }[] = [];
  const stored = new Map<string, string>();
  globalThis.fetch = (async (url: string, init?: RequestInit) => {
    const body = init?.body ? JSON.parse(String(init.body)) : null;
    calls.push({ url, body });
    if (url.endsWith("/v1/serve")) {
      return new Response(JSON.stringify({
        impressionUrl: "https://x.test/v1/i",
        slots: body.slots.map((s: { key: string }, i: number) => (i === 0
          ? { key: s.key, ad: A, img: "i", w: 320, h: 50, alt: "", click: "c", imp: "imp-1", info: "w", lang: "fr", dir: "ltr", house: false, radius: 8, badge: { x: 0, y: 0, w: 1, h: 1 }, mark: { x: 0, y: 0, w: 1, h: 1, src: "m" } }
          : { key: s.key, error: "invalid_slot" })),
      }));
    }
    return new Response(null, { status: 204 });
  }) as typeof fetch;
  const errors: core.MuslimAdsError[] = [];
  core.setEnv({
    client: "react-native/test",
    platform: () => "ios",
    storage: () => ({ getItem: (k) => stored.get(k) ?? null, setItem: (k, v) => void stored.set(k, v) }),
    deviceLangs: () => ["fr-FR", "en-GB"],
    defaultTest: () => false,
    open: async () => {},
  });
  core.configure({ site: "ms_test", apiUrl: "https://x.test", onError: (e) => errors.push(e) });
  const [a, b] = await Promise.all([core.request("haut", "320x50", "fr"), core.request("bas", "bogus", "fr")]);
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].body.slots, [{ key: "haut", format: "320x50" }, { key: "bas", format: "bogus" }]);
  assert.deepEqual(calls[0].body.viewsByDay, {});
  assert.equal(calls[0].body.client, "react-native/test");
  assert.equal(calls[0].body.platform, "ios");
  assert.equal(calls[0].body.test, undefined);
  assert.deepEqual(calls[0].body.langs, ["fr-FR", "en-GB"]);
  assert.equal(a.kind, "ad");
  assert.equal(b.kind, "empty");
  assert.deepEqual(errors, [{ code: "invalid_slot", slot: "bas" }]);

  // A failed slot waits a minute: no request.
  assert.deepEqual(await core.request("bas", "bogus", "fr"), { kind: "empty", reason: "backoff" });
  assert.equal(calls.length, 1);

  if (a.kind !== "ad") return;
  core.adShown(a.ad, 357.6);
  core.adShown(a.ad, 357.6);
  await new Promise((r) => setTimeout(r, 20));
  const imps = calls.filter((c) => c.url.endsWith("/v1/i"));
  assert.equal(imps.length, 1);
  assert.deepEqual(imps[0].body, { t: [{ t: "imp-1", w: 358 }] });

  // The impression enters viewsByDay and seen for the next request.
  await core.request("haut", "320x50", "fr");
  const next = calls.filter((c) => c.url.endsWith("/v1/serve"))[1].body;
  assert.deepEqual(next.viewsByDay, { [A]: [1] });
  assert.deepEqual(next.seen, [A]);
});
