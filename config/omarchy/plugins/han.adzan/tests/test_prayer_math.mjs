import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const pluginDir = path.resolve(import.meta.dirname, "..");
const rawJs = fs.readFileSync(path.join(pluginDir, "PrayerMath.js"), "utf8");
const runnableJs = rawJs.replace(/^\.pragma\s+library\s*/m, "");

const ctx = { Math, Date, JSON, Number, String, Array, RegExp, isFinite, isNaN };
vm.createContext(ctx);
vm.runInContext(runnableJs, ctx);

function minutesFromHHMM(hhmm) {
  const [h, m] = hhmm.split(":").map(Number);
  return h * 60 + m;
}

function assertCloseTime(actual, expected, toleranceMin, label) {
  const diff = Math.abs(minutesFromHHMM(actual) - minutesFromHHMM(expected));
  assert.ok(diff <= toleranceMin, `${label}: expected ${expected} (+/-${toleranceMin}m), got ${actual}`);
}

// 1. UI Safety: markup-shaped input & bounds
const evil = '<img src="https://example.invalid/tracker">Medan\r\n\t\x00';
const neutralized = ctx.neutralizeMarkup(evil);
assert.equal(neutralized.includes("<"), false);
assert.equal(neutralized.includes(">"), false);
assert.equal(neutralized.includes("\n"), false);
assert.equal(neutralized.includes("\x00"), false);

const evilGeo = ctx.parseLocationPayload(JSON.stringify({
  name: `<script>alert(1)</script>${"A".repeat(120)}`,
  country: "id<bad>",
  latitude: 3.58333,
  longitude: 98.66667
}));
assert.equal(evilGeo.valid, true);
assert.equal(evilGeo.name.includes("<"), false);
assert.ok(evilGeo.name.length <= 64);
assert.equal(evilGeo.country, "");

const badCoords = ctx.parseLocationPayload('{"name":"Pole","latitude":95,"longitude":200}');
assert.equal(badCoords.valid, false);

const geocodeRes = ctx.parseGeocodingResults(JSON.stringify({
  results: Array.from({ length: 12 }, (_, idx) => ({
    name: idx === 0 ? "<b>Medan</b>" : `City ${idx}`,
    admin1: "North Sumatra",
    country_code: "id",
    latitude: 3.58 + idx * 0.01,
    longitude: 98.66
  }))
}));
assert.equal(geocodeRes.length, 6);
assert.equal(geocodeRes[0].name, "bMedan/b");
assert.equal(geocodeRes[0].country, "ID");

// 2. Accuracy vs Kemenag RI schedule for 2026-12-12 (Medan & Jakarta)
const medan = ctx.computeDayTimes(2026, 12, 12, 3.58333, 98.66667, 7, { method: "kemenag" });
const medanMap = Object.fromEntries(medan.entries.map((e) => [e.id, e.timeText]));
console.log("Medan computed (2026-12-12):", medanMap);
assertCloseTime(medanMap.imsak, "04:50", 1, "Medan Imsak");
assertCloseTime(medanMap.fajr, "05:00", 1, "Medan Fajr");
assertCloseTime(medanMap.sunrise, "06:21", 2, "Medan Sunrise");
assertCloseTime(medanMap.dhuhr, "12:21", 1, "Medan Dhuhr");
assertCloseTime(medanMap.asr, "15:45", 1, "Medan Asr");
assertCloseTime(medanMap.maghrib, "18:19", 2, "Medan Maghrib");
assertCloseTime(medanMap.isha, "19:33", 1, "Medan Isha");

const jakarta = ctx.computeDayTimes(2026, 12, 12, -6.2088, 106.8456, 7, { method: "kemenag" });
const jktMap = Object.fromEntries(jakarta.entries.map((e) => [e.id, e.timeText]));
console.log("Jakarta computed (2026-12-12):", jktMap);
assertCloseTime(jktMap.fajr, "04:09", 1, "Jakarta Fajr");
assertCloseTime(jktMap.sunrise, "05:32", 2, "Jakarta Sunrise");
assertCloseTime(jktMap.dhuhr, "11:48", 1, "Jakarta Dhuhr");
assertCloseTime(jktMap.asr, "15:15", 1, "Jakarta Asr");
assertCloseTime(jktMap.maghrib, "18:03", 2, "Jakarta Maghrib");
assertCloseTime(jktMap.isha, "19:19", 1, "Jakarta Isha");

// 3. Countdown, adzan window & midnight rollover
// Make sure test runs reliably regardless of host TZ offset by explicitly testing
// evaluatePrayerState with Medan coordinates during local day & after local Isha.
const midday = new Date(2026, 11, 12, 15, 0, 0);
const stMid = ctx.evaluatePrayerState(midday, 3.58333, 98.66667, { method: "kemenag" });
assert.equal(stMid.currentPrayerId, "dhuhr");
assert.equal(stMid.nextAdzan.id, "asr");
assert.ok(stMid.nextAdzan.remainingSec > 0 && stMid.nextAdzan.remainingSec < 3600);

const maghribTarget = stMid.entries.find((e) => e.id === "maghrib");
const justEntering = new Date(maghribTarget.epochMs + 15000);
const stNow = ctx.evaluatePrayerState(justEntering, 3.58333, 98.66667, { method: "kemenag" });
assert.equal(stNow.adzanWindowActive.id, "maghrib");
assert.equal(stNow.nextAdzan.id, "isha");

const lateNight = new Date(2026, 11, 12, 23, 30, 0);
const stRollover = ctx.evaluatePrayerState(lateNight, 3.58333, 98.66667, { method: "kemenag" });
assert.equal(stRollover.nextAdzan.id, "fajr");
assert.equal(stRollover.nextAdzan.isTomorrow, true);

// 4. Countdown formatting (minutes >5m vs mm:ss <=5m)
assert.equal(ctx.formatCountdownShort(3660), "-1h 01m");
assert.equal(ctx.formatCountdownShort(600), "-10m");
assert.equal(ctx.formatCountdownShort(299), "-04:59");
assert.equal(ctx.formatCountdownShort(0), "-00:00");

// 5. Extreme polar latitude guard (never NaN)
const polar = ctx.computeDayTimes(2026, 6, 21, 78.22, 15.65, 2, { method: "mwl" });
for (const e of polar.entries) {
  assert.ok(/^\d{2}:\d{2}$/.test(e.timeText), `Polar valid time for ${e.id}: ${e.timeText}`);
}

// 6. Hijri date conversion
const hijri = ctx.hijriDateParts(new Date(2026, 11, 12, 12, 0, 0));
console.log("Hijri computed:", hijri);
assert.equal(hijri.year, 1448);
assert.equal(hijri.month, 7);
assert.ok(hijri.day >= 2 && hijri.day <= 4);

// 7. Verified Hadiths module
const hadithRaw = fs.readFileSync(path.join(pluginDir, "Hadiths.js"), "utf8").replace(/^\.pragma\s+library\s*/m, "");
const hCtx = { Math, Number, String, Array };
vm.createContext(hCtx);
vm.runInContext(hadithRaw, hCtx);
assert.ok(hCtx.HADITHS.length >= 5);
for (const h of hCtx.HADITHS) {
  assert.ok(h.arabic.length > 10);
  assert.ok(h.idText.length > 10);
  assert.ok(h.enText.length > 10);
  assert.ok(/Bukhari|Muslim/.test(h.source), `Verified citation required: ${h.source}`);
}
assert.equal(hCtx.pickHadith("fajr").id, "muslim-656");

// 8. Prayer Lock State Machine (T-5m lock -> T+5m minimum unlock gate)
const dhuhr = stMid.entries.find((e) => e.id === "dhuhr");
const dhuhrAnnotated = [{ ...dhuhr, dateKey: stMid.dateKey }];
const lockOpts = { prayerLockEnabled: true, preLockMinutes: 5, minPrayerMinutes: 5, audioPlaying: false };

// Before T-5m (T-6m): not locked
const beforePre = ctx.evaluateLockState(dhuhr.epochMs - 360000, dhuhrAnnotated, null, {}, lockOpts);
assert.equal(beforePre.locked, false);

// At T-5m exactly: enters pre-adzan lock, confirm disabled
const atPre = ctx.evaluateLockState(dhuhr.epochMs - 300000, dhuhrAnnotated, null, {}, lockOpts);
assert.equal(atPre.locked, true);
assert.equal(atPre.newlyTriggered, true);
assert.equal(atPre.adzanArrived, false);
assert.equal(atPre.canConfirm, false);
assert.equal(atPre.preRemainingSec, 300);

// At T+4m59s: still locked and confirm disabled
const beforeMinWait = ctx.evaluateLockState(dhuhr.epochMs + 299000, dhuhrAnnotated, atPre.activeLock, {}, lockOpts);
assert.equal(beforeMinWait.locked, true);
assert.equal(beforeMinWait.adzanArrived, true);
assert.equal(beforeMinWait.canConfirm, false);
assert.equal(beforeMinWait.unlockRemainingSec, 1);

// At T+5m while audioPlaying=true: wait until audio finishes
const whileAudio = ctx.evaluateLockState(dhuhr.epochMs + 300000, dhuhrAnnotated, atPre.activeLock, {}, { ...lockOpts, audioPlaying: true });
assert.equal(whileAudio.locked, true);
assert.equal(whileAudio.canConfirm, false);

// At T+25m (stickiness past auto-window while user was away praying): STILL locked & ready!
const stickyLater = ctx.evaluateLockState(dhuhr.epochMs + 25 * 60000, dhuhrAnnotated, atPre.activeLock, {}, lockOpts);
assert.equal(stickyLater.locked, true);
assert.equal(stickyLater.canConfirm, true);

// Resolved prayer key unlocks immediately & does not re-trigger
const resolvedMap = { [`${stMid.dateKey}:dhuhr`]: "completed" };
const afterDone = ctx.evaluateLockState(dhuhr.epochMs + 1000, dhuhrAnnotated, atPre.activeLock, resolvedMap, lockOpts);
assert.equal(afterDone.locked, false);

// Fresh boot long after prayer (T+30m) should NOT pop a stale lock
const staleBoot = ctx.evaluateLockState(dhuhr.epochMs + 30 * 60000, dhuhrAnnotated, null, {}, lockOpts);
assert.equal(staleBoot.locked, false);

// Stale active lock past 90m (e.g. lid closed at Dhuhr, reopened hours later) auto-expires cleanly
const staleWake = ctx.evaluateLockState(dhuhr.epochMs + 95 * 60000, dhuhrAnnotated, atPre.activeLock, {}, lockOpts);
assert.equal(staleWake.locked, false);
assert.equal(staleWake.expiredKey, `${stMid.dateKey}:dhuhr`);

// Active lock superseded by a subsequent prayer window expires old lock and enters new prayer
const asr = stMid.entries.find((e) => e.id === "asr");
const dhuhrAndAsr = [
  { ...dhuhr, dateKey: stMid.dateKey },
  { ...asr, dateKey: stMid.dateKey }
];
const superseded = ctx.evaluateLockState(asr.epochMs - 120000, dhuhrAndAsr, atPre.activeLock, {}, lockOpts);
assert.equal(superseded.locked, true);
assert.equal(superseded.expiredKey, `${stMid.dateKey}:dhuhr`);
assert.equal(superseded.activeLock.id, "asr");

// Test lock helper unlocks in 5s and dismisses cleanly
const tLock = ctx.makeTestLock(1000000, "dhuhr", "12:21");
const tEarly = ctx.evaluateLockState(1001000, [], tLock, {}, lockOpts);
assert.equal(tEarly.locked, true);
assert.equal(tEarly.canConfirm, false);
const tReady = ctx.evaluateLockState(1005000, [], tLock, {}, { ...lockOpts, audioPlaying: true });
assert.equal(tReady.canConfirm, true);

// Resolved keys pruning bound
const manyKeys = Object.fromEntries(Array.from({ length: 24 }, (_, i) => [`2026-12-${String(i + 1).padStart(2, "0")}:dhuhr`, "completed"]));
const pruned = ctx.pruneResolvedKeys(manyKeys, 16);
assert.equal(Object.keys(pruned).length, 16);

// Shared media pause/resume snapshot coordination helpers
const mediaNow = 2_000_000;
const mSnap = ctx.mergePausedEntries([], [
  { dbusName: "org.mpris.MediaPlayer2.spotify", identity: "Spotify", desktopEntry: "spotify", trackTitle: "Track A" }
], "han.adzan", mediaNow);
const mSnapMerged = ctx.mergePausedEntries(mSnap, [
  { dbusName: "org.mpris.MediaPlayer2.chromium.instance1", identity: "Chromium", desktopEntry: "chromium", trackTitle: "Clip B" }
], "han.break", mediaNow + 5000);
assert.equal(mSnapMerged.length, 2);
const mResumed = ctx.pickPlayersToResume([
  { dbusName: "org.mpris.MediaPlayer2.spotify", identity: "Spotify", desktopEntry: "spotify", trackTitle: "Track A", isPlaying: false, canPlay: true },
  { dbusName: "org.mpris.MediaPlayer2.chromium.instance1", identity: "Chromium", desktopEntry: "chromium", trackTitle: "Clip B", isPlaying: false, canPlay: true },
  { dbusName: "org.mpris.MediaPlayer2.mpv", identity: "mpv", desktopEntry: "mpv", trackTitle: "Manual", isPlaying: false, canPlay: true }
], mSnapMerged);
assert.equal(mResumed.length, 2);
// Quickshell/Qt 6 sequence objects (Mpris.players.values) are array-like, NOT Array.isArray === true
const qtSeqLike = {
  0: { dbusName: "org.mpris.MediaPlayer2.spotify", identity: "Spotify", desktopEntry: "spotify", trackTitle: "Track A", isPlaying: false, canPlay: true },
  1: { dbusName: "org.mpris.MediaPlayer2.chromium.instance1", identity: "Chromium", desktopEntry: "chromium", trackTitle: "Clip B", isPlaying: false, canPlay: true },
  length: 2
};
assert.equal(Array.isArray(qtSeqLike), false);
assert.equal(ctx.pickPlayersToResume(qtSeqLike, mSnapMerged).length, 2);
assert.equal(ctx.prunePausedEntries(mSnapMerged, mediaNow + 5 * 3600 * 1000, 4 * 3600 * 1000).length, 0);

// Static QML safety assertions
for (const qmlFile of ["BarWidget.qml", "LockOverlay.qml"]) {
  const qmlSrc = fs.readFileSync(path.join(pluginDir, qmlFile), "utf8");
  assert.ok(!qmlSrc.includes("Qt.formatDate("), `${qmlFile}: must avoid Qt.formatDate(locale) TypeError`);
  assert.ok(qmlSrc.includes("Text.PlainText"), `${qmlFile}: must enforce Text.PlainText`);
}
const lockQml = fs.readFileSync(path.join(pluginDir, "LockOverlay.qml"), "utf8");
assert.ok(lockQml.includes("confirmCompleted()"));
assert.ok(lockQml.includes("emergencyDismissed()"));
assert.ok(lockQml.includes("forceActiveFocus"));
assert.ok(lockQml.includes("currentTimeMs"));
const barQml = fs.readFileSync(path.join(pluginDir, "BarWidget.qml"), "utf8");
assert.ok(barQml.includes("PrepareForSleep"));
assert.ok(barQml.includes("LidClosed"));
assert.ok(barQml.includes("resumeMediaAfterLock"));
assert.ok(barQml.includes("sharedMediaPausedPath"));

console.log("ALL PRAYER MATH TESTS PASSED");
