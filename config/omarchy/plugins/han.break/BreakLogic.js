.pragma library

var MICRO_TIPS = [
  {
    idText: "Alihkan pandangan ke objek berjarak minimal 6 meter dan berkedip pelan.",
    enText: "Look at an object at least 6 meters (20 ft) away and blink slowly."
  },
  {
    idText: "Lepaskan tangan dari keyboard, turunkan bahu, dan lemaskan leher.",
    enText: "Take your hands off the keyboard, drop your shoulders, and relax your neck."
  },
  {
    idText: "Lemaskan rahang dan tarik napas dalam agar mata dan fokus kembali segar.",
    enText: "Unclench your jaw and take slow breaths to rest visual focus."
  }
];

var LONG_TIPS = [
  {
    idText: "Berdiri dari kursi, berjalan sebentar, regangkan punggung, dan minum air putih.",
    enText: "Stand up, walk around briefly, stretch your spine and wrists, and drink water."
  },
  {
    idText: "Jauhkan diri dari layar beberapa menit agar sirkulasi dan energi kognitif pulih penuh.",
    enText: "Step away from screens for a few minutes to restore systemic circulation and focus."
  }
];

function pad2(n) {
  return n < 10 ? "0" + String(n) : String(n);
}

function formatMmSs(totalSeconds) {
  var sec = Math.max(0, Math.floor(Number(totalSeconds) || 0));
  var mm = Math.floor(sec / 60);
  var ss = sec % 60;
  return pad2(mm) + ":" + pad2(ss);
}

function formatBarCountdown(totalSeconds) {
  var sec = Math.max(0, Math.ceil(Number(totalSeconds) || 0));
  if (sec < 60) return String(sec) + "s";
  var mins = Math.ceil(sec / 60);
  if (mins >= 60) {
    var h = Math.floor(mins / 60);
    var m = mins % 60;
    return String(h) + "h" + (m > 0 ? (" " + pad2(m) + "m") : "");
  }
  return String(mins) + "m";
}

function formatPanelCountdown(totalSeconds) {
  var sec = Math.max(0, Math.ceil(Number(totalSeconds) || 0));
  if (sec < 120) return formatMmSs(sec);
  return formatBarCountdown(sec);
}

function pickTip(type, seed) {
  var list = type === "long" ? LONG_TIPS : MICRO_TIPS;
  var idx = Math.abs(Math.floor(Number(seed) || 0)) % list.length;
  return list[idx];
}

function normalizeConfig(opts) {
  var o = opts || {};
  var microIntMin = Math.max(5, Math.min(120, Number(o.microIntervalMinutes !== undefined ? o.microIntervalMinutes : 20) || 20));
  var microDurSec = Math.max(10, Math.min(180, Number(o.microDurationSeconds !== undefined ? o.microDurationSeconds : 25) || 25));
  var longIntMin = Math.max(microIntMin, Math.min(180, Number(o.longIntervalMinutes !== undefined ? o.longIntervalMinutes : 50) || 50));
  var longDurSec = Math.max(60, Math.min(1800, Number(o.longDurationSeconds !== undefined ? o.longDurationSeconds : 600) || 600));
  var rawIdle = o.idleResetMinutes !== undefined ? Number(o.idleResetMinutes) : 2;
  var idleMin = Math.max(0, Math.min(30, isFinite(rawIdle) ? rawIdle : 2));
  var idleResetSec = idleMin * 60;
  var longResetSec = idleMin > 0 ? Math.max(idleResetSec, longDurSec) : 0;
  return {
    enabled: o.enabled !== false,
    microIntervalSec: microIntMin * 60,
    microDurationSec: microDurSec,
    longIntervalSec: longIntMin * 60,
    longDurationSec: longDurSec,
    idleResetSec: idleResetSec,
    longResetSec: longResetSec,
    deferNearPrayer: o.deferNearPrayer !== false
  };
}

function nearestUpcomingPrayerSec(scheduleObj, nowMs) {
  if (!scheduleObj || !Array.isArray(scheduleObj.adzanEpochs)) return -1;
  var best = -1;
  for (var i = 0; i < scheduleObj.adzanEpochs.length; i++) {
    var entry = scheduleObj.adzanEpochs[i];
    if (!entry || !isFinite(entry.epochMs)) continue;
    var diffSec = Math.round((Number(entry.epochMs) - nowMs) / 1000);
    if (diffSec >= 0 && (best < 0 || diffSec < best)) {
      best = diffSec;
    }
  }
  return best;
}

function computeNextInfo(state, cfg) {
  var microLeft = Math.max(0, cfg.microIntervalSec - Math.max(0, state.microElapsedSec || 0));
  var longLeft = Math.max(0, cfg.longIntervalSec - Math.max(0, state.longElapsedSec || 0));
  if (longLeft <= microLeft + 120) {
    return {
      nextType: "long",
      nextInSec: longLeft,
      microLeftSec: microLeft,
      longLeftSec: longLeft
    };
  }
  return {
    nextType: "micro",
    nextInSec: microLeft,
    microLeftSec: microLeft,
    longLeftSec: longLeft
  };
}

function finishActiveBreakState(state) {
  var active = state.activeBreak;
  var wasLong = !!(active && active.type === "long");
  return {
    microElapsedSec: 0,
    longElapsedSec: wasLong ? 0 : Math.max(0, state.longElapsedSec || 0),
    activeBreak: null,
    pausedUntilMs: state.pausedUntilMs || 0,
    awaySinceMs: 0
  };
}

function startBreakState(state, breakType, nowMs, cfg, isPreview) {
  var durationSec = breakType === "long" ? cfg.longDurationSec : cfg.microDurationSec;
  if (isPreview) durationSec = breakType === "long" ? Math.min(15, cfg.longDurationSec) : Math.min(10, cfg.microDurationSec);
  return {
    microElapsedSec: state.microElapsedSec || 0,
    longElapsedSec: state.longElapsedSec || 0,
    pausedUntilMs: 0,
    awaySinceMs: 0,
    activeBreak: {
      type: breakType === "long" ? "long" : "micro",
      durationSec: durationSec,
      startedAtMs: nowMs,
      endsAtMs: nowMs + durationSec * 1000,
      isPreview: isPreview === true
    }
  };
}

// Pure transition engine for periodic break scheduling, sleep/lid pause, and two-tier idle resets.
function stepState(prevState, nowMs, deltaSec, context, opts) {
  var cfg = normalizeConfig(opts);
  var ctx = context || {};
  var st = {
    microElapsedSec: Math.max(0, Number(prevState && prevState.microElapsedSec) || 0),
    longElapsedSec: Math.max(0, Number(prevState && prevState.longElapsedSec) || 0),
    activeBreak: (prevState && prevState.activeBreak) ? prevState.activeBreak : null,
    pausedUntilMs: Number(prevState && prevState.pausedUntilMs) || 0,
    awaySinceMs: Math.max(0, Number(prevState && prevState.awaySinceMs) || 0)
  };

  var delta = Math.max(0, Number(deltaSec) || 0);
  var idleReset = false;
  var triggeredBreak = null;
  var finishedBreak = null;
  var preIdleRefundedSec = 0;

  if (st.pausedUntilMs > 0 && nowMs >= st.pausedUntilMs) {
    st.pausedUntilMs = 0;
  }

  // Handle active break countdown first (wall-clock endsAtMs completes naturally across sleep/lid close).
  if (st.activeBreak) {
    var remSec = Math.max(0, Math.ceil((st.activeBreak.endsAtMs - nowMs) / 1000));
    if (ctx.prayerLockActive && !st.activeBreak.isPreview) {
      // Yield fullscreen cleanly to mandatory prayer lock
      finishedBreak = st.activeBreak.type;
      st = finishActiveBreakState(st);
      return {
        state: st,
        idleReset: false,
        didWork: false,
        preIdleRefundedSec: 0,
        triggeredBreak: null,
        finishedBreak: finishedBreak,
        breakRemainingSec: 0,
        deferredByPrayer: true,
        next: computeNextInfo(st, cfg)
      };
    } else if (remSec <= 0) {
      finishedBreak = st.activeBreak.type;
      st = finishActiveBreakState(st);
      return {
        state: st,
        idleReset: false,
        didWork: false,
        preIdleRefundedSec: 0,
        triggeredBreak: null,
        finishedBreak: finishedBreak,
        breakRemainingSec: 0,
        deferredByPrayer: false,
        next: computeNextInfo(st, cfg)
      };
    } else {
      return {
        state: st,
        idleReset: false,
        didWork: false,
        preIdleRefundedSec: 0,
        triggeredBreak: null,
        finishedBreak: null,
        breakRemainingSec: remSec,
        deferredByPrayer: false,
        next: computeNextInfo(st, cfg)
      };
    }
  }

  var isAway = !!(ctx.userIdle || ctx.sysLocked || ctx.sleeping || ctx.darkLidClosed);
  var sleepGap = delta >= 15;
  var ctxAwaySince = Number(ctx.awaySinceMs || 0);
  var lockHeldSec = Math.max(0, Number(ctx.lockHeldSec) || 0);
  var wasAway = st.awaySinceMs > 0;

  // Track wall-clock away window across suspend, lid closure, idle, or screen lock.
  if (isAway || sleepGap) {
    if (!wasAway) {
      if (ctxAwaySince > 0) st.awaySinceMs = ctxAwaySince;
      else if (lockHeldSec > 0) st.awaySinceMs = Math.max(0, nowMs - lockHeldSec * 1000);
      else if (sleepGap) st.awaySinceMs = Math.max(0, nowMs - delta * 1000);
      else st.awaySinceMs = nowMs;

      // Rewind work time that elapsed between idle start and idle detection.
      var reqRefund = Number(ctx.preIdleRefundSec || 0);
      if (ctx.userIdle && isFinite(reqRefund) && reqRefund > 0) {
        var clampedRefund = Math.min(300, reqRefund);
        var beforeMicro = st.microElapsedSec;
        var beforeLong = st.longElapsedSec;
        st.microElapsedSec = Math.max(0, st.microElapsedSec - clampedRefund);
        st.longElapsedSec = Math.max(0, st.longElapsedSec - clampedRefund);
        preIdleRefundedSec = Math.max(beforeMicro - st.microElapsedSec, beforeLong - st.longElapsedSec);
      }
    } else if (ctxAwaySince > 0 && ctxAwaySince < st.awaySinceMs) {
      st.awaySinceMs = ctxAwaySince;
    }

    var awaySec = Math.max(0, (nowMs - st.awaySinceMs) / 1000.0);
    if (cfg.idleResetSec > 0 && awaySec >= cfg.idleResetSec) {
      if (st.microElapsedSec > 0) idleReset = true;
      st.microElapsedSec = 0;
    }
    if (cfg.longResetSec > 0 && awaySec >= cfg.longResetSec) {
      st.longElapsedSec = 0;
    }

    // If only a sleep gap was observed and device is now awake/active, clear away marker cleanly.
    if (!isAway) {
      st.awaySinceMs = 0;
    }

    return {
      state: st,
      idleReset: idleReset,
      didWork: false,
      preIdleRefundedSec: preIdleRefundedSec,
      triggeredBreak: null,
      finishedBreak: finishedBreak,
      breakRemainingSec: 0,
      deferredByPrayer: false,
      next: computeNextInfo(st, cfg)
    };
  }

  // User just returned from an away period: apply final wall-clock reset check before resuming.
  if (st.awaySinceMs > 0) {
    var totalAwaySec = Math.max(0, (nowMs - st.awaySinceMs) / 1000.0);
    if (cfg.idleResetSec > 0 && totalAwaySec >= cfg.idleResetSec) {
      if (st.microElapsedSec > 0) idleReset = true;
      st.microElapsedSec = 0;
    }
    if (cfg.longResetSec > 0 && totalAwaySec >= cfg.longResetSec) {
      st.longElapsedSec = 0;
    }
    st.awaySinceMs = 0;
    return {
      state: st,
      idleReset: idleReset,
      didWork: false,
      preIdleRefundedSec: 0,
      triggeredBreak: null,
      finishedBreak: finishedBreak,
      breakRemainingSec: 0,
      deferredByPrayer: false,
      next: computeNextInfo(st, cfg)
    };
  }

  var isManuallyPaused = st.pausedUntilMs > nowMs;
  if (!cfg.enabled || isManuallyPaused || ctx.prayerLockActive) {
    return {
      state: st,
      idleReset: idleReset,
      didWork: false,
      preIdleRefundedSec: 0,
      triggeredBreak: null,
      finishedBreak: finishedBreak,
      breakRemainingSec: 0,
      deferredByPrayer: false,
      next: computeNextInfo(st, cfg)
    };
  }

  var workStep = Math.min(delta, 15);
  st.microElapsedSec += workStep;
  st.longElapsedSec += workStep;

  var nearPrayerSec = cfg.deferNearPrayer ? Number(ctx.nearestPrayerSec !== undefined ? ctx.nearestPrayerSec : -1) : -1;
  var deferredByPrayer = nearPrayerSec >= 0 && nearPrayerSec <= 600;

  if (!deferredByPrayer) {
    if (st.longElapsedSec >= cfg.longIntervalSec) {
      st = startBreakState(st, "long", nowMs, cfg, false);
      triggeredBreak = "long";
    } else if (st.microElapsedSec >= cfg.microIntervalSec) {
      var longLeftSec = cfg.longIntervalSec - st.longElapsedSec;
      // Avoid running a micro-break if long-break is less than 2 minutes away.
      if (longLeftSec > 120) {
        st = startBreakState(st, "micro", nowMs, cfg, false);
        triggeredBreak = "micro";
      } else {
        st.microElapsedSec = cfg.microIntervalSec - 1;
      }
    }
  } else {
    // Hold timers just shy of threshold until after adzan window passes
    if (st.microElapsedSec >= cfg.microIntervalSec) st.microElapsedSec = cfg.microIntervalSec - 1;
    if (st.longElapsedSec >= cfg.longIntervalSec) st.longElapsedSec = cfg.longIntervalSec - 1;
  }

  var activeRem = st.activeBreak ? Math.max(0, Math.ceil((st.activeBreak.endsAtMs - nowMs) / 1000)) : 0;

  return {
    state: st,
    idleReset: idleReset,
    didWork: true,
    preIdleRefundedSec: 0,
    triggeredBreak: triggeredBreak,
    finishedBreak: finishedBreak,
    breakRemainingSec: activeRem,
    deferredByPrayer: deferredByPrayer,
    next: computeNextInfo(st, cfg)
  };
}

function reconcilePersistedState(savedObj, nowMs, opts) {
  var cfg = normalizeConfig(opts);
  if (!savedObj || typeof savedObj !== "object") {
    return {
      state: { microElapsedSec: 0, longElapsedSec: 0, activeBreak: null, pausedUntilMs: 0, awaySinceMs: 0 },
      breakRemainingSec: 0,
      next: computeNextInfo({ microElapsedSec: 0, longElapsedSec: 0 }, cfg)
    };
  }
  var savedAt = Number(savedObj.savedAtMs || 0);
  var base = {
    microElapsedSec: Math.max(0, Math.min(cfg.microIntervalSec + 60, Number(savedObj.microElapsedSec) || 0)),
    longElapsedSec: Math.max(0, Math.min(cfg.longIntervalSec + 60, Number(savedObj.longElapsedSec) || 0)),
    activeBreak: (savedObj.activeBreak && typeof savedObj.activeBreak === "object" && Number(savedObj.activeBreak.endsAtMs) > 0)
      ? savedObj.activeBreak
      : null,
    pausedUntilMs: Math.max(0, Number(savedObj.pausedUntilMs) || 0),
    awaySinceMs: Math.max(0, Number(savedObj.awaySinceMs) || 0)
  };
  if (!(savedAt > 0) || nowMs < savedAt) {
    base.activeBreak = null;
    base.awaySinceMs = 0;
    return {
      state: base,
      breakRemainingSec: 0,
      next: computeNextInfo(base, cfg)
    };
  }
  var gapSec = Math.max(0, (nowMs - savedAt) / 1000.0);
  if (gapSec < 15 && !base.activeBreak) {
    base.awaySinceMs = 0;
    return {
      state: base,
      breakRemainingSec: 0,
      next: computeNextInfo(base, cfg)
    };
  }
  var res = stepState(base, nowMs, gapSec, {
    awaySinceMs: base.awaySinceMs > 0 ? base.awaySinceMs : savedAt
  }, opts);
  res.state.awaySinceMs = 0;
  return res;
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
