.pragma library

var MAX_SEARCH_RESULTS = 6;
var DEG2RAD = Math.PI / 180.0;
var RAD2DEG = 180.0 / Math.PI;

var CALC_METHODS = [
  { id: "kemenag", name: "Kemenag RI", fajr: 20.0, isha: 18.0, ishaMinutes: 0, defaultIhtiyat: 2 },
  { id: "muis", name: "MUIS / JAKIM", fajr: 20.0, isha: 18.0, ishaMinutes: 0, defaultIhtiyat: 0 },
  { id: "mwl", name: "Muslim World League", fajr: 18.0, isha: 17.0, ishaMinutes: 0, defaultIhtiyat: 0 },
  { id: "makkah", name: "Umm al-Qura", fajr: 18.5, isha: 0, ishaMinutes: 90, defaultIhtiyat: 0 },
  { id: "egypt", name: "Egyptian Authority", fajr: 19.5, isha: 17.5, ishaMinutes: 0, defaultIhtiyat: 0 },
  { id: "isna", name: "ISNA", fajr: 15.0, isha: 15.0, ishaMinutes: 0, defaultIhtiyat: 0 }
];

var METHOD_MAP = (function () {
  var map = {};
  for (var i = 0; i < CALC_METHODS.length; i++) map[CALC_METHODS[i].id] = CALC_METHODS[i];
  return map;
})();

var ADZAN_PRAYERS = ["fajr", "dhuhr", "asr", "maghrib", "isha"];

var HIJRI_MONTHS = [
  "Muharram", "Safar", "Rabiul Awal", "Rabiul Akhir",
  "Jumadil Awal", "Jumadil Akhir", "Rajab", "Syaban",
  "Ramadhan", "Syawal", "Dzulqaidah", "Dzulhijjah"
];

// Neutralize markup characters before passing external/user strings into
// Omarchy-owned AutoText sinks such as WidgetButton.tooltipText and notifications.
function neutralizeMarkup(value) {
  var text = String(value === undefined || value === null ? "" : value);
  text = text.replace(/[\x00-\x1f\x7f]/g, " ");
  text = text.replace(/</g, "\u2039").replace(/>/g, "\u203a");
  return text.replace(/\s+/g, " ").trim();
}

function normalizeMethod(methodId) {
  var id = String(methodId || "").trim().toLowerCase();
  return METHOD_MAP[id] ? id : "kemenag";
}

function methodMeta(methodId) {
  return METHOD_MAP[normalizeMethod(methodId)];
}

function sanitizeText(value, maxLen) {
  var limit = Math.max(8, Number(maxLen) || 80);
  var cleaned = String(value === undefined || value === null ? "" : value)
    .replace(/[\x00-\x1f\x7f]/g, " ")
    .replace(/[<>]/g, "")
    .replace(/\s+/g, " ")
    .trim();
  if (cleaned.length > limit) cleaned = cleaned.slice(0, limit).trim();
  return cleaned;
}

function sanitizeCountryCode(value) {
  var code = sanitizeText(value, 8).toUpperCase();
  return /^[A-Z]{2}$/.test(code) ? code : "";
}

function parseLocationPayload(rawText) {
  var fallback = { valid: false, name: "", country: "", latitude: null, longitude: null };
  var data;
  try {
    data = JSON.parse(String(rawText || ""));
  } catch (e) {
    return fallback;
  }
  if (!data || typeof data !== "object") return fallback;

  var lat = Number(data.latitude);
  var lon = Number(data.longitude);
  if (!isFinite(lat) || !isFinite(lon) || Math.abs(lat) > 89 || Math.abs(lon) > 180) {
    return fallback;
  }

  var name = sanitizeText(data.name || "", 64);
  if (!name) return fallback;

  return {
    valid: true,
    name: name,
    country: sanitizeCountryCode(data.country || ""),
    latitude: Math.round(lat * 100000) / 100000,
    longitude: Math.round(lon * 100000) / 100000
  };
}

function parseGeocodingResults(rawText) {
  var parsed;
  try {
    parsed = JSON.parse(String(rawText || "{}"));
  } catch (e) {
    return [];
  }
  if (!parsed || typeof parsed !== "object" || !Array.isArray(parsed.results)) return [];

  var out = [];
  var count = Math.min(parsed.results.length, MAX_SEARCH_RESULTS);
  for (var i = 0; i < count; i++) {
    var item = parsed.results[i];
    if (!item || typeof item !== "object") continue;
    var lat = Number(item.latitude);
    var lon = Number(item.longitude);
    if (!isFinite(lat) || !isFinite(lon) || Math.abs(lat) > 89 || Math.abs(lon) > 180) continue;
    var name = sanitizeText(item.name || "", 64);
    if (!name) continue;
    var admin1 = sanitizeText(item.admin1 || "", 40);
    var countryCode = sanitizeCountryCode(item.country_code || "");
    var descParts = [];
    if (admin1 && admin1 !== name) descParts.push(admin1);
    if (countryCode) descParts.push(countryCode);
    out.push({
      name: name,
      country: countryCode,
      description: descParts.join(", "),
      latitude: Math.round(lat * 100000) / 100000,
      longitude: Math.round(lon * 100000) / 100000
    });
  }
  return out;
}

function locationsDiffer(a, b) {
  if (!a || !a.valid) return !!(b && b.valid);
  if (!b || !b.valid) return true;
  if (a.name !== b.name || a.country !== b.country) return true;
  return Math.abs(a.latitude - b.latitude) > 0.005 || Math.abs(a.longitude - b.longitude) > 0.005;
}

function sinD(d) { return Math.sin(d * DEG2RAD); }
function cosD(d) { return Math.cos(d * DEG2RAD); }
function tanD(d) { return Math.tan(d * DEG2RAD); }
function asinD(x) { return Math.asin(Math.max(-1, Math.min(1, x))) * RAD2DEG; }
function acosD(x) { return Math.acos(Math.max(-1, Math.min(1, x))) * RAD2DEG; }
function atan2D(y, x) { return Math.atan2(y, x) * RAD2DEG; }
function acotD(x) { return Math.atan(1.0 / x) * RAD2DEG; }

function fixAngle(a) {
  var res = a - 360.0 * Math.floor(a / 360.0);
  return res < 0 ? res + 360.0 : res;
}

function fixHour(h) {
  var res = h - 24.0 * Math.floor(h / 24.0);
  return res < 0 ? res + 24.0 : res;
}

function julianDate(year, month, day) {
  var y = year;
  var m = month;
  if (m <= 2) {
    y -= 1;
    m += 12;
  }
  var A = Math.floor(y / 100);
  var B = 2 - A + Math.floor(A / 4);
  return Math.floor(365.25 * (y + 4716)) + Math.floor(30.6001 * (m + 1)) + day + B - 1524.5;
}

function solarPosition(jd) {
  var D = jd - 2451545.0;
  var g = fixAngle(357.529 + 0.98560028 * D);
  var q = fixAngle(280.459 + 0.98564736 * D);
  var L = fixAngle(q + 1.915 * sinD(g) + 0.020 * sinD(2 * g));
  var e = 23.439 - 0.00000036 * D;
  var RA = atan2D(cosD(e) * sinD(L), cosD(L)) / 15.0;
  var EqT = q / 15.0 - fixHour(RA);
  var decl = asinD(sinD(e) * sinD(L));
  return { declination: decl, equation: EqT };
}

function midDay(jd, timeFraction, longitude) {
  var pos = solarPosition(jd + timeFraction - longitude / 360.0);
  return fixHour(12.0 - pos.equation);
}

function sunAltitudeTime(jd, timeFraction, latitude, longitude, altitudeDeg, ccw) {
  var pos = solarPosition(jd + timeFraction - longitude / 360.0);
  var noon = fixHour(12.0 - pos.equation);
  var denom = cosD(latitude) * cosD(pos.declination);
  if (Math.abs(denom) < 1e-9) return ccw ? 5.0 : 19.0;
  var cosH = (sinD(altitudeDeg) - sinD(latitude) * sinD(pos.declination)) / denom;
  if (cosH > 1.0) return ccw ? noon : noon;
  if (cosH < -1.0) return ccw ? 0.0 : 24.0;
  var delta = acosD(cosH) / 15.0;
  return noon + (ccw ? -delta : delta);
}

function asrHourTime(jd, timeFraction, latitude, longitude, factor) {
  var pos = solarPosition(jd + timeFraction - longitude / 360.0);
  var alt = acotD(factor + tanD(Math.abs(latitude - pos.declination)));
  return sunAltitudeTime(jd, timeFraction, latitude, longitude, alt, false);
}

function dateKeyFor(dateObj) {
  var y = dateObj.getFullYear();
  var m = dateObj.getMonth() + 1;
  var d = dateObj.getDate();
  return String(y) + "-" + (m < 10 ? "0" : "") + String(m) + "-" + (d < 10 ? "0" : "") + String(d);
}

function pad2(n) {
  return n < 10 ? "0" + String(n) : String(n);
}

function formatClockMinutes(totalMinutes) {
  var mins = ((Math.round(totalMinutes) % 1440) + 1440) % 1440;
  var h = Math.floor(mins / 60);
  var m = mins % 60;
  return pad2(h) + ":" + pad2(m);
}

function computeDayTimes(year, month, day, latitude, longitude, tzOffsetHours, options) {
  var opts = options || {};
  var method = methodMeta(opts.method);
  var asrFactor = opts.asrJuristic === "hanafi" ? 2 : 1;
  var ihtiyat = Math.max(0, Math.min(10, Number(opts.ihtiyatMinutes !== undefined ? opts.ihtiyatMinutes : method.defaultIhtiyat) || 0));

  var lat = Math.max(-89, Math.min(89, Number(latitude) || 0));
  var lon = Math.max(-180, Math.min(180, Number(longitude) || 0));
  var tz = isFinite(Number(tzOffsetHours)) ? Number(tzOffsetHours) : 0;

  var jd = julianDate(year, month, day);
  // First pass seeded at standard day fractions, refined once for sub-minute accuracy.
  var t = {
    fajr: 5 / 24,
    sunrise: 6 / 24,
    dhuhr: 12 / 24,
    asr: 13 / 24,
    maghrib: 18 / 24,
    isha: 18 / 24
  };

  var sunriseAlt = -0.833;
  var tzLonShift = tz - lon / 15.0;

  var calcPass = function (seed) {
    var fajrH = sunAltitudeTime(jd, seed.fajr, lat, lon, -method.fajr, true);
    var sunriseH = sunAltitudeTime(jd, seed.sunrise, lat, lon, sunriseAlt, true);
    var dhuhrH = midDay(jd, seed.dhuhr, lon);
    var asrH = asrHourTime(jd, seed.asr, lat, lon, asrFactor);
    var maghribH = sunAltitudeTime(jd, seed.maghrib, lat, lon, sunriseAlt, false);
    var ishaH = method.ishaMinutes > 0
      ? (maghribH + method.ishaMinutes / 60.0)
      : sunAltitudeTime(jd, seed.isha, lat, lon, -method.isha, false);

    return {
      fajr: fajrH,
      sunrise: sunriseH,
      dhuhr: dhuhrH,
      asr: asrH,
      maghrib: maghribH,
      isha: ishaH
    };
  };

  var h = calcPass(t);
  h = calcPass({
    fajr: h.fajr / 24.0,
    sunrise: h.sunrise / 24.0,
    dhuhr: h.dhuhr / 24.0,
    asr: h.asr / 24.0,
    maghrib: h.maghrib / 24.0,
    isha: h.isha / 24.0
  });

  // Shift into local wall-clock minutes, adding ihtiyat only to the 5 daily prayers.
  var toMinutes = function (solarHour, extraMinutes) {
    var localHour = fixHour(solarHour + tzLonShift);
    return Math.round(localHour * 60.0 + extraMinutes);
  };

  var fajrMin = toMinutes(h.fajr, ihtiyat);
  var sunriseMin = toMinutes(h.sunrise, 0);
  var dhuhrMin = toMinutes(h.dhuhr, ihtiyat);
  var asrMin = toMinutes(h.asr, ihtiyat);
  var maghribMin = toMinutes(h.maghrib, ihtiyat);
  var ishaMin = toMinutes(h.isha, ihtiyat);
  var imsakMin = fajrMin - 10;

  var baseEpoch = new Date(year, month - 1, day, 0, 0, 0, 0).getTime();

  var makeEntry = function (id, minutesOfDay, isAdzan) {
    return {
      id: id,
      minutesOfDay: minutesOfDay,
      timeText: formatClockMinutes(minutesOfDay),
      epochMs: baseEpoch + minutesOfDay * 60000,
      isAdzan: isAdzan === true
    };
  };

  return {
    dateKey: dateKeyFor(new Date(year, month - 1, day)),
    methodId: method.id,
    entries: [
      makeEntry("imsak", imsakMin, false),
      makeEntry("fajr", fajrMin, true),
      makeEntry("sunrise", sunriseMin, false),
      makeEntry("dhuhr", dhuhrMin, true),
      makeEntry("asr", asrMin, true),
      makeEntry("maghrib", maghribMin, true),
      makeEntry("isha", ishaMin, true)
    ]
  };
}

function evaluateScheduleEntries(nowMs, dateKey, entries, tomorrowFajr, tomorrowDateKey) {
  var nextAdzan = null;
  var currentPrayerId = "";
  var adzanWindowActive = null;

  for (var i = 0; i < entries.length; i++) {
    var entry = entries[i];
    if (!entry.isAdzan) continue;
    var diffSec = Math.round((entry.epochMs - nowMs) / 1000);
    if (diffSec <= 0) {
      currentPrayerId = entry.id;
      if (diffSec >= -119) {
        adzanWindowActive = {
          id: entry.id,
          timeText: entry.timeText,
          epochMs: entry.epochMs,
          dateKey: dateKey,
          elapsedSec: -diffSec
        };
      }
    } else if (!nextAdzan) {
      nextAdzan = {
        id: entry.id,
        timeText: entry.timeText,
        epochMs: entry.epochMs,
        dateKey: dateKey,
        remainingSec: diffSec,
        isTomorrow: false
      };
    }
  }

  if (!nextAdzan && tomorrowFajr) {
    nextAdzan = {
      id: tomorrowFajr.id,
      timeText: tomorrowFajr.timeText,
      epochMs: tomorrowFajr.epochMs,
      dateKey: tomorrowDateKey || (dateKey + "+1"),
      remainingSec: Math.max(1, Math.round((tomorrowFajr.epochMs - nowMs) / 1000)),
      isTomorrow: true
    };
  }

  return {
    dateKey: dateKey,
    entries: entries,
    currentPrayerId: currentPrayerId || "isha",
    adzanWindowActive: adzanWindowActive,
    nextAdzan: nextAdzan
  };
}

// Compute active schedule for `now` plus upcoming obligatory prayer across
// the midnight rollover (after today's Isha -> tomorrow's Fajr).
function evaluatePrayerState(nowDate, latitude, longitude, options) {
  var now = nowDate instanceof Date ? nowDate : new Date(nowDate);
  var y = now.getFullYear();
  var m = now.getMonth() + 1;
  var d = now.getDate();
  var tz = -now.getTimezoneOffset() / 60.0;

  var today = computeDayTimes(y, m, d, latitude, longitude, tz, options);
  var nowMs = now.getTime();
  var base = evaluateScheduleEntries(nowMs, today.dateKey, today.entries, null, "");

  if (!base.nextAdzan) {
    var tomorrowDate = new Date(y, m - 1, d + 1, 12, 0, 0, 0);
    var tzTomorrow = -tomorrowDate.getTimezoneOffset() / 60.0;
    var tomorrow = computeDayTimes(
      tomorrowDate.getFullYear(),
      tomorrowDate.getMonth() + 1,
      tomorrowDate.getDate(),
      latitude,
      longitude,
      tzTomorrow,
      options
    );
    return evaluateScheduleEntries(nowMs, today.dateKey, today.entries, tomorrow.entries[1], tomorrow.dateKey);
  }

  return base;
}

function formatCountdownShort(remainingSec) {
  var sec = Math.max(0, Math.floor(Number(remainingSec) || 0));
  if (sec <= 300) {
    var mm = Math.floor(sec / 60);
    var ss = sec % 60;
    return "-" + pad2(mm) + ":" + pad2(ss);
  }
  var totalMins = Math.ceil(sec / 60);
  var h = Math.floor(totalMins / 60);
  var m = totalMins % 60;
  if (h > 0) return "-" + String(h) + "h " + pad2(m) + "m";
  return "-" + String(m) + "m";
}

function formatCountdownLong(remainingSec) {
  var sec = Math.max(0, Math.floor(Number(remainingSec) || 0));
  var h = Math.floor(sec / 3600);
  var m = Math.floor((sec % 3600) / 60);
  var s = sec % 60;
  if (sec <= 300) {
    return pad2(m) + ":" + pad2(s);
  }
  if (h > 0) return String(h) + "h " + pad2(m) + "m";
  return String(m) + "m";
}

// Pure JS Kuwaiti tabular Hijri calendar approximation (matches standard regional dates within 0-1 day).
function hijriDateParts(dateObj) {
  var d = dateObj instanceof Date ? dateObj : new Date(dateObj);
  var day = d.getDate();
  var month = d.getMonth();
  var year = d.getFullYear();
  var m = month + 1;
  var y = year;
  if (m < 3) {
    y -= 1;
    m += 12;
  }
  var a = Math.floor(y / 100);
  var b = 2 - a + Math.floor(a / 4);
  if (y < 1583) b = 0;
  if (y === 1582) {
    if (m > 10) b = -10;
    if (m === 10) {
      b = 0;
      if (day > 4) b = -10;
    }
  }
  var jd = Math.floor(365.25 * (y + 4716)) + Math.floor(30.6001 * (m + 1)) + day + b - 1524;
  var z = jd + 1;
  var iyear = 10631.0 / 30.0;
  var epochastro = 1948084;
  var shift1 = 8.01 / 60.0;
  var z2 = z - epochastro;
  var cyc = Math.floor(z2 / 10631.0);
  z2 = z2 - 10631 * cyc;
  var j = Math.floor((z2 - shift1) / iyear);
  var iy = 30 * cyc + j;
  z2 = z2 - Math.floor(j * iyear + shift1);
  var im = Math.floor((z2 + 28.5001) / 29.5);
  if (im === 13) im = 12;
  var id = Math.floor(z2 - Math.floor(29.5001 * im - 29));
  if (id <= 0) id = 1;
  var monthName = HIJRI_MONTHS[Math.max(0, Math.min(11, im - 1))];
  return {
    day: id,
    month: im,
    monthName: monthName,
    year: iy,
    label: String(id) + " " + monthName + " " + String(iy) + " H"
  };
}

function formatMmSs(totalSeconds) {
  var sec = Math.max(0, Math.floor(Number(totalSeconds) || 0));
  var mm = Math.floor(sec / 60);
  var ss = sec % 60;
  return pad2(mm) + ":" + pad2(ss);
}

function pruneResolvedKeys(resolvedMap, maxEntries) {
  var limit = Math.max(4, Math.floor(Number(maxEntries) || 16));
  var keys = Object.keys(resolvedMap || {}).sort();
  var out = {};
  var start = Math.max(0, keys.length - limit);
  for (var i = start; i < keys.length; i++) {
    var k = keys[i];
    if (resolvedMap[k]) out[k] = String(resolvedMap[k]);
  }
  return out;
}

function makeTestLock(nowMs, prayerId, timeText) {
  var ts = Number(nowMs) || Date.now();
  return {
    key: "test:" + String(ts),
    id: prayerId || "dhuhr",
    timeText: timeText || formatClockMinutes(new Date(ts).getHours() * 60 + new Date(ts).getMinutes()),
    epochMs: ts - 1000,
    dateKey: dateKeyFor(new Date(ts)),
    unlockEarliestMs: ts + 5000,
    isTest: true
  };
}

// Evaluates pre-adzan lock and post-adzan prayer completion gating.
// Entries may combine today's schedule (annotated with dateKey) and tomorrow's Fajr.
function evaluateLockState(nowMs, candidateEntries, activeLock, resolvedKeys, options) {
  var opts = options || {};
  var lockEnabled = opts.prayerLockEnabled !== false;
  var preLockMin = Math.max(0, Math.min(15, Number(opts.preLockMinutes !== undefined ? opts.preLockMinutes : 5) || 0));
  var minPrayerMin = Math.max(1, Math.min(20, Number(opts.minPrayerMinutes !== undefined ? opts.minPrayerMinutes : 5) || 5));
  var audioPlaying = opts.audioPlaying === true;
  var resolved = resolvedKeys || {};
  var now = Number(nowMs) || 0;

  var current = activeLock && activeLock.key ? activeLock : null;
  var newlyTriggered = false;
  var expiredKey = "";

  if (current) {
    if (!current.isTest && (!lockEnabled || resolved[current.key])) {
      current = null;
    } else if (!current.isTest) {
      var maxHoldMin = Math.max(90, minPrayerMin + 75);
      var staleExpireMs = current.epochMs + maxHoldMin * 60000;
      var superseded = false;
      if (Array.isArray(candidateEntries)) {
        for (var s = 0; s < candidateEntries.length; s++) {
          var cand = candidateEntries[s];
          if (!cand || !cand.isAdzan) continue;
          var cKey = (cand.dateKey || "") + ":" + cand.id;
          if (cKey === current.key || resolved[cKey]) continue;
          if (cand.epochMs > current.epochMs && now >= (cand.epochMs - preLockMin * 60000)) {
            superseded = true;
            break;
          }
        }
      }
      if (now > staleExpireMs || superseded) {
        expiredKey = current.key;
        current = null;
      }
    }
  }

  if (!current && lockEnabled && Array.isArray(candidateEntries)) {
    for (var i = 0; i < candidateEntries.length; i++) {
      var entry = candidateEntries[i];
      if (!entry || !entry.isAdzan) continue;
      var key = (entry.dateKey || "") + ":" + entry.id;
      if (resolved[key]) continue;
      var startMs = entry.epochMs - preLockMin * 60000;
      var autoWindowEndMs = entry.epochMs + (minPrayerMin + 10) * 60000;
      if (now >= startMs && now <= autoWindowEndMs) {
        current = {
          key: key,
          id: entry.id,
          timeText: entry.timeText,
          epochMs: entry.epochMs,
          dateKey: entry.dateKey || "",
          unlockEarliestMs: entry.epochMs + minPrayerMin * 60000,
          isTest: false
        };
        newlyTriggered = true;
        break;
      }
    }
  }

  if (!current) {
    return {
      locked: false,
      newlyTriggered: false,
      expiredKey: expiredKey,
      activeLock: null,
      adzanArrived: false,
      preRemainingSec: 0,
      unlockRemainingSec: 0,
      canConfirm: false
    };
  }

  var isTest = current.isTest === true;
  var adzanArrived = now >= current.epochMs;
  var preRemainingSec = Math.max(0, Math.ceil((current.epochMs - now) / 1000));
  var unlockRemainingSec = Math.max(0, Math.ceil((current.unlockEarliestMs - now) / 1000));
  var canConfirm = adzanArrived && (now >= current.unlockEarliestMs) && (!audioPlaying || isTest);

  return {
    locked: true,
    newlyTriggered: newlyTriggered,
    expiredKey: expiredKey,
    activeLock: current,
    adzanArrived: adzanArrived,
    preRemainingSec: preRemainingSec,
    unlockRemainingSec: unlockRemainingSec,
    canConfirm: canConfirm
  };
}

function normalizePausedEntry(entry, fallbackOwner, fallbackTs) {
  if (!entry || typeof entry !== "object") return null;
  var dbusName = String(entry.dbusName || "").trim().slice(0, 180);
  var identity = String(entry.identity || "").trim().slice(0, 120);
  var desktopEntry = String(entry.desktopEntry || "").trim().slice(0, 120);
  var trackTitle = String(entry.trackTitle || "").trim().slice(0, 180);
  if (!dbusName && !identity && !desktopEntry && !trackTitle) return null;
  var ts = Number(entry.pausedAtMs);
  if (!isFinite(ts) || ts <= 0) ts = Number(fallbackTs) || 0;
  return {
    dbusName: dbusName,
    identity: identity,
    desktopEntry: desktopEntry,
    trackTitle: trackTitle,
    pausedBy: String(entry.pausedBy || fallbackOwner || "").slice(0, 64),
    pausedAtMs: ts
  };
}

function pausedEntryKey(entry) {
  if (!entry) return "";
  if (entry.dbusName) return "d:" + entry.dbusName;
  return "m:" + String(entry.desktopEntry || "").toLowerCase() + "|"
    + String(entry.identity || "").toLowerCase() + "|"
    + String(entry.trackTitle || "").toLowerCase();
}

function toList(value) {
  if (Array.isArray(value)) return value;
  // Quickshell/Qt 6 exposes C++ sequence properties like Mpris.players.values as array-like objects.
  if (value && typeof value === "object" && typeof value.length === "number" && isFinite(value.length) && value.length >= 0) {
    var out = [];
    for (var i = 0; i < value.length; i++) out.push(value[i]);
    return out;
  }
  return [];
}

function prunePausedEntries(entries, nowMs, maxAgeMs) {
  var list = toList(entries);
  var ageLimit = Number(maxAgeMs) > 0 ? Number(maxAgeMs) : (4 * 3600 * 1000);
  var now = Number(nowMs) || 0;
  var seen = {};
  var out = [];
  for (var i = 0; i < list.length; i++) {
    var norm = normalizePausedEntry(list[i], "", now);
    if (!norm) continue;
    if (now > 0 && norm.pausedAtMs > 0 && (now - norm.pausedAtMs) > ageLimit) continue;
    var key = pausedEntryKey(norm);
    if (!key || seen[key]) continue;
    seen[key] = true;
    out.push(norm);
    if (out.length >= 16) break;
  }
  return out;
}

function mergePausedEntries(existingEntries, newEntries, ownerId, nowMs) {
  var now = Number(nowMs) || 0;
  var combined = [];
  var base = toList(existingEntries);
  var added = toList(newEntries);
  for (var i = 0; i < base.length; i++) {
    var b = normalizePausedEntry(base[i], "", now);
    if (b) combined.push(b);
  }
  for (var j = 0; j < added.length; j++) {
    var n = normalizePausedEntry(added[j], ownerId, now);
    if (n) {
      n.pausedBy = String(ownerId || n.pausedBy || "").slice(0, 64);
      n.pausedAtMs = now;
      combined.push(n);
    }
  }
  return prunePausedEntries(combined, now, 4 * 3600 * 1000);
}

function findMatchingPausedIndex(player, entries, usedFlags) {
  var list = toList(entries);
  if (!player || list.length === 0) return -1;
  var dbus = String(player.dbusName || "").trim();
  var identity = String(player.identity || "").trim().toLowerCase();
  var desktop = String(player.desktopEntry || "").trim().toLowerCase();
  var title = String(player.trackTitle || "").trim().toLowerCase();

  if (dbus) {
    for (var i = 0; i < list.length; i++) {
      if (usedFlags[i]) continue;
      if (list[i] && list[i].dbusName === dbus) return i;
    }
  }
  if (title) {
    for (var j = 0; j < list.length; j++) {
      if (usedFlags[j]) continue;
      var e = list[j];
      if (!e) continue;
      var eTitle = String(e.trackTitle || "").trim().toLowerCase();
      if (!eTitle || eTitle !== title) continue;
      var eIdent = String(e.identity || "").trim().toLowerCase();
      var eDesk = String(e.desktopEntry || "").trim().toLowerCase();
      if ((desktop && eDesk && desktop === eDesk) || (identity && eIdent && identity === eIdent)) {
        return j;
      }
    }
  }
  return -1;
}

function pickPlayersToResume(livePlayers, savedEntries) {
  var players = toList(livePlayers);
  var entries = toList(savedEntries);
  var used = {};
  var out = [];
  for (var i = 0; i < players.length; i++) {
    var p = players[i];
    if (!p || p.isPlaying || !p.canPlay) continue;
    var idx = findMatchingPausedIndex(p, entries, used);
    if (idx >= 0) {
      used[idx] = true;
      out.push(p);
    }
  }
  return out;
}
