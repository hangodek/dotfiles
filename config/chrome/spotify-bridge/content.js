(() => {
  const BRIDGE_VERSION = "1.8.2";
  const EXT_OWNER = `${(typeof chrome !== "undefined" && chrome.runtime && chrome.runtime.id) || "local"}:${BRIDGE_VERSION}`;
  if (window.__hanSpotifyBridgeOwner === EXT_OWNER) return;
  window.__hanSpotifyBridgeOwner = EXT_OWNER;
  window.__hanSpotifyBridgeVersion = BRIDGE_VERSION;
  if (typeof window.__hanSpotifyBridgeCleanup === "function") {
    try {
      window.__hanSpotifyBridgeCleanup();
    } catch (_err) {}
  }

  const MAX_TEXT = 180;
  let lastDigest = "";
  let pushTimer = null;
  let keepaliveTimer = null;
  let footerObserver = null;
  let observedFooter = null;
  const apiTrackCache = new Map();
  const apiTitleCache = new Map();
  const contextTracksCache = new Map();
  const apiOpsLog = [];

  const IGNORED_API_OPS = new Set([
    "recentSearches",
    "searchSuggestions",
    "decorateContextTracks",
    "fetchEntitiesForRecentlyPlayed",
  ]);

  function mergeTrackLists(prevList, nextList) {
    const out = Array.isArray(prevList) ? prevList.slice() : [];
    const seen = new Set(out.map((t) => t.href || t.uri || `${t.title}:${t.artist}`));
    for (const item of nextList) {
      const k = item.href || item.uri || `${item.title}:${item.artist}`;
      if (!seen.has(k)) {
        seen.add(k);
        out.push({ ...item, index: out.length });
      }
    }
    return out;
  }

  function onApiData(ev) {
    const d = ev && ev.detail;
    if (!d || !Array.isArray(d.tracks) || d.tracks.length === 0) return;
    const rawOp = clean(d.op || "", 120);
    const opName = rawOp.split("[")[0];
    if (opName && IGNORED_API_OPS.has(opName)) return;
    const p = clean(d.path || "", 160);
    if (!p) return;
    if (d.op) {
      apiOpsLog.push(`${clean(d.op, 160)}:${p}:${d.tracks.length}`);
      if (apiOpsLog.length > 20) apiOpsLog.shift();
    }
    const offset = Number(d.offset || 0) || 0;
    const existing = apiTrackCache.get(p);
    if (offset > 0 && Array.isArray(existing) && existing.length > 0) {
      apiTrackCache.set(p, mergeTrackLists(existing, d.tracks));
    } else if (!existing || d.tracks.length >= existing.length || d.tracks.length > 4) {
      apiTrackCache.set(p, d.tracks);
      if (apiTrackCache.size > 20) {
        const firstKey = apiTrackCache.keys().next().value;
        if (firstKey) apiTrackCache.delete(firstKey);
      }
    }
    if (d.title) apiTitleCache.set(p, clean(d.title, 100));
  }

  window.addEventListener("han_spotify_api_data", onApiData);

  function clean(s, limit = MAX_TEXT) {
    return String(s || "")
      .replace(/[\r\n\t]+/g, " ")
      .replace(/\s+/g, " ")
      .trim()
      .slice(0, limit);
  }

  function safeHref(el) {
    if (!el) return "";
    let href = el.getAttribute ? el.getAttribute("href") || "" : "";
    if (!href) return "";
    if (href.startsWith("https://open.spotify.com/")) {
      href = href.slice("https://open.spotify.com".length);
    }
    if (!href.startsWith("/")) return "";
    return href.split("?")[0].slice(0, 160);
  }

  function getFooter() {
    const explicit =
      document.querySelector('[data-testid="now-playing-bar"]') ||
      document.querySelector('[data-testid="player-controls"]')?.closest('footer, [role="contentinfo"], aside, div');
    if (explicit && !explicit.closest("main")) return explicit;

    const playCtrl = document.querySelector('[data-testid="control-button-playpause"]');
    if (playCtrl) {
      return playCtrl.closest('footer, [role="contentinfo"], div[data-testid]') || playCtrl.parentElement?.parentElement;
    }

    const candidates = Array.from(document.querySelectorAll('footer, [role="contentinfo"]'));
    return candidates.find((el) => !el.closest("main")) || null;
  }

  function clickElement(el) {
    if (!el) return false;
    el.dispatchEvent(new MouseEvent("pointerdown", { bubbles: true, cancelable: true }));
    el.dispatchEvent(new MouseEvent("mousedown", { bubbles: true, cancelable: true }));
    el.click();
    el.dispatchEvent(new MouseEvent("mouseup", { bubbles: true, cancelable: true }));
    return true;
  }

  function findShuffleButton(footer) {
    if (!footer) return null;
    return (
      footer.querySelector('button[data-testid="control-button-shuffle"]') ||
      Array.from(footer.querySelectorAll("button")).find((b) => {
        const label = (b.getAttribute("aria-label") || "").toLowerCase();
        return label.includes("shuffle") || label.includes("acak");
      }) ||
      null
    );
  }

  function findLikeButton(footer) {
    if (!footer) return null;
    const nowPlaying = footer.querySelector('[data-testid="now-playing-widget"]') || footer;
    const explicit = nowPlaying.querySelector('button[data-testid="add-button"]');
    if (explicit) return explicit;
    const ariaBtn = Array.from(nowPlaying.querySelectorAll("button")).find((b) => {
      const label = (b.getAttribute("aria-label") || "").toLowerCase();
      return (
        label.includes("liked songs") ||
        label.includes("add to library") ||
        label.includes("remove from") ||
        label.includes("lagu disukai") ||
        label.includes("add to playlist")
      );
    });
    if (ariaBtn) return ariaBtn;
    const buttons = nowPlaying.querySelectorAll("button[aria-checked]");
    for (const btn of buttons) {
      const tid = btn.getAttribute("data-testid") || "";
      if (tid.includes("shuffle") || tid.includes("repeat")) continue;
      return btn;
    }
    return null;
  }

  function getProgressBar(footer) {
    const scope = footer || getFooter() || document;
    return (
      scope.querySelector('[data-testid="playback-progressbar"]') ||
      scope.querySelector('[data-testid="progress-bar"]') ||
      null
    );
  }

  function parseRepeatState(repeatBtn) {
    if (!repeatBtn) return { state: "off", available: false };
    const checked = (repeatBtn.getAttribute("aria-checked") || "").toLowerCase();
    const label = (repeatBtn.getAttribute("aria-label") || "").toLowerCase();
    if (checked === "mixed" || label.includes("repeat one") || label.includes("ulangi satu")) {
      return { state: "track", available: true };
    }
    if (checked === "true") {
      return { state: "context", available: true };
    }
    return { state: "off", available: true };
  }

  function detectPlaying(playBtn) {
    if (navigator.mediaSession && navigator.mediaSession.playbackState === "playing") {
      return true;
    }
    if (!playBtn) return false;
    const label = (playBtn.getAttribute("aria-label") || "").toLowerCase();
    if (label.includes("pause") || label.includes("jeda")) return true;
    if (label.includes("play") || label.includes("putar")) return false;
    return false;
  }

  function extractTimePair(footer) {
    if (!footer) return { positionText: "", durationText: "" };
    const posEl = footer.querySelector('[data-testid="playback-position"]');
    const durEl = footer.querySelector('[data-testid="playback-duration"]');
    return {
      positionText: clean(posEl ? posEl.textContent : "", 16),
      durationText: clean(durEl ? durEl.textContent : "", 16),
    };
  }

  function extractPlaybackState() {
    const footer = getFooter();
    const playBtn = footer?.querySelector('button[data-testid="control-button-playpause"]') || null;
    const nextBtn = footer?.querySelector('button[data-testid="control-button-skip-forward"]') || null;
    const prevBtn = footer?.querySelector('button[data-testid="control-button-skip-back"]') || null;
    const shuffleBtn = findShuffleButton(footer);
    const repeatBtn = footer?.querySelector('button[data-testid="control-button-repeat"]') || null;
    const likeBtn = findLikeButton(footer);
    const queueBtn = footer?.querySelector('button[data-testid="control-button-queue"]') || null;
    const progressBar = getProgressBar(footer);

    const titleEl = footer?.querySelector(
      '[data-testid="context-item-info-title"] a, [data-testid="context-item-link"]'
    );
    let artistEls = footer?.querySelectorAll(
      '[data-testid="context-item-info-subtitles"] a, [data-testid="context-item-info-artist"], [data-testid="context-item-info-subtitles"] span'
    );
    if (!artistEls || artistEls.length === 0) {
      artistEls = footer?.querySelectorAll('a[href*="/artist/"]');
    }
    const artistNames = [];
    if (artistEls) {
      for (const a of artistEls) {
        if (a.querySelector("a")) continue;
        const txt = clean(a.textContent, 80);
        if (txt && txt !== "," && !artistNames.includes(txt)) artistNames.push(txt);
      }
    }
    if (artistNames.length === 0 && document.title.includes("\u2022")) {
      const parts = document.title.split("\u2022");
      if (parts.length >= 2) {
        const fromDoc = clean(parts.slice(1).join("\u2022"), 100);
        if (fromDoc && !fromDoc.toLowerCase().includes("spotify")) artistNames.push(fromDoc);
      }
    }
    const artEl = footer?.querySelector(
      '[data-testid="now-playing-widget"] img, [data-testid="cover-art-image"]'
    );
    const repeatInfo = parseRepeatState(repeatBtn);
    const loginBtn = document.querySelector('[data-testid="login-button"]');
    const times = extractTimePair(footer);
    const likeLabel = (likeBtn?.getAttribute("aria-label") || "").toLowerCase();
    const likedState = likeBtn
      ? likeBtn.getAttribute("aria-checked") === "true" ||
        likeLabel.includes("add to playlist") ||
        likeLabel.includes("remove from") ||
        likeLabel.includes("hapus dari")
      : false;

    return {
      connected: true,
      tabOpen: true,
      loggedIn: !loginBtn && !!(playBtn || document.querySelector('[data-testid="user-widget-link"]')),
      url: clean(location.pathname, 160),
      isPlaying: detectPlaying(playBtn),
      trackTitle: clean(titleEl ? titleEl.textContent : ""),
      trackArtist: clean(artistNames.join(", ")),
      trackHref: safeHref(titleEl),
      trackArtUrl: clean(artEl ? artEl.getAttribute("src") || "" : "", 400),
      positionText: times.positionText,
      durationText: times.durationText,
      liked: likedState,
      shuffle: shuffleBtn ? shuffleBtn.getAttribute("aria-checked") === "true" : false,
      repeat: repeatInfo.state,
      capabilities: {
        playPause: !!playBtn,
        next: !!nextBtn,
        previous: !!prevBtn,
        shuffle: !!shuffleBtn && !shuffleBtn.disabled,
        repeat: repeatInfo.available && !repeatBtn.disabled,
        like: !!likeBtn && !likeBtn.disabled,
        seek: !!progressBar,
        queue: !!queueBtn,
        searchInput: !!findSearchInput(),
      },
    };
  }

  function sidebarContainer() {
    return (
      document.querySelector("#Desktop_LeftSidebar_Id") ||
      document.querySelector('[data-testid="left-sidebar"]') ||
      document.querySelector('nav[aria-label]') ||
      document.querySelector("nav")
    );
  }

  function guessKindFromHrefOrSubtitle(href, subtitle) {
    if (href.startsWith("/collection/tracks")) return "liked";
    if (href.startsWith("/playlist/")) return "playlist";
    if (href.startsWith("/album/")) return "album";
    if (href.startsWith("/artist/")) return "artist";
    if (href.startsWith("/show/") || href.startsWith("/episode/")) return "podcast";
    const low = (subtitle || "").toLowerCase();
    if (low.includes("artist") || low.includes("artis")) return "artist";
    if (low.includes("album")) return "album";
    return "playlist";
  }

  function extractLibrary() {
    const likedEntry = {
      id: "/collection/tracks",
      href: "/collection/tracks",
      rowIndex: -1,
      title: "Liked Songs",
      subtitle: "",
      kind: "liked",
      art: "https://misc.scdn.co/liked-songs/liked-songs-640.jpg",
    };

    const sidebar = sidebarContainer();
    const playlists = [];
    const seen = new Set(["/collection/tracks"]);
    let foundLikedInDom = null;

    if (sidebar) {
      const rows = sidebar.querySelectorAll('[role="row"], [role="listitem"], li');
      rows.forEach((row, idx) => {
        if (playlists.length >= 35) return;
        const anchor = row.querySelector('a[href*="/collection/tracks"], a[href*="/playlist/"]');
        const href = safeHref(anchor);
        const titleNode =
          row.querySelector('[id*="listrow-title"], [data-testid="entityTitle"] p, p[dir="auto"], span[dir="auto"]') ||
          anchor;
        let title = clean(titleNode ? titleNode.textContent : "", 90);
        if (!title && anchor) title = clean(anchor.getAttribute("aria-label") || "", 90);
        if (!title) {
          title = clean(row.getAttribute("aria-label") || row.querySelector("[aria-label]")?.getAttribute("aria-label") || "", 90);
        }
        if (!title) return;

        const subNode = row.querySelector('[id*="listrow-subtitle"], p:nth-of-type(2)');
        let subtitle = clean(subNode ? subNode.textContent : "", 90);
        if (subtitle === title) subtitle = "";

        const lowTitle = title.toLowerCase();
        const lowSub = subtitle.toLowerCase();
        const isLiked = href === "/collection/tracks" || lowTitle === "liked songs" || lowTitle === "lagu yang disukai";
        if (isLiked) {
          const img = row.querySelector("img");
          foundLikedInDom = {
            id: "/collection/tracks",
            href: "/collection/tracks",
            rowIndex: idx,
            title,
            subtitle,
            kind: "liked",
            art: clean(img ? img.getAttribute("src") || "" : "", 400) || likedEntry.art,
          };
          return;
        }

        const isPlaylist =
          href.startsWith("/playlist/") ||
          lowSub.includes("playlist") ||
          lowSub.includes("daftar putar");
        if (!isPlaylist) return;

        const key = href || `pl:${lowTitle}:${lowSub}`;
        if (seen.has(key)) return;
        seen.add(key);

        const img = row.querySelector("img");
        playlists.push({
          id: key,
          href,
          rowIndex: idx,
          title,
          subtitle,
          kind: "playlist",
          art: clean(img ? img.getAttribute("src") || "" : "", 400),
        });
      });

      if (playlists.length === 0) {
        const links = sidebar.querySelectorAll('a[href*="/playlist/"]');
        links.forEach((a, idx) => {
          if (playlists.length >= 35) return;
          const href = safeHref(a);
          if (!href || seen.has(href)) return;
          const title = clean(a.textContent || a.getAttribute("aria-label") || "", 90);
          if (!title) return;
          seen.add(href);
          const container = a.closest('li, [role="row"], div');
          const img = container ? container.querySelector("img") : null;
          playlists.push({
            id: href,
            href,
            rowIndex: idx,
            title,
            subtitle: "",
            kind: "playlist",
            art: clean(img ? img.getAttribute("src") || "" : "", 400),
          });
        });
      }
    }

    return [foundLikedInDom || likedEntry, ...playlists];
  }

  async function extractLibraryAsync() {
    const direct = await callMainCmd(
      null,
      "han_spotify_direct_library",
      "han_spotify_direct_library_result",
      null,
      1500
    );
    const domItems = extractLibrary();
    if (direct && direct.ok && Array.isArray(direct.items) && direct.items.length > 0) {
      if (direct.items.length > 1 || domItems.length <= 1) {
        return { items: direct.items, fromApi: direct.fromApi === true };
      }
      return { items: domItems, fromApi: direct.fromApi === true };
    }
    return { items: domItems, fromApi: false };
  }

  function parseRowElement(row, fallbackIdx) {
    const trackLink = row.querySelector(
      '[data-testid="internal-track-link"], a[href*="/track/"], a[href*="/episode/"]'
    );
    const titleNode =
      row.querySelector('[data-testid="internal-track-link"] div') ||
      (trackLink ? trackLink.querySelector("div, span") || trackLink : null) ||
      row.querySelector('[aria-colindex="2"] div[dir="auto"], [aria-colindex="2"] span[dir="auto"]');
    const title = clean(titleNode ? titleNode.textContent : "", 110);
    if (!title) return null;

    const artistNodes = row.querySelectorAll('a[href*="/artist/"], a[href*="/show/"]');
    const artists = [];
    artistNodes.forEach((a) => {
      const name = clean(a.textContent, 60);
      if (name && !artists.includes(name)) artists.push(name);
    });
    if (artists.length === 0) {
      const sub = row.querySelector('[aria-colindex="2"] span, span a');
      if (sub) {
        const s = clean(sub.textContent, 80);
        if (s && s !== title) artists.push(s);
      }
    }

    let duration = "";
    const timeMatch = clean(row.textContent, 500).match(/\b(\d{1,2}:\d{2})\b(?:\s|$)/g);
    if (timeMatch && timeMatch.length > 0) {
      duration = clean(timeMatch[timeMatch.length - 1], 10);
    }

    const img = Array.from(row.querySelectorAll("img")).find((el) => {
      const src = el.getAttribute("src") || "";
      return src && !src.includes("equaliser") && !src.endsWith(".svg");
    });
    const href = safeHref(trackLink);
    const rowPlayBtn = row.querySelector("button[aria-label]");
    const playLabel = clean(rowPlayBtn ? rowPlayBtn.getAttribute("aria-label") || "" : "", 60).toLowerCase();
    const rowPlaying = playLabel.includes("pause") || playLabel.includes("jeda");
    const ariaRowEl = row.hasAttribute("aria-rowindex") ? row : row.closest("[aria-rowindex]");
    const ariaRowRaw = parseInt(ariaRowEl ? ariaRowEl.getAttribute("aria-rowindex") || "-1" : "-1", 10);
    const ariaRowIndex = Number.isFinite(ariaRowRaw) && ariaRowRaw > 0 ? ariaRowRaw : -1;

    return {
      index: fallbackIdx,
      ariaRowIndex,
      title,
      artist: clean(artists.join(", "), 100),
      duration,
      href,
      art: clean(img ? img.getAttribute("src") || "" : "", 400),
      isPlaying: rowPlaying,
    };
  }

  function collectVisibleRows(container) {
    if (!container) return [];
    const seen = new Set();
    const out = [];
    for (const r of container.querySelectorAll('[data-testid="tracklist-row"]')) {
      seen.add(r);
      out.push(r);
    }
    for (const r of container.querySelectorAll('[role="row"]')) {
      if (seen.has(r)) continue;
      if (r.querySelector('[role="columnheader"], [data-testid="tracklist-row"]')) continue;
      seen.add(r);
      out.push(r);
    }
    return out;
  }

  function findScrollContainer(anchorEl) {
    const start = anchorEl || document.querySelector("main [data-testid='track-list'], main [role='grid'], main");
    let el = start;
    while (el && el !== document.documentElement) {
      const style = window.getComputedStyle(el);
      if (
        el.scrollHeight > el.clientHeight + 24 &&
        (style.overflowY === "auto" || style.overflowY === "scroll" || el.hasAttribute("data-overlayscrollbars-viewport"))
      ) {
        return el;
      }
      el = el.parentElement;
    }
    const main = document.querySelector("main");
    return (
      Array.from(document.querySelectorAll("[data-overlayscrollbars-viewport]")).find(
        (vp) => vp.scrollHeight > vp.clientHeight + 24 && (!main || vp.contains(main) || main.contains(vp))
      ) || null
    );
  }

  function sleepMs(ms) {
    return new Promise((resolve) => setTimeout(resolve, ms));
  }

  function setRafPump(active) {
    try {
      window.dispatchEvent(new CustomEvent(active ? "han_spotify_raf_pump_on" : "han_spotify_raf_pump_off"));
    } catch (_e) {}
  }

  function visibleRowSignature(container) {
    const rows = collectVisibleRows(container);
    if (rows.length === 0) return "";
    const first = rows[0];
    const last = rows[rows.length - 1];
    const a1 = (first.hasAttribute("aria-rowindex") ? first : first.closest("[aria-rowindex]"))?.getAttribute("aria-rowindex") || "";
    const a2 = (last.hasAttribute("aria-rowindex") ? last : last.closest("[aria-rowindex]"))?.getAttribute("aria-rowindex") || "";
    const t1 = clean(first.textContent, 36);
    const t2 = clean(last.textContent, 36);
    return `${rows.length}:${a1}:${a2}:${t1}:${t2}`;
  }

  async function waitForVisibleRowsAdvance(container, prevSig, timeoutMs = 420) {
    const start = performance.now();
    while (performance.now() - start < timeoutMs) {
      await sleepMs(55);
      if (visibleRowSignature(container) !== prevSig) {
        await sleepMs(45);
        return true;
      }
    }
    return false;
  }

  async function extractTracksWithVirtualScroll(container, limit = 250) {
    if (!container) return [];
    const collected = new Map();
    const gridEl = container.querySelector('[role="grid"][aria-rowcount]');
    const totalRowsAttr = parseInt(gridEl?.getAttribute("aria-rowcount") || "0", 10);
    const targetCount = totalRowsAttr > 1 ? Math.min(limit, totalRowsAttr - 1) : limit;

    function harvest() {
      const rows = collectVisibleRows(container);
      rows.forEach((row, i) => {
        const parsed = parseRowElement(row, i);
        if (!parsed) return;
        const key =
          parsed.ariaRowIndex > 0
            ? `r:${parsed.ariaRowIndex}`
            : parsed.href || `t:${parsed.title.toLowerCase()}:${parsed.artist.toLowerCase()}`;
        if (!collected.has(key)) {
          collected.set(key, parsed);
        }
      });
    }

    harvest();
    const scroller = findScrollContainer(container.querySelector('[data-testid="track-list"], [data-testid="tracklist-row"]'));
    if (scroller && scroller.scrollHeight > scroller.clientHeight + 20) {
      const origTop = scroller.scrollTop;
      const step = Math.max(200, Math.floor(scroller.clientHeight * 0.65));
      const maxTop = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
      const maxSteps = Math.max(45, Math.ceil(scroller.scrollHeight / step) + 8);
      let pos = 0;
      setRafPump(true);
      try {
        if (Math.round(origTop) > 20) {
          const topSig = visibleRowSignature(container);
          scroller.scrollTop = 0;
          scroller.dispatchEvent(new Event("scroll", { bubbles: true }));
          await waitForVisibleRowsAdvance(container, topSig, 450);
          harvest();
        }

        let unchangedSteps = 0;
        for (let s = 0; s < maxSteps && collected.size < targetCount; s++) {
          const prevCount = collected.size;
          const prevSig = visibleRowSignature(container);
          const nextPos = Math.min(maxTop, pos + step);
          if (nextPos === pos && pos >= maxTop) break;
          pos = nextPos;
          scroller.scrollTop = pos;
          scroller.dispatchEvent(new Event("scroll", { bubbles: true }));
          scroller.dispatchEvent(new WheelEvent("wheel", { deltaY: step, bubbles: true }));
          const changed = await waitForVisibleRowsAdvance(container, prevSig, 450);
          harvest();
          if (collected.size === prevCount && !changed) {
            unchangedSteps += 1;
            if (unchangedSteps >= 5) break;
          } else {
            unchangedSteps = 0;
          }
          if (pos >= maxTop) break;
        }
      } finally {
        scroller.scrollTop = origTop;
        scroller.dispatchEvent(new Event("scroll", { bubbles: true }));
        setRafPump(false);
      }
    }

    const tracks = Array.from(collected.values()).slice(0, limit);
    tracks.sort((a, b) => {
      if (a.ariaRowIndex > 0 && b.ariaRowIndex > 0) return a.ariaRowIndex - b.ariaRowIndex;
      return a.index - b.index;
    });
    tracks.forEach((t, idx) => {
      t.index = idx;
    });

    if (tracks.length === 0) {
      const links = Array.from(container.querySelectorAll('a[href*="/track/"], a[href*="/episode/"]'));
      const seenHref = new Set();
      for (let i = 0; i < links.length && tracks.length < limit; i++) {
        const a = links[i];
        const href = safeHref(a);
        if (!href || seenHref.has(href)) continue;
        const title = clean(a.textContent, 110);
        if (!title) continue;
        seenHref.add(href);
        const card = a.closest('[role="row"], [data-testid], div') || a.parentElement;
        const artistLinks = card ? card.querySelectorAll('a[href*="/artist/"], a[href*="/show/"]') : [];
        const artists = [];
        artistLinks.forEach((al) => {
          const n = clean(al.textContent, 60);
          if (n && !artists.includes(n)) artists.push(n);
        });
        const img = card ? card.querySelector("img") : null;
        tracks.push({
          index: tracks.length,
          ariaRowIndex: -1,
          title,
          artist: clean(artists.join(", "), 100),
          duration: "",
          href,
          art: clean(img ? img.getAttribute("src") || "" : "", 400),
          isPlaying: false,
        });
      }
    }
    return tracks;
  }

  function extractTracksFromContainer(container, limit = 40) {
    if (!container) return [];
    const rows = collectVisibleRows(container);
    const tracks = [];
    for (let i = 0; i < rows.length && tracks.length < limit; i++) {
      const parsed = parseRowElement(rows[i], i);
      if (parsed) tracks.push(parsed);
    }
    return tracks;
  }

  function extractCollectionsFromMain(limit = 10) {
    const main = document.querySelector("main") || document.body;
    const links = main.querySelectorAll(
      'a[href^="/playlist/"], a[href^="/album/"], a[href^="/artist/"], a[href^="/collection/tracks"]'
    );
    const list = [];
    const seen = new Set();
    for (const a of links) {
      if (list.length >= limit) break;
      const href = safeHref(a);
      if (!href || seen.has(href)) continue;
      // Skip tiny inline album links inside tracklist rows; prefer cards / headers.
      if (a.closest('[data-testid="tracklist-row"]')) continue;
      const card = a.closest('[data-testid="herocard"], [role="group"], section > div > div, div[draggable]') || a.parentElement;
      const title = clean(a.textContent || a.getAttribute("aria-label") || "", 90);
      if (!title) continue;
      seen.add(href);
      const img = card ? card.querySelector("img") : null;
      list.push({
        id: href,
        href,
        title,
        subtitle: "",
        kind: guessKindFromHrefOrSubtitle(href, ""),
        art: clean(img ? img.getAttribute("src") || "" : "", 400),
      });
    }
    return list;
  }

  function findSearchInput() {
    return (
      document.querySelector('input[data-testid="search-input"]') ||
      document.querySelector('header input[type="search"], nav input[type="search"]') ||
      document.querySelector('input[placeholder*="Search" i], input[placeholder*="Cari" i]')
    );
  }

  function hrefToTrackUri(href) {
    if (!href || typeof href !== "string") return "";
    const cleanPath = href.split("?")[0];
    if (cleanPath.startsWith("/track/")) {
      const id = cleanPath.slice("/track/".length).split("/")[0];
      return id ? `spotify:track:${id}` : "";
    }
    if (cleanPath.startsWith("/episode/")) {
      const id = cleanPath.slice("/episode/".length).split("/")[0];
      return id ? `spotify:episode:${id}` : "";
    }
    return "";
  }

  function callMainCmd(reqDataKey, reqEvent, resEvent, payloadObj, timeoutMs = 1200) {
    return new Promise((resolve) => {
      const reqId = reqDataKey ? `${Date.now()}_${Math.random().toString(36).slice(2, 8)}` : "";
      let settled = false;
      const done = (val) => {
        if (settled) return;
        settled = true;
        window.removeEventListener(resEvent, onRes);
        resolve(val);
      };
      const onRes = (ev) => {
        try {
          const parsed = typeof ev?.detail === "string" ? JSON.parse(ev.detail) : ev?.detail;
          if (reqId && parsed && parsed._reqId && parsed._reqId !== reqId) return;
          done(parsed || { ok: false, error: "empty_res" });
        } catch (_e) {
          done({ ok: false, error: "bad_json" });
        }
      };
      window.addEventListener(resEvent, onRes);
      setTimeout(() => done({ ok: false, error: "main_cmd_timeout" }), timeoutMs);
      try {
        if (reqDataKey) {
          const body = typeof payloadObj === "object" && payloadObj !== null ? { ...payloadObj, _reqId: reqId } : payloadObj;
          document.documentElement.dataset[reqDataKey] =
            typeof body === "string" ? body : JSON.stringify(body || {});
        }
        window.dispatchEvent(new CustomEvent(reqEvent));
      } catch (_e) {
        done({ ok: false, error: "dispatch_error" });
      }
    });
  }

  function directNav(href) {
    try {
      document.documentElement.dataset.hanNavReq = String(href || "");
      window.dispatchEvent(new CustomEvent("han_spotify_direct_nav"));
      return true;
    } catch (_e) {
      return false;
    }
  }

  async function directPlay(req) {
    const res = await callMainCmd("hanPlayReq", "han_spotify_direct_play", "han_spotify_direct_play_result", req, 1400);
    return res && res.ok && res.played ? res : null;
  }

  function waitForDomSettle({ checkReady, immediateIf, timeoutMs = 2400, settleMs = 180, fastSettleMs = 55 }) {
    return new Promise((resolve) => {
      let finished = false;
      let settleTimer = null;

      const done = () => {
        if (finished) return;
        finished = true;
        observer.disconnect();
        window.removeEventListener("han_spotify_api_data", evaluate);
        if (settleTimer) clearTimeout(settleTimer);
        resolve();
      };

      const evaluate = () => {
        if (finished) return;
        if (immediateIf && immediateIf()) {
          if (settleTimer) clearTimeout(settleTimer);
          settleTimer = setTimeout(done, fastSettleMs);
          return;
        }
        if (!checkReady || checkReady()) {
          if (settleTimer) clearTimeout(settleTimer);
          settleTimer = setTimeout(done, settleMs);
        }
      };

      const observer = new MutationObserver(evaluate);
      const rootTarget = document.querySelector("main") || document.body;
      observer.observe(rootTarget, { childList: true, subtree: true });
      window.addEventListener("han_spotify_api_data", evaluate);

      setTimeout(done, timeoutMs);
      evaluate();
    });
  }

  function findSidebarMatch({ href, title, rowIndex }) {
    const sidebar = sidebarContainer();
    if (!sidebar) return null;
    if (href) {
      const byHref = sidebar.querySelector(`a[href="${CSS.escape(href)}"]`);
      if (byHref) return byHref;
    }
    const rows = Array.from(sidebar.querySelectorAll('[role="row"], [role="listitem"], li'));
    if (typeof rowIndex === "number" && rows[rowIndex]) {
      const rTitle = clean(rows[rowIndex].textContent, 160).toLowerCase();
      if (!title || rTitle.includes(title.toLowerCase())) return rows[rowIndex];
    }
    if (title) {
      const target = title.toLowerCase();
      for (const r of rows) {
        const titleNode = r.querySelector('[id*="listrow-title"], [data-testid="entityTitle"] p, p[dir="auto"], span[dir="auto"], a');
        const txt = clean(titleNode ? titleNode.textContent : "", 90).toLowerCase();
        if (txt === target) return r;
      }
    }
    return null;
  }

  function navigateInsideSpa(href, title, rowIndex) {
    // Prefer clicking an existing DOM link/row so React Router transitions smoothly.
    if (href) {
      const inMain = document.querySelector(`main a[href="${CSS.escape(href)}"]`);
      if (inMain) {
        clickElement(inMain);
        return true;
      }
    }
    const sidebarTarget = findSidebarMatch({ href, title, rowIndex });
    if (sidebarTarget) {
      const innerBtn = sidebarTarget.querySelector('[role="button"], button, a') || sidebarTarget;
      clickElement(innerBtn);
      return true;
    }
    if (href && href.startsWith("/")) {
      return directNav(href);
    }
    return false;
  }

  async function openContext(params) {
    const href = clean(params.href || "", 160);
    const title = clean(params.title || "", 90);
    const rowIndex = typeof params.rowIndex === "number" ? params.rowIndex : -1;
    const forceRefresh = params && params.forceRefresh === true;
    const fastInitial = params && params.fastInitial === true;

    if (href && !forceRefresh) {
      const mem = contextTracksCache.get(href);
      if (mem && !mem.partial && Date.now() - mem.ts < 60000 && mem.tracks.length > 0) {
        const playingTitle = clean(
          getFooter()?.querySelector('[data-testid="context-item-info-title"] a, [data-testid="context-item-link"]')?.textContent || "",
          110
        ).toLowerCase();
        return {
          href: mem.href,
          title: mem.title || title,
          partial: false,
          tracks: mem.tracks.map((t, i) => ({
            ...t,
            index: i,
            isPlaying: !!playingTitle && t.title.toLowerCase() === playingTitle,
          })),
        };
      }
    }

    if (href === "/collection/tracks" || href.startsWith("/playlist/")) {
      const directCtx = await callMainCmd(
        "hanCtxReq",
        "han_spotify_direct_context",
        "han_spotify_direct_context_result",
        { href, title, limit: 300 },
        5000
      );
      if (directCtx && directCtx.ok && Array.isArray(directCtx.tracks)) {
        const playingTitle = clean(
          getFooter()?.querySelector('[data-testid="context-item-info-title"] a, [data-testid="context-item-link"]')?.textContent || "",
          110
        ).toLowerCase();
        const headingDirect = clean(directCtx.title || title, 100);
        const mappedTracks = directCtx.tracks.slice(0, 300).map((t, i) => ({
          ...t,
          index: i,
          isPlaying: !!playingTitle && String(t.title || "").toLowerCase() === playingTitle,
        }));
        if (mappedTracks.length > 0) {
          contextTracksCache.set(href, {
            href,
            title: headingDirect,
            tracks: mappedTracks,
            partial: false,
            ts: Date.now(),
          });
          if (contextTracksCache.size > 16) {
            const oldest = contextTracksCache.keys().next().value;
            if (oldest) contextTracksCache.delete(oldest);
          }
        }
        if (mappedTracks.length > 0 || Number(directCtx.totalCount) === 0) {
          return {
            href,
            title: headingDirect,
            partial: false,
            tracks: mappedTracks,
          };
        }
      }
    }

    const curMain = document.querySelector("main");
    const hasInitialRows = !!(curMain && curMain.querySelector('[data-testid="tracklist-row"], [role="row"] a[href]'));
    const alreadyThere = href && location.pathname === href && hasInitialRows;
    const cachedBefore = href ? apiTrackCache.get(href) : null;
    if (!alreadyThere) {
      if (!(href && location.pathname === href)) {
        if (!navigateInsideSpa(href, title, rowIndex)) {
          return { error: "context_not_found" };
        }
      }
      await waitForDomSettle({
        checkReady: () => {
          const main = document.querySelector("main");
          if (!main) return false;
          if (href && location.pathname !== href) return false;
          const gotApi = href && apiTrackCache.has(href) && (!cachedBefore || apiTrackCache.get(href) !== cachedBefore);
          if (gotApi) return true;
          return !!(
            main.querySelector('[data-testid="tracklist-row"]') ||
            main.querySelector('[role="row"] a[href*="/track/"]') ||
            main.querySelector('a[href*="/track/"]')
          );
        },
        immediateIf: () => {
          const main = document.querySelector("main");
          if (!main || (href && location.pathname !== href)) return false;
          const hasRow = !!main.querySelector('[data-testid="tracklist-row"]');
          const gotApi = !!(href && apiTrackCache.has(href) && (!cachedBefore || apiTrackCache.get(href) !== cachedBefore));
          return hasRow || gotApi;
        },
        timeoutMs: 3600,
        settleMs: 110,
        fastSettleMs: 45,
      });
    }

    const main = document.querySelector("main") || document.body;
    const curPath = clean(location.pathname, 160);
    if (href && !href.startsWith("/track/") && curPath !== href) {
      return { error: "navigation_incomplete" };
    }
    const heading = clean(main.querySelector("h1")?.textContent || apiTitleCache.get(curPath) || title, 100);
    const gridEl = main.querySelector('[role="grid"][aria-rowcount]');
    const totalRowsAttr = parseInt(gridEl?.getAttribute("aria-rowcount") || "0", 10);
    const expectedTotal = totalRowsAttr > 1 ? Math.min(300, totalRowsAttr - 1) : 25;

    const fiberRes = await new Promise((resolve) => {
      let settled = false;
      const done = (payload) => {
        if (settled) return;
        settled = true;
        window.removeEventListener("han_spotify_fiber_tracks", onFiber);
        resolve(payload);
      };
      const onFiber = (ev) => {
        try {
          const parsed = typeof ev?.detail === "string" ? JSON.parse(ev.detail) : ev?.detail;
          done(parsed);
        } catch (_e) {
          done({ tracks: [] });
        }
      };
      window.addEventListener("han_spotify_fiber_tracks", onFiber);
      setTimeout(() => done({ tracks: [], partial: false }), 3500);
      try {
        document.documentElement.dataset.hanExtractReq = JSON.stringify({ fastInitial });
      } catch (_e) {}
      window.dispatchEvent(new CustomEvent("han_spotify_extract_fiber_tracks"));
    });
    const fiberTracks = Array.isArray(fiberRes) ? fiberRes : (Array.isArray(fiberRes?.tracks) ? fiberRes.tracks : []);
    const isPartial = !!(fiberRes && !Array.isArray(fiberRes) && fiberRes.partial === true);

    let apiTracks = apiTrackCache.get(curPath) || (href ? apiTrackCache.get(href) : null);
    let tracks = fiberTracks;
    if (Array.isArray(apiTracks) && apiTracks.length > tracks.length) {
      tracks = apiTracks;
    }
    if (!fastInitial && tracks.length < expectedTotal && tracks.length < 25) {
      const domTracks = await extractTracksWithVirtualScroll(main, 300);
      apiTracks = apiTrackCache.get(curPath) || (href ? apiTrackCache.get(href) : null);
      if (Array.isArray(apiTracks) && apiTracks.length > tracks.length) tracks = apiTracks;
      if (domTracks.length > tracks.length) tracks = domTracks;
    }
    const playingTitle = clean(
      getFooter()?.querySelector('[data-testid="context-item-info-title"] a, [data-testid="context-item-link"]')?.textContent || "",
      110
    ).toLowerCase();
    tracks = tracks.slice(0, 300).map((t, i) => ({
      ...t,
      index: i,
      isPlaying: !!playingTitle && t.title.toLowerCase() === playingTitle,
    }));
    if (curPath && tracks.length > 0 && !isPartial) {
      contextTracksCache.set(curPath, { href: curPath, title: heading, tracks, partial: false, ts: Date.now() });
      if (href && href !== curPath) {
        contextTracksCache.set(href, { href: curPath, title: heading, tracks, partial: false, ts: Date.now() });
      }
      if (contextTracksCache.size > 16) {
        const oldest = contextTracksCache.keys().next().value;
        if (oldest) contextTracksCache.delete(oldest);
      }
    }
    return {
      href: curPath,
      title: heading,
      partial: isPartial && tracks.length < expectedTotal,
      tracks,
    };
  }

  function findMainPlayButton() {
    const main = document.querySelector("main");
    if (!main) return null;
    return (
      main.querySelector('[data-testid="action-bar-row"] button[data-testid="play-button"]') ||
      main.querySelector('button[data-testid="play-button"]')
    );
  }

  async function playContext(params) {
    const p = params || {};
    const href = clean(p.href || "", 160);
    if (href) {
      const direct = await directPlay({ contextHref: href });
      if (direct) {
        setTimeout(() => pushStateNow(true), 120);
        return { started: true, direct: true };
      }
    }
    if (!(href && location.pathname === href)) {
      if (!navigateInsideSpa(href, clean(p.title || "", 90), typeof p.rowIndex === "number" ? p.rowIndex : -1)) {
        return { error: "context_not_found" };
      }
      await waitForDomSettle({
        checkReady: () => !!findMainPlayButton(),
        immediateIf: () => !!findMainPlayButton(),
        timeoutMs: 3200,
        settleMs: 80,
        fastSettleMs: 30,
      });
    }
    const playBtn = findMainPlayButton();
    if (!playBtn) return { error: "play_button_not_found" };
    const label = (playBtn.getAttribute("aria-label") || "").toLowerCase();
    if ((!label.includes("pause") && !label.includes("jeda")) || p.forceClick) {
      clickElement(playBtn);
    }
    setTimeout(() => pushStateNow(true), 140);
    return { started: true };
  }

  function matchRowInList(rows, params) {
    const scope = String((params && params.scope) || "main");
    const href = clean((params && params.href) || "", 160);
    const ariaIdx = typeof params?.ariaRowIndex === "number" ? params.ariaRowIndex : -1;
    const idx = typeof params?.index === "number" ? params.index : -1;
    const wantTitle = clean((params && params.title) || "", 110).toLowerCase();

    if (href) {
      const byHref = rows.find((r) => {
        if (!r.querySelector(`a[href*="${CSS.escape(href)}"]`)) return false;
        if (!wantTitle) return true;
        const parsed = parseRowElement(r, 0);
        return !parsed || parsed.title.toLowerCase() === wantTitle;
      });
      if (byHref) return byHref;
    }

    if (scope === "search") {
      // In search view never guess by aria-rowindex/index because top results share indices across grids.
      if (wantTitle) {
        const strictRow = rows.find((r) => {
          const parsed = parseRowElement(r, 0);
          return parsed && parsed.title.toLowerCase() === wantTitle && !!r.querySelector('a[href*="/track/"], a[href*="/episode/"]');
        });
        if (strictRow) return strictRow;
      }
      return null;
    }

    if (wantTitle) {
      const byTitle = rows.find((r) => {
        const parsed = parseRowElement(r, 0);
        return parsed && parsed.title.toLowerCase() === wantTitle;
      });
      if (byTitle) return byTitle;
    }

    if (ariaIdx > 0) {
      const byAria = rows.find((r) => {
        const rEl = r.hasAttribute("aria-rowindex") ? r : r.closest("[aria-rowindex]");
        const val = parseInt(rEl ? rEl.getAttribute("aria-rowindex") || "-1" : "-1", 10);
        if (val !== ariaIdx) return false;
        if (!wantTitle) return true;
        const parsed = parseRowElement(r, 0);
        return !parsed || parsed.title.toLowerCase() === wantTitle;
      });
      if (byAria) return byAria;
    }

    if (idx >= 0 && rows[idx]) {
      if (!wantTitle) return rows[idx];
      const parsed = parseRowElement(rows[idx], idx);
      if (parsed && parsed.title.toLowerCase() === wantTitle) return rows[idx];
    }
    return null;
  }

  function isSafePlayButton(btn) {
    if (!btn || btn.disabled) return false;
    const tid = btn.getAttribute("data-testid") || "";
    if (tid === "more-button" || tid === "add-button") return false;
    if (btn.getAttribute("aria-haspopup") === "menu") return false;
    const aria = (btn.getAttribute("aria-label") || "").toLowerCase();
    if (/(more options|opsi lainnya|add to|tambahkan|save to|remove|hapus)/i.test(aria)) return false;
    if (tid === "play-button") return true;
    return aria.includes("play") || aria.includes("putar") || !aria;
  }

  function findPlayButtonForTarget(target, scope) {
    if (!target) return null;
    for (const sel of [
      'button[data-testid="play-button"]',
      'button[aria-label*="Play" i]',
      'button[aria-label*="Putar" i]',
      '[aria-colindex="1"] button',
    ]) {
      for (const b of target.querySelectorAll(sel)) {
        if (isSafePlayButton(b)) return b;
      }
    }
    if (scope === "search" || target.getAttribute("aria-rowindex") === "1") {
      let anc = target.parentElement;
      for (let depth = 0; depth < 3 && anc && anc.tagName !== "MAIN"; depth++) {
        if (anc.querySelectorAll('[role="row"]').length > 1) break;
        for (const sel of [
          'button[data-testid="play-button"]',
          'button[aria-label*="Play" i]',
          'button[aria-label*="Putar" i]',
        ]) {
          for (const b of anc.querySelectorAll(sel)) {
            if (isSafePlayButton(b)) return b;
          }
        }
        anc = anc.parentElement;
      }
    }
    return null;
  }

  async function playRow(params) {
    const scope = String((params && params.scope) || "main");
    const href = clean((params && params.href) || "", 160);
    const trackUri = clean((params && params.trackUri) || hrefToTrackUri(href), 160);
    const trackUid = clean((params && params.uid) || "", 80);
    const contextHref = clean((params && params.contextHref) || "", 160);

    // Direct React PlayerAPI playback bypasses offscreen virtual-scroll stalls and /track/ SPA redirects.
    if (trackUri && scope !== "queue") {
      const playReq =
        scope === "search" || !contextHref
          ? { trackUri, trackUid }
          : { contextHref, trackUri, trackUid };
      const direct = await directPlay(playReq);
      if (direct) {
        setTimeout(() => pushStateNow(true), 120);
        return { played: true, direct: true };
      }
    }

    const container =
      scope === "queue"
        ? document.querySelector('aside[aria-label*="Queue" i], aside[aria-label*="Antrean" i], [data-testid="queue-panel"], aside')
        : document.querySelector("main") || document.body;
    if (!container) return { error: "container_not_found" };

    let rows = collectVisibleRows(container);
    let target = matchRowInList(rows, params);

    if (!target && scope !== "queue" && scope !== "search" && window.innerWidth > 0 && !document.hidden) {
      const scroller = findScrollContainer(container.querySelector('[data-testid="track-list"], [data-testid="tracklist-row"]'));
      if (scroller && scroller.scrollHeight > scroller.clientHeight + 20) {
        const step = Math.max(200, Math.floor(scroller.clientHeight * 0.65));
        const maxTop = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
        const maxSteps = Math.max(45, Math.ceil(scroller.scrollHeight / step) + 8);
        setRafPump(true);
        try {
          if (Math.round(scroller.scrollTop) > 20) {
            const topSig = visibleRowSignature(container);
            scroller.scrollTop = 0;
            scroller.dispatchEvent(new Event("scroll", { bubbles: true }));
            await waitForVisibleRowsAdvance(container, topSig, 300);
          }
          let staleSteps = 0;
          for (let s = 0; s < maxSteps; s++) {
            rows = collectVisibleRows(container);
            target = matchRowInList(rows, { ...params, index: -1 });
            if (target) break;
            const prevSig = visibleRowSignature(container);
            const nextTop = Math.min(maxTop, scroller.scrollTop + step);
            if (nextTop === scroller.scrollTop) break;
            scroller.scrollTop = nextTop;
            scroller.dispatchEvent(new Event("scroll", { bubbles: true }));
            scroller.dispatchEvent(new WheelEvent("wheel", { deltaY: step, bubbles: true }));
            const moved = await waitForVisibleRowsAdvance(container, prevSig, 200);
            if (!moved) {
              staleSteps += 1;
              if (staleSteps >= 2) break;
            } else {
              staleSteps = 0;
            }
          }
        } finally {
          setRafPump(false);
        }
      }
    }

    if (target) {
      let playBtn = findPlayButtonForTarget(target, scope);
      if (!playBtn) {
        target.dispatchEvent(new MouseEvent("mouseenter", { bubbles: true }));
        target.dispatchEvent(new MouseEvent("mouseover", { bubbles: true }));
        if (target.parentElement) {
          target.parentElement.dispatchEvent(new MouseEvent("mouseenter", { bubbles: true }));
          target.parentElement.dispatchEvent(new MouseEvent("mouseover", { bubbles: true }));
        }
        await sleepMs(25);
        playBtn = findPlayButtonForTarget(target, scope);
      }
      if (playBtn) {
        clickElement(playBtn);
        setTimeout(() => pushStateNow(true), 120);
        return { played: true };
      }
      target.dispatchEvent(new MouseEvent("dblclick", { bubbles: true, cancelable: true }));
      setTimeout(() => pushStateNow(true), 120);
      return { played: true };
    }

    const wantTitle = clean((params && params.title) || "", 110).toLowerCase();
    if (href && (href.startsWith("/track/") || href.startsWith("/episode/"))) {
      const prevPath = location.pathname;
      directNav(href);
      await waitForDomSettle({
        checkReady: () => {
          const m = document.querySelector("main");
          if (!m) return false;
          const navigated =
            location.pathname !== prevPath &&
            (location.pathname === href || location.pathname.startsWith("/album/"));
          return !!(
            navigated &&
            m.querySelector('button[data-testid="play-button"]') &&
            (!location.pathname.startsWith("/album/") || m.querySelector('[data-testid="tracklist-row"]'))
          );
        },
        timeoutMs: 3200,
        settleMs: 90,
        fastSettleMs: 45,
      });
      const trackId = href.startsWith("/track/") ? href.slice("/track/".length).split("?")[0] : "";
      for (let attempt = 0; attempt < 2; attempt++) {
        const mainEl = document.querySelector("main");
        if (mainEl && wantTitle) {
          const albumRow = matchRowInList(collectVisibleRows(mainEl), { scope: "main", href, title: wantTitle });
          if (albumRow) {
            albumRow.dispatchEvent(new MouseEvent("mouseenter", { bubbles: true }));
            albumRow.dispatchEvent(new MouseEvent("mouseover", { bubbles: true }));
            await sleepMs(25);
            const rowBtn = findPlayButtonForTarget(albumRow, "main");
            if (rowBtn) {
              clickElement(rowBtn);
              setTimeout(() => pushStateNow(true), 120);
              return { played: true, viaTrackPage: true };
            }
          }
          for (const b of mainEl.querySelectorAll('button[aria-label*="Play" i], button[aria-label*="Putar" i]')) {
            const aria = (b.getAttribute("aria-label") || "").toLowerCase();
            if (aria.includes(wantTitle) && isSafePlayButton(b)) {
              clickElement(b);
              setTimeout(() => pushStateNow(true), 120);
              return { played: true, viaTrackPage: true };
            }
          }
          if (attempt === 0 && trackId && location.pathname.startsWith("/album/") && !location.search.includes(trackId)) {
            directNav(`${location.pathname}?highlight=${encodeURIComponent(`spotify:track:${trackId}`)}`);
            await sleepMs(260);
            continue;
          }
        }
        const tBtn = findMainPlayButton();
        if (tBtn && isSafePlayButton(tBtn)) {
          clickElement(tBtn);
          setTimeout(() => pushStateNow(true), 120);
          return { played: true, viaTrackPage: true };
        }
        await sleepMs(160);
      }
    }

    if (trackUri) {
      const fallbackDirect = await directPlay({ trackUri });
      if (fallbackDirect) {
        setTimeout(() => pushStateNow(true), 120);
        return { played: true, direct: true };
      }
    }

    return { error: "row_not_found" };
  }

  async function runSearch(params) {
    const query = clean((params && params.query) || "", 120);
    if (!query) return { query: "", tracks: [], collections: [] };

    const searchKey = `/search/${encodeURIComponent(query.toLowerCase())}`;
    const wantDecodedPath = `/search/${query.toLowerCase()}`;
    const prevFirstTrack =
      document.querySelector('main a[href*="/track/"]')?.getAttribute("href") || "";
    const cachedBefore = apiTrackCache.get(searchKey);

    let input = findSearchInput();
    if (!input) {
      const searchLink =
        document.querySelector('a[href="/search"], [data-testid="search-link"]') ||
        document.querySelector('button[aria-label*="Search" i], button[aria-label*="Cari" i]');
      if (searchLink) {
        clickElement(searchLink);
        await waitForDomSettle({
          checkReady: () => !!findSearchInput(),
          immediateIf: () => !!findSearchInput(),
          timeoutMs: 1100,
          settleMs: 60,
          fastSettleMs: 25,
        });
        input = findSearchInput();
      }
    }
    if (!input) {
      directNav(searchKey);
    } else {
      clickElement(input);
      input.focus();
      const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, "value")?.set;
      if (setter) setter.call(input, query);
      else input.value = query;
      input.dispatchEvent(new InputEvent("input", { bubbles: true, data: query, inputType: "insertText" }));
      input.dispatchEvent(new Event("change", { bubbles: true }));
      input.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", code: "Enter", keyCode: 13, bubbles: true }));
    }

    await waitForDomSettle({
      checkReady: () => {
        const main = document.querySelector("main");
        const apiList = apiTrackCache.get(searchKey);
        const gotApi = Array.isArray(apiList) && apiList.length > 0 && apiList !== cachedBefore;
        if (gotApi) return true;
        let onTargetSearch = location.pathname.toLowerCase() === searchKey;
        if (!onTargetSearch) {
          try {
            onTargetSearch = decodeURIComponent(location.pathname).toLowerCase() === wantDecodedPath;
          } catch (_e) {}
        }
        if (!main || !onTargetSearch) return false;
        const firstNow = main.querySelector('a[href*="/track/"]')?.getAttribute("href") || "";
        return !!(firstNow && (!prevFirstTrack || firstNow !== prevFirstTrack));
      },
      immediateIf: () => {
        const apiList = apiTrackCache.get(searchKey);
        return Array.isArray(apiList) && apiList.length >= 3 && apiList !== cachedBefore;
      },
      timeoutMs: 3600,
      settleMs: 340,
      fastSettleMs: 65,
    });

    const main = document.querySelector("main") || document.body;
    const apiTracks = apiTrackCache.get(searchKey) || [];
    const domTracks = extractTracksFromContainer(main, 20);
    const tracks = mergeTrackLists(apiTracks, domTracks).slice(0, 20);
    return {
      query,
      tracks,
      collections: extractCollectionsFromMain(10),
    };
  }

  async function readQueue() {
    const directQ = await callMainCmd(null, "han_spotify_direct_queue", "han_spotify_direct_queue_result", null, 700);
    if (directQ && directQ.ok && Array.isArray(directQ.tracks)) {
      return { tracks: directQ.tracks };
    }
    let aside = document.querySelector(
      'aside[aria-label*="Queue" i], aside[aria-label*="Antrean" i], [data-testid="queue-panel"]'
    );
    if (!aside) {
      const queueBtn = getFooter()?.querySelector('button[data-testid="control-button-queue"]');
      if (queueBtn) {
        clickElement(queueBtn);
        await waitForDomSettle({
          checkReady: () =>
            !!document.querySelector(
              'aside[aria-label*="Queue" i], aside[aria-label*="Antrean" i], [data-testid="queue-panel"], aside [data-testid="tracklist-row"]'
            ),
          timeoutMs: 1000,
          settleMs: 120,
          fastSettleMs: 50,
        });
        aside =
          document.querySelector(
            'aside[aria-label*="Queue" i], aside[aria-label*="Antrean" i], [data-testid="queue-panel"]'
          ) || document.querySelector("aside");
      }
    }
    if (!aside) return { tracks: [] };
    return {
      tracks: extractTracksFromContainer(aside, 25),
    };
  }

  function seekPlayback(params) {
    const bar = getProgressBar();
    if (!bar) return { error: "progressbar_not_found" };
    let frac = Number(params && params.fraction);
    if (!Number.isFinite(frac)) {
      const secs = Number(params && params.seconds);
      const dur = Number(params && params.duration);
      frac = Number.isFinite(secs) && Number.isFinite(dur) && dur > 0 ? secs / dur : 0;
    }
    frac = Math.max(0.005, Math.min(0.995, frac));

    const range = bar.querySelector('input[type="range"]');
    if (range) {
      const min = Number(range.min || 0);
      const max = Number(range.max || 100);
      const val = min + (max - min) * frac;
      const setter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, "value")?.set;
      if (setter) setter.call(range, String(val));
      else range.value = String(val);
      range.dispatchEvent(new Event("input", { bubbles: true }));
      range.dispatchEvent(new Event("change", { bubbles: true }));
    }

    const hitTarget =
      bar.querySelector('[data-testid="progress-bar-background"]') ||
      bar.querySelector('[role="slider"]') ||
      bar;
    const rect = hitTarget.getBoundingClientRect();
    if (rect.width > 4) {
      const x = rect.left + rect.width * frac;
      const y = rect.top + rect.height / 2;
      for (const type of ["pointerdown", "mousedown", "pointermove", "pointerup", "mouseup", "click"]) {
        hitTarget.dispatchEvent(
          new MouseEvent(type, {
            bubbles: true,
            cancelable: true,
            view: window,
            clientX: x,
            clientY: y,
            button: 0,
            buttons: type === "pointerdown" || type === "mousedown" ? 1 : 0,
          })
        );
      }
    }
    setTimeout(pushStateNow, 200);
    return { seeked: true, fraction: frac, rectWidth: Math.round(rect.width || 0) };
  }

  function runFooterAction(method) {
    const footer = getFooter();
    if (!footer) return { error: "footer_not_found" };

    let btn = null;
    if (method === "playPause") btn = footer.querySelector('button[data-testid="control-button-playpause"]');
    else if (method === "next") btn = footer.querySelector('button[data-testid="control-button-skip-forward"]');
    else if (method === "previous") btn = footer.querySelector('button[data-testid="control-button-skip-back"]');
    else if (method === "toggleShuffle") btn = findShuffleButton(footer);
    else if (method === "cycleRepeat") btn = footer.querySelector('button[data-testid="control-button-repeat"]');
    else if (method === "toggleLike") btn = findLikeButton(footer);

    if (!btn) return { error: `control_${method}_not_found` };
    if (btn.disabled) return { error: `control_${method}_disabled` };

    clickElement(btn);
    setTimeout(pushStateNow, 180);
    return { clicked: method };
  }

  function pushStateNow(force = false) {
    const st = extractPlaybackState();
    const digest = JSON.stringify(st);
    if (!force && digest === lastDigest) return;
    lastDigest = digest;
    try {
      chrome.runtime.sendMessage({ type: "han_spotify_state", data: st }, () => {
        void chrome.runtime.lastError;
      });
    } catch (_err) {}
  }

  function scheduleStatePush() {
    if (pushTimer !== null) clearTimeout(pushTimer);
    pushTimer = setTimeout(() => {
      pushTimer = null;
      pushStateNow(false);
    }, 140);
  }

  async function collectDomDiagnostics() {
    const main = document.querySelector("main");
    const tl = main?.querySelector('[data-testid="track-list"], [data-testid="tracklist-row"]');
    const pickedScroller = findScrollContainer(tl);
    let scrollTest = null;
    if (pickedScroller) {
      const beforeRows = collectVisibleRows(main).map((r) => r.closest("[aria-rowindex]")?.getAttribute("aria-rowindex") || "?");
      const orig = pickedScroller.scrollTop;
      pickedScroller.scrollTop = Math.min(pickedScroller.scrollHeight, 800);
      pickedScroller.dispatchEvent(new Event("scroll", { bubbles: true }));
      await sleepMs(300);
      const afterTop = Math.round(pickedScroller.scrollTop);
      const afterRows = collectVisibleRows(main).map((r) => r.closest("[aria-rowindex]")?.getAttribute("aria-rowindex") || "?");
      pickedScroller.scrollTop = orig;
      scrollTest = {
        tag: pickedScroller.tagName,
        os: pickedScroller.hasAttribute("data-overlayscrollbars-viewport"),
        sh: pickedScroller.scrollHeight,
        ch: pickedScroller.clientHeight,
        origTop: Math.round(orig),
        afterTop,
        beforeRows,
        afterRows,
      };
    }
    const mainTestIds = [];
    if (main) {
      const els = main.querySelectorAll("[data-testid]");
      for (const el of els) {
        const id = el.getAttribute("data-testid");
        if (id && !mainTestIds.includes(id) && mainTestIds.length < 40) mainTestIds.push(id);
      }
    }
    const allBtnTestIds = [];
    document.querySelectorAll("button[data-testid]").forEach((b) => {
      const id = b.getAttribute("data-testid");
      if (id && !allBtnTestIds.includes(id) && allBtnTestIds.length < 40) allBtnTestIds.push(id);
    });
    const footers = Array.from(document.querySelectorAll("footer, [data-testid='now-playing-bar']")).map((f) => ({
      tag: f.tagName,
      testId: f.getAttribute("data-testid") || "",
      inMain: !!f.closest("main"),
      buttons: Array.from(f.querySelectorAll("button")).slice(0, 12).map((b) => ({
        tid: b.getAttribute("data-testid") || "",
        aria: clean(b.getAttribute("aria-label") || "", 40),
        disabled: !!b.disabled,
      })),
    }));
    const mainRoles = main ? Array.from(main.querySelectorAll("[role]")).slice(0, 25).map((r) => r.getAttribute("role")) : [];
    const mainLinkPrefixes = main
      ? Array.from(new Set(Array.from(main.querySelectorAll("a[href]")).slice(0, 60).map((a) => clean(a.getAttribute("href"), 24))))
      : [];
    const scrollables = Array.from(document.querySelectorAll("*"))
      .filter((el) => el.scrollHeight > el.clientHeight + 20 && el.clientHeight > 60)
      .slice(0, 12)
      .map((el) => ({
        tag: el.tagName,
        tid: el.getAttribute("data-testid") || "",
        os: el.hasAttribute("data-overlayscrollbars-viewport"),
        sh: el.scrollHeight,
        ch: el.clientHeight,
        st: Math.round(el.scrollTop),
        oy: window.getComputedStyle(el).overflowY,
      }));
    const firstRow = main?.querySelector('[role="row"][aria-rowindex], [data-testid="tracklist-row"]');
    const rowInfo = firstRow
      ? {
          tag: firstRow.tagName,
          tid: firstRow.getAttribute("data-testid") || "",
          ariaRow: firstRow.getAttribute("aria-rowindex") || "",
          parentRole: firstRow.parentElement?.getAttribute("role") || "",
          parentAriaRow: firstRow.parentElement?.getAttribute("aria-rowindex") || "",
          links: Array.from(firstRow.querySelectorAll("a[href]")).map((a) => clean(a.getAttribute("href"), 40)),
          text: clean(firstRow.textContent, 120),
        }
      : null;
    const grid = main?.querySelector('[role="grid"], [aria-rowcount]');
    const gridRowCount = grid ? grid.getAttribute("aria-rowcount") || "" : "";
    const npw = document.querySelector('[data-testid="now-playing-widget"]');
    const npwInfo = npw
      ? {
          text: clean(npw.textContent, 120),
          subIds: Array.from(npw.querySelectorAll("[data-testid]")).map((x) => x.getAttribute("data-testid")),
        }
      : null;
    const sidebar = sidebarContainer();
    const sidebarInfo = sidebar
      ? {
          id: sidebar.id || sidebar.getAttribute("data-testid") || sidebar.tagName,
          width: Math.round(sidebar.getBoundingClientRect().width || 0),
          rowCount: sidebar.querySelectorAll('[role="row"], [role="listitem"], li').length,
          ariaLabels: Array.from(sidebar.querySelectorAll("[aria-label], img[alt]"))
            .slice(0, 20)
            .map((el) => clean(el.getAttribute("aria-label") || el.getAttribute("alt") || "", 60))
            .filter(Boolean),
          links: Array.from(sidebar.querySelectorAll("a[href]"))
            .slice(0, 20)
            .map((el) => ({ href: safeHref(el), text: clean(el.textContent || el.getAttribute("aria-label") || "", 50) })),
        }
      : null;
    return {
      version: BRIDGE_VERSION,
      url: clean(location.pathname, 160),
      title: clean(document.title, 120),
      viewport: { w: window.innerWidth, h: window.innerHeight, hidden: document.hidden },
      sidebarInfo,
      apiCacheKeys: Array.from(apiTrackCache.keys()),
      apiOpsLog,
      scrollTest,
      footers,
      allBtnTestIds,
      mainTestIds,
      mainRoles,
      mainLinkPrefixes,
      scrollables,
      gridRowCount,
      rowInfo,
      npwInfo,
      dialogs: document.querySelectorAll('[role="dialog"], [aria-modal="true"]').length,
    };
  }

  const onRuntimeMessage = (msg, _sender, sendResponse) => {
    if (!msg || msg.type !== "han_spotify_rpc") return false;
    const method = msg.method || "";
    const params = msg.params || {};

    (async () => {
      try {
        if (method === "diagnose") {
          return { ok: true, result: await collectDomDiagnostics() };
        }
        if (method === "getState") {
          const st = extractPlaybackState();
          if (params.includeLibrary) {
            const lib = await extractLibraryAsync();
            st.library = lib.items;
            st.libraryReady = lib.fromApi;
          }
          return { ok: true, result: st };
        }
        if (method === "getLibrary") {
          const lib = await extractLibraryAsync();
          return { ok: true, result: { library: lib.items, libraryReady: lib.fromApi } };
        }
        if (method === "openContext") {
          return { ok: true, result: await openContext(params) };
        }
        if (method === "playContext") {
          return { ok: true, result: await playContext(params) };
        }
        if (method === "playRow") {
          return { ok: true, result: await playRow(params) };
        }
        if (method === "seekTo") {
          const sres = seekPlayback(params);
          if (sres.error) return { ok: false, error: sres.error };
          return { ok: true, result: sres };
        }
        if (method === "search") {
          return { ok: true, result: await runSearch(params) };
        }
        if (method === "getQueue") {
          return { ok: true, result: await readQueue() };
        }
        if (
          method === "playPause" ||
          method === "next" ||
          method === "previous" ||
          method === "toggleShuffle" ||
          method === "cycleRepeat" ||
          method === "toggleLike"
        ) {
          if (method === "toggleLike") contextTracksCache.delete("/collection/tracks");
          const res = runFooterAction(method);
          if (res.error) return { ok: false, error: res.error };
          return { ok: true, result: Object.assign(res, { state: extractPlaybackState() }) };
        }
        return { ok: false, error: "unknown_method" };
      } catch (err) {
        return { ok: false, error: err && err.message ? err.message : "rpc_exception" };
      }
    })().then((out) => sendResponse(out));

    return true;
  };

  let retryTimer = null;

  function ensureFooterObserver() {
    const footer = getFooter();
    if (!footer || footer === observedFooter) return !!footer;
    if (footerObserver) footerObserver.disconnect();
    observedFooter = footer;
    footerObserver = new MutationObserver(() => scheduleStatePush());
    footerObserver.observe(footer, {
      attributes: true,
      attributeFilter: ["aria-checked", "aria-label", "src", "disabled"],
      childList: true,
      subtree: true,
      characterData: true,
    });
    pushStateNow(true);
    return true;
  }

  function startObserver() {
    if (ensureFooterObserver()) return;
    let tries = 0;
    retryTimer = setInterval(() => {
      tries += 1;
      if (ensureFooterObserver() || tries >= 25) {
        clearInterval(retryTimer);
        retryTimer = null;
      }
    }, 400);
  }

  window.__hanSpotifyBridgeCleanup = () => {
    if (footerObserver) footerObserver.disconnect();
    if (retryTimer) clearInterval(retryTimer);
    if (keepaliveTimer) clearInterval(keepaliveTimer);
    if (pushTimer) clearTimeout(pushTimer);
    window.removeEventListener("han_spotify_api_data", onApiData);
    try {
      chrome.runtime.onMessage.removeListener(onRuntimeMessage);
    } catch (_err) {}
  };

  chrome.runtime.onMessage.addListener(onRuntimeMessage);

  window.dispatchEvent(new CustomEvent("han_spotify_request_cache"));

  chrome.runtime.sendMessage({ type: "han_spotify_hello" }, () => {
    void chrome.runtime.lastError;
  });
  startObserver();
  setTimeout(() => pushStateNow(true), 800);

  // Light keepalive ping to background SW only while Spotify tab is alive (~22s < 30s SW idle window).
  if (keepaliveTimer !== null) clearInterval(keepaliveTimer);
  keepaliveTimer = setInterval(() => {
    ensureFooterObserver();
    pushStateNow(false);
    try {
      window.dispatchEvent(new CustomEvent("han_spotify_request_cache"));

      chrome.runtime.sendMessage({ type: "han_spotify_hello" }, () => {
        void chrome.runtime.lastError;
      });
    } catch (_err) {}
  }, 22000);
})();
