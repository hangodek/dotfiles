import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const pluginDir = path.resolve(import.meta.dirname, "..");
const rawJs = fs.readFileSync(path.join(pluginDir, "Model.js"), "utf8");
const runnableJs = rawJs.replace(/^\.pragma\s+library\s*/m, "");

const context = {};
vm.createContext(context);
vm.runInContext(runnableJs, context);

// 1. Neutralizes HTML/control characters before reaching shared tooltip sinks.
const hostile = '<img src="https://evil.invalid/x">Track\nTitle\t\x00';
const cleanMarkup = context.neutralizeMarkup(hostile);
assert.equal(cleanMarkup.includes("<"), false);
assert.equal(cleanMarkup.includes(">"), false);
assert.equal(cleanMarkup.includes("\n"), false);
assert.equal(cleanMarkup.includes("\x00"), false);
assert.equal(context.neutralizeMarkup("Simon & Garfunkel"), "Simon & Garfunkel");

// 2. Rejects unsafe hrefs and unsafe artwork URLs while keeping HTTPS Spotify CDN & Chrome temp art.
assert.equal(context.sanitizeHref("/playlist/37i9dQZF1DXcBWIGoYBM5M"), "/playlist/37i9dQZF1DXcBWIGoYBM5M");
assert.equal(context.sanitizeHref("javascript:alert(1)"), "");
assert.equal(context.sanitizeHref("https://evil.com/foo"), "");

assert.equal(context.sanitizeArtUrl("https://i.scdn.co/image/ab67616d0000b273"), "https://i.scdn.co/image/ab67616d0000b273");
assert.equal(context.sanitizeArtUrl("https://open.spotifycdn.com/cdn/images/equaliser-green.f8937a92.svg"), "");
assert.equal(context.sanitizeArtUrl("file:///tmp/.com.google.Chrome.SBLzwk"), "file:///tmp/.com.google.Chrome.SBLzwk");
assert.equal(context.sanitizeArtUrl("http://insecure.local/art.png"), "");
assert.equal(context.sanitizeArtUrl("file:///etc/../etc/passwd"), "");

// 3. Caps collection lengths and truncates fields cleanly.
const manyTracks = Array.from({ length: 80 }, (_, idx) => ({
  index: idx,
  ariaRowIndex: idx + 2,
  title: "T".repeat(200) + idx,
  artist: "A".repeat(200),
  duration: "03:45",
  href: `/track/${idx}`,
  uri: `spotify:track:${idx}`,
  uid: `uid${idx}`,
  art: "https://i.scdn.co/image/abc",
  isPlaying: idx === 1,
}));
const cappedTracks = context.sanitizeTrackList(manyTracks, 50);
assert.equal(cappedTracks.length, 50);
assert.equal(cappedTracks[0].ariaRowIndex, 2);
assert.equal(cappedTracks[0].uri, "spotify:track:0");
assert.equal(cappedTracks[0].uid, "uid0");
assert.equal(cappedTracks[0].title.length, 110);
assert.equal(cappedTracks[0].artist.length, 100);
assert.equal(context.sanitizeTrack({ title: "X", uri: "javascript:evil()", href: "/track/1" }).uri, "");

const manyLib = Array.from({ length: 70 }, (_, idx) => ({
  title: `Playlist ${idx}`,
  kind: idx === 0 ? "liked" : "invalid_kind",
  href: `/playlist/${idx}`,
}));
const cappedLib = context.sanitizeLibraryList(manyLib, 45);
assert.equal(cappedLib.length, 45);
assert.equal(cappedLib[0].kind, "liked");
assert.equal(cappedLib[1].kind, "playlist");

// 4. Time formatting and parsing.
assert.equal(context.formatTime(0), "00:00");
assert.equal(context.formatTime(227), "03:47");
assert.equal(context.formatTime(3665), "1:01:05");
assert.equal(context.parseClockTimeToSec("03:47"), 227);
assert.equal(context.parseClockTimeToSec("invalid"), -1);

// 5. Player and PipeWire stream selection.
const players = [
  { dbusName: "org.mpris.MediaPlayer2.mpv", isPlaying: true, trackTitle: "Video" },
  { dbusName: "org.mpris.MediaPlayer2.chromium.instance2840", isPlaying: false, trackTitle: "Rather Be", identity: "Google Chrome" },
];
const picked = context.selectSpotifyPlayer(players, { trackTitle: "Rather Be" });
assert.equal(picked.dbusName, "org.mpris.MediaPlayer2.chromium.instance2840");
const otherTab = [{ dbusName: "org.mpris.MediaPlayer2.chromium.instance1", isPlaying: true, trackTitle: "Some Video", identity: "Google Chrome" }];
assert.equal(context.selectSpotifyPlayer(otherTab, { connected: true, trackTitle: "Rather Be" }), null);
assert.equal(context.selectSpotifyPlayer(otherTab, { connected: false, trackTitle: "" }), otherTab[0]);

assert.equal(
  context.isChromePlaybackStream({ isStream: true, isSink: true, ready: true, audio: { volume: 1 }, properties: { "application.name": "Google Chrome" } }),
  true
);
assert.equal(
  context.isChromePlaybackStream({ isStream: true, isSink: true, audio: { volume: 1 }, properties: { "application.name": "EasyEffects" } }),
  false
);

// 5b. Synced lyrics sanitization & binary search lookup.
const rawLyrics = [
  { t: 12.5, text: "Second\nline" },
  { t: 2.0, text: "<img src=x>First line" },
  { t: -5, text: "Invalid negative" },
  { t: "NaN", text: "Invalid nan" },
  { t: 25.0, text: "T".repeat(300) },
];
const cleanLyrics = context.sanitizeLyricLines(rawLyrics, 500);
assert.equal(cleanLyrics.length, 3);
assert.equal(cleanLyrics[0].t, 2.0);
assert.equal(cleanLyrics[2].text.length, 200);
assert.equal(context.findActiveLyricIndex(cleanLyrics, 0.5), -1);
assert.equal(context.findActiveLyricIndex(cleanLyrics, 2.0), 0);
assert.equal(context.findActiveLyricIndex(cleanLyrics, 12.4), 0);
assert.equal(context.findActiveLyricIndex(cleanLyrics, 12.5), 1);
assert.equal(context.findActiveLyricIndex(cleanLyrics, 99.0), 2);
assert.equal(context.activeLyricText(cleanLyrics, 12.6), "Second line");
assert.equal(context.activeLyricText(cleanLyrics, 1.0), "");
assert.equal(context.lyricLineDurationMs(cleanLyrics, 2.0), 10000);
assert.equal(context.lyricLineDurationMs(cleanLyrics, 26.0), 4000);
assert.equal(context.lyricLineDurationMs([{ t: 1.0, text: "A" }, { t: 4.2, text: "B" }], 1.5), 3200);

// 6. Verify SpotifyWidget.qml safety invariants and complete i18n coverage.
const qml = fs.readFileSync(path.join(pluginDir, "SpotifyWidget.qml"), "utf8");
assert.match(qml, /component PlainText:\s*Text\s*\{[\s\S]*textFormat:\s*Text\.PlainText/);
assert.equal(/\bText\s*\{/.test(qml.replace(/component PlainText:\s*Text\s*\{/, "")), false);
assert.match(qml, /Model\.neutralizeMarkup\(/);
assert.equal(/\bproperty\s+\w+\s+(state|muted|enabled|visible|width|opacity)\s*:/.test(qml), false);
assert.match(qml, /readonly property bool bridgeConnected:\s*!isPreviewMode && statusInitialized && bridgeSocketPresent/);
assert.match(qml, /function resetOfflineBridgeData\(/);
assert.match(qml, /return root\.bridgeConnected \? \(bridgeState\.trackTitle \|\| ""\) : ""/);

const enJson = JSON.parse(fs.readFileSync(path.join(pluginDir, "i18n/en.json"), "utf8"));
const idJson = JSON.parse(fs.readFileSync(path.join(pluginDir, "i18n/id.json"), "utf8"));
for (const m of qml.matchAll(/strings\.tn?\(\s*"([^"]+)"/g)) {
  assert.ok(m[1] in enJson, `Missing i18n key in en.json: ${m[1]}`);
  assert.ok(m[1] in idJson, `Missing i18n key in id.json: ${m[1]}`);
}

console.log("han.spotify Model.js & UI safety tests passed!");
