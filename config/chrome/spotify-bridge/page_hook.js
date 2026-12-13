(() => {
  if (window.__hanSpotifyPageHookVersion === "1.5.1") return;
  window.__hanSpotifyPageHookVersion = "1.5.1";

  const ALLOWED_HOSTS = new Set([
    "api-partner.spotify.com",
    "spclient.wg.spotify.com",
    "api.spotify.com",
  ]);
  const MAX_TRACKS = 300;
  if (!(window.__hanSpotifyTrackCache instanceof Map)) {
    window.__hanSpotifyTrackCache = new Map();
  }
  const origFetch = window.__hanSpotifyOrigFetch || window.fetch;
  if (typeof origFetch !== "function") return;
  if (!window.__hanSpotifyOrigFetch) window.__hanSpotifyOrigFetch = origFetch;

  function formatMs(ms) {
    const n = Number(ms);
    if (!Number.isFinite(n) || n <= 0) return "";
    const total = Math.floor(n / 1000);
    const mins = Math.floor(total / 60);
    const secs = total % 60;
    return `${String(mins).padStart(2, "0")}:${String(secs).padStart(2, "0")}`;
  }

  function extractArtists(obj) {
    if (!obj || typeof obj !== "object") return "";
    const raw =
      (Array.isArray(obj.artists) && obj.artists) ||
      (obj.artists && Array.isArray(obj.artists.items) && obj.artists.items) ||
      (Array.isArray(obj.firstArtist?.items) && obj.firstArtist.items) ||
      [];
    const names = [];
    for (const a of raw) {
      const name = a?.profile?.name || a?.name || "";
      if (name && !names.includes(name)) names.push(String(name).slice(0, 60));
    }
    if (obj.otherArtists && Array.isArray(obj.otherArtists.items)) {
      for (const a of obj.otherArtists.items) {
        const name = a?.profile?.name || a?.name || "";
        if (name && !names.includes(name)) names.push(String(name).slice(0, 60));
      }
    }
    return names.join(", ").slice(0, 100);
  }

  function extractArt(obj) {
    const sources =
      obj?.albumOfTrack?.coverArt?.sources ||
      obj?.album?.images ||
      obj?.coverArt?.sources ||
      [];
    if (!Array.isArray(sources) || sources.length === 0) return "";
    const sorted = sources
      .filter((s) => s && typeof s.url === "string" && s.url.startsWith("https://"))
      .sort((a, b) => (Number(a.width) || 300) - (Number(b.width) || 300));
    return (sorted[0] && sorted[0].url) || "";
  }

  function trackFromNode(node) {
    if (!node || typeof node !== "object") return null;
    const t = node.itemV2?.data || node.track?.data || node.track || node.data || node;
    if (!t || typeof t !== "object") return null;
    const uri = typeof t.uri === "string" ? t.uri : "";
    if (!uri.startsWith("spotify:track:") && !uri.startsWith("spotify:episode:")) return null;
    const id = uri.split(":")[2] || "";
    if (!id) return null;
    const kindPath = uri.startsWith("spotify:episode:") ? "episode" : "track";
    const title = String(t.name || "").trim().slice(0, 110);
    if (!title) return null;

    const durMs =
      t.duration?.totalMilliseconds ??
      t.duration?.milliseconds ??
      t.trackDuration?.totalMilliseconds ??
      t.duration_ms ??
      0;

    const uid = typeof node.uid === "string" ? node.uid : typeof t.uid === "string" ? t.uid : "";

    return {
      href: `/${kindPath}/${id}`,
      uri,
      uid: uid.slice(0, 80),
      title,
      artist: extractArtists(t),
      duration: formatMs(durMs),
      art: extractArt(t),
    };
  }

  function walkTracks(root, out, seen, depth = 0, useRealRowIndex = false) {
    if (!root || typeof root !== "object" || depth > 11 || out.length >= MAX_TRACKS) return;
    if (Array.isArray(root)) {
      for (const el of root) {
        if (out.length >= MAX_TRACKS) break;
        const parsed = trackFromNode(el);
        if (parsed) {
          if (!seen.has(parsed.href)) {
            seen.add(parsed.href);
            out.push({
              index: out.length,
              ariaRowIndex: useRealRowIndex ? out.length + 2 : -1,
              ...parsed,
              isPlaying: false,
            });
          }
          continue;
        }
        walkTracks(el, out, seen, depth + 1, useRealRowIndex);
      }
      return;
    }

    const direct = trackFromNode(root);
    if (direct && !seen.has(direct.href)) {
      seen.add(direct.href);
      out.push({
        index: out.length,
        ariaRowIndex: useRealRowIndex ? out.length + 2 : -1,
        ...direct,
        isPlaying: false,
      });
      return;
    }

    for (const k of Object.keys(root)) {
      if (out.length >= MAX_TRACKS) break;
      const v = root[k];
      if (v && typeof v === "object") {
        walkTracks(v, out, seen, depth + 1, useRealRowIndex);
      }
    }
  }

  function extractSearchTracks(searchV2) {
    const out = [];
    const seen = new Set();
    const appendTrack = (raw) => {
      if (out.length >= 25) return;
      const parsed = trackFromNode(raw);
      if (parsed && !seen.has(parsed.href)) {
        seen.add(parsed.href);
        out.push({
          index: out.length,
          ariaRowIndex: -1,
          ...parsed,
          isPlaying: false,
        });
      }
    };

    const topItems = searchV2.topResultsV2?.itemsV2 || searchV2.topResultsV2?.items || [];
    if (Array.isArray(topItems)) {
      for (const el of topItems) {
        appendTrack(el?.item || el);
      }
    }
    if (searchV2.tracksV2 && Array.isArray(searchV2.tracksV2.items)) {
      for (const item of searchV2.tracksV2.items) {
        appendTrack(item?.item || item);
      }
    }
    if (out.length === 0 && Array.isArray(topItems)) {
      walkTracks(topItems, out, seen, 0, false);
    }
    return out;
  }

  function parseRequestMeta(args, parsedUrl) {
    let op = "";
    let vars = {};
    try {
      const req = args[0];
      if (req && typeof req === "object" && typeof req.clone === "function") {
        // Request body is async, handled below if needed; check URL first.
      }
      const init = args[1];
      if (init && typeof init.body === "string") {
        const body = JSON.parse(init.body);
        if (typeof body.operationName === "string") op = body.operationName;
        if (body.variables && typeof body.variables === "object") vars = body.variables;
      }
    } catch (_err) {}
    try {
      if (parsedUrl) {
        if (!op) op = parsedUrl.searchParams.get("operationName") || "";
        const rawVars = parsedUrl.searchParams.get("variables");
        if (rawVars) {
          const parsedVars = JSON.parse(rawVars);
          if (parsedVars && typeof parsedVars === "object") {
            vars = Object.assign({}, parsedVars, vars);
          }
        }
      }
    } catch (_err) {}
    return { op, vars };
  }

  function extractSearchQueryFromVars(vars) {
    if (!vars || typeof vars !== "object") return "";
    const direct = vars.searchTerm ?? vars.query ?? vars.text ?? vars.term ?? vars.q;
    if (typeof direct === "string" && direct.trim()) return direct.trim();
    for (const k of Object.keys(vars)) {
      if (/term|query|search/i.test(k) && typeof vars[k] === "string" && vars[k].trim()) {
        return vars[k].trim();
      }
    }
    return "";
  }

  function extractContextUri(json, reqUrl, reqMeta) {
    const uri =
      json?.data?.playlistV2?.uri ||
      json?.data?.albumUnion?.uri ||
      json?.data?.artistUnion?.uri ||
      reqMeta?.vars?.uri ||
      json?.uri ||
      "";
    if (typeof uri === "string") {
      if (uri.startsWith("spotify:playlist:")) return "/playlist/" + uri.split(":")[2];
      if (uri.startsWith("spotify:album:")) return "/album/" + uri.split(":")[2];
      if (uri.startsWith("spotify:artist:")) return "/artist/" + uri.split(":")[2];
      if (uri.startsWith("spotify:collection:tracks")) return "/collection/tracks";
    }
    const op = (reqMeta?.op || "").toLowerCase();
    if (op.includes("librarytracks") || json?.data?.me?.library?.tracks || (reqUrl && reqUrl.includes("fetchLibraryTracks"))) {
      return "/collection/tracks";
    }
    if (op.includes("search") || json?.data?.searchV2) {
      const q = extractSearchQueryFromVars(reqMeta?.vars);
      return q ? "/search/" + encodeURIComponent(q.toLowerCase()) : "";
    }
    return "";
  }

  window.__hanSpotifyHandleFetch = function (parsedUrl, urlStr, reqMeta, json) {
    try {
      const opLower = (reqMeta.op || "").toLowerCase();
      if (
        opLower.includes("recentsearch") ||
        opLower.includes("searchsuggestions") ||
        opLower.includes("decoratecontexttracks") ||
        opLower.includes("fetchentitiesforrecentlyplayed")
      ) {
        return;
      }

      let tracks = [];
      if (json?.data?.searchV2) {
        tracks = extractSearchTracks(json.data.searchV2);
      } else {
        const seen = new Set();
        const isCtxList = !!(json?.data?.playlistV2 || json?.data?.albumUnion || json?.data?.me?.library?.tracks);
        walkTracks(json, tracks, seen, 0, isCtxList);
      }
      if (tracks.length === 0) return;

      const op = reqMeta.op || parsedUrl.pathname.slice(0, 60);
      const ctxPath = extractContextUri(json, urlStr, reqMeta) || location.pathname;
      const offset = Number(reqMeta?.vars?.offset || 0) || 0;
      const totalCount = Number(
        json?.data?.me?.library?.tracks?.totalCount ||
          json?.data?.playlistV2?.content?.totalCount ||
          json?.data?.albumUnion?.tracksV2?.totalCount ||
          0
      ) || 0;
      const title =
        json?.data?.playlistV2?.name ||
        json?.data?.albumUnion?.name ||
        json?.data?.artistUnion?.profile?.name ||
        "";
      const payload = {
        op,
        path: ctxPath,
        title: String(title || "").slice(0, 100),
        offset,
        totalCount,
        tracks,
      };
      if (offset === 0) {
        window.__hanSpotifyTrackCache.set(ctxPath, payload);
      } else {
        const prev = window.__hanSpotifyTrackCache.get(ctxPath);
        if (prev && Array.isArray(prev.tracks)) {
          const merged = prev.tracks.slice();
          const seenHref = new Set(merged.map((t) => t.href || t.uri || t.title));
          for (const t of tracks) {
            const k = t.href || t.uri || t.title;
            if (!seenHref.has(k)) {
              seenHref.add(k);
              merged.push({ ...t, index: merged.length });
            }
          }
          window.__hanSpotifyTrackCache.set(ctxPath, { ...payload, offset: 0, tracks: merged });
        } else {
          window.__hanSpotifyTrackCache.set(ctxPath, payload);
        }
      }
      window.dispatchEvent(new CustomEvent("han_spotify_api_data", { detail: payload }));
    } catch (_e) {}
  };

  window.__hanSpotifyExtractFiberTracks = async function (maxItems = 300, fastInitial = false) {
    const out = [];
    const seen = new Set();
    try {
      const anchor = document.querySelector(
        'main [data-testid="tracklist-row"], main [role="grid"], main [data-testid="track-list"]'
      );
      const fk =
        anchor &&
        Object.keys(anchor).find((k) => k.startsWith("__reactFiber$") || k.startsWith("__reactProps$"));
      if (!anchor || !fk) return { tracks: out, stats: null };

      const appendItem = (raw, rowOffset) => {
        if (!raw || out.length >= maxItems) return false;
        const node = raw.value && typeof raw.value === "object" ? raw.value : raw;
        const parsed = trackFromNode(node);
        if (!parsed) return false;
        const uid = String(raw.uid || parsed.uid || "").slice(0, 80);
        const key = `${parsed.href}:${rowOffset}`;
        if (seen.has(key)) return false;
        seen.add(key);
        out.push({
          index: out.length,
          ariaRowIndex: (typeof raw.index === "number" ? raw.index : rowOffset) + 2,
          ...parsed,
          uid,
          isPlaying: false,
        });
        return true;
      };

      let f = anchor[fk];
      let getItemsFn = null;
      let nrTracks = 0;
      let validArr = null;
      for (let up = 0; up < 32 && f; up++) {
        const p = f.memoizedProps;
        if (p && typeof p === "object" && !getItemsFn && typeof p.getItems === "function") {
          getItemsFn = p.getItems;
          nrTracks = Number(p.nrTracks || 0);
        }
        if (!validArr) {
          let st = f.memoizedState;
          for (let si = 0; si < 16 && st; si++) {
            const mv = st.memoizedState;
            const arr = mv?.current?.validItems || mv?.current?.items;
            if (Array.isArray(arr) && arr.length > (validArr ? validArr.length : 0)) {
              validArr = arr;
            }
            st = st.next;
          }
        }
        f = f.return;
      }

      const total = Math.min(maxItems, nrTracks || maxItems);
      const readRawCached = () => {
        if (typeof getItemsFn !== "function" || total <= 0) return [];
        try {
          const items = getItemsFn(0, total - 1, { cachedOnly: true });
          return Array.isArray(items) ? items : [];
        } catch (_e) {
          return [];
        }
      };

      // Hydrate uncached ranges sequentially using Spotify's inclusive (start, end) TrackList API.
      if (typeof getItemsFn === "function" && total > 0) {
        const scan = (arr) => {
          let firstMissing = -1;
          let loadedCount = 0;
          for (let i = 0; i < total; i++) {
            const el = arr[i];
            if (el && (el.uri || (el.value && el.value.uri))) {
              loadedCount += 1;
            } else if (firstMissing < 0) {
              firstMissing = i;
            }
          }
          return { firstMissing, loadedCount };
        };

        let raw = readRawCached();
        let st = scan(raw);
        if (fastInitial && st.loadedCount >= Math.min(total, 25)) {
          // Prefetch next chunk in background while returning Stage 1 immediately.
          if (st.firstMissing >= 0) {
            try { getItemsFn(st.firstMissing, Math.min(total - 1, st.firstMissing + 49)); } catch (_e) {}
          }
        } else {
          for (let step = 0; step < 12; step++) {
            raw = readRawCached();
            st = scan(raw);
            if (st.firstMissing < 0 || st.loadedCount >= total) break;
            if (fastInitial && st.loadedCount >= Math.min(total, 25)) {
              try { getItemsFn(st.firstMissing, Math.min(total - 1, st.firstMissing + 49)); } catch (_e) {}
              break;
            }

            const end = Math.min(total - 1, st.firstMissing + 49);
            try {
              getItemsFn(st.firstMissing, end);
            } catch (_e) {
              break;
            }
            let progressed = false;
            for (let w = 0; w < 30; w++) {
              await new Promise((r) => setTimeout(r, 28));
              const nextRaw = readRawCached();
              const nextSt = scan(nextRaw);
              if (nextSt.loadedCount > st.loadedCount) {
                progressed = true;
                break;
              }
            }
            if (!progressed) break;
          }
        }

        const finalRaw = readRawCached();
        for (let i = 0; i < finalRaw.length; i++) {
          appendItem(finalRaw[i], i);
        }
      }

      if (out.length < total && Array.isArray(validArr)) {
        for (let i = 0; i < validArr.length && out.length < maxItems; i++) {
          appendItem(validArr[i], i);
        }
      }

      return { tracks: out, totalCount: total, partial: out.length < total };
    } catch (_e) {}
    return { tracks: out, totalCount: 0, partial: false };
  };

  window.__hanSpotifyDispatchFiberTracks = async () => {
    let fastInitial = false;
    try {
      const raw = document.documentElement.dataset.hanExtractReq || "";
      delete document.documentElement.dataset.hanExtractReq;
      if (raw) fastInitial = JSON.parse(raw).fastInitial === true;
    } catch (_e) {}
    const res =
      typeof window.__hanSpotifyExtractFiberTracks === "function"
        ? await window.__hanSpotifyExtractFiberTracks(300, fastInitial)
        : { tracks: [], totalCount: 0, partial: false };
    window.dispatchEvent(
      new CustomEvent("han_spotify_fiber_tracks", {
        detail: JSON.stringify(res),
      })
    );
  };

  window.__hanSpotifyFindServices = function () {
    let playerAPI = window.__hanSpotifyPlayerAPI || null;
    let platform = window.__hanSpotifyPlatform || null;
    if (playerAPI && typeof playerAPI.play === "function" && platform && typeof platform.getHistory === "function") {
      return { playerAPI, platform };
    }
    const anchors = [
      document.querySelector('main [data-testid="tracklist-row"]'),
      document.querySelector("main"),
      document.querySelector("#main > div"),
      document.querySelector("#main"),
      document.body,
    ].filter(Boolean);
    for (const el of anchors) {
      const fk = Object.keys(el).find((k) => k.startsWith("__reactFiber$"));
      if (!fk) continue;
      let f = el[fk];
      for (let i = 0; i < 340 && f; i++) {
        const p = f.memoizedProps;
        if (p && typeof p === "object") {
          if (!playerAPI && p.playerAPI && typeof p.playerAPI.play === "function") {
            playerAPI = p.playerAPI;
          }
          if (!platform && p.platform && typeof p.platform.getHistory === "function") {
            platform = p.platform;
          }
          if (playerAPI && platform) break;
        }
        f = f.return;
      }
      if (playerAPI && platform) break;
    }
    if (playerAPI) window.__hanSpotifyPlayerAPI = playerAPI;
    if (platform) window.__hanSpotifyPlatform = platform;
    return { playerAPI, platform };
  };

  function getRegistryService(name) {
    try {
      const { platform } = window.__hanSpotifyFindServices();
      const map = platform?.getRegistry?.()?._map;
      if (!(map instanceof Map)) return undefined;
      for (const [sym, val] of map.entries()) {
        if (String(sym?.description || sym?.name || "") === name) {
          return val && typeof val === "object" && "instance" in val ? val.instance : val;
        }
      }
    } catch (_e) {}
    return undefined;
  }

  function uriToHref(uri) {
    if (typeof uri !== "string") return "";
    const parts = uri.split(":");
    if (parts.length >= 3 && parts[0] === "spotify") {
      const kind = parts[1];
      const id = parts[2];
      if (!id) return "";
      if (kind === "playlist" || kind === "album" || kind === "artist" || kind === "show" || kind === "episode" || kind === "track") {
        return `/${kind}/${id}`;
      }
    }
    return "";
  }

  function contextHrefToUri(contextHref, playerAPI) {
    if (!contextHref) return "";
    if (contextHref === "/collection/tracks") {
      return (playerAPI && playerAPI._likedSongsUri) || getRegistryService("LibraryLikedSongsUri") || "spotify:collection:tracks";
    }
    const parts = String(contextHref).split("?")[0].split("/").filter(Boolean);
    if (parts.length >= 2 && (parts[0] === "playlist" || parts[0] === "album" || parts[0] === "artist" || parts[0] === "show")) {
      return `spotify:${parts[0]}:${parts[1]}`;
    }
    return "";
  }

  async function handleDirectPlay() {
    let req = null;
    try {
      const raw = document.documentElement.dataset.hanPlayReq || "";
      delete document.documentElement.dataset.hanPlayReq;
      req = raw ? JSON.parse(raw) : null;
    } catch (_e) {}
    const reply = (obj) => {
      window.dispatchEvent(new CustomEvent("han_spotify_direct_play_result", { detail: JSON.stringify(obj) }));
    };
    if (!req || typeof req !== "object") return reply({ ok: false, error: "bad_req" });

    try {
      const { playerAPI } = window.__hanSpotifyFindServices();
      if (!playerAPI || typeof playerAPI.play !== "function") {
        return reply({ ok: false, error: "no_player_api" });
      }
      const ctxUri = req.contextUri || contextHrefToUri(req.contextHref, playerAPI);
      const trackUri = req.trackUri || "";
      const trackUid = req.trackUid || "";
      if (ctxUri && trackUri) {
        const skipTo = trackUid ? { uri: trackUri, uid: trackUid } : { uri: trackUri };
        await playerAPI.play({ uri: ctxUri }, {}, { skipTo });
        return reply({ ok: true, played: true, direct: true });
      }
      if (trackUri) {
        await playerAPI.play({ uri: trackUri }, {}, {});
        return reply({ ok: true, played: true, direct: true });
      }
      if (ctxUri) {
        await playerAPI.play({ uri: ctxUri }, {}, {});
        return reply({ ok: true, played: true, direct: true });
      }
      return reply({ ok: false, error: "missing_uri" });
    } catch (e) {
      return reply({ ok: false, error: String((e && e.message) || "play_error") });
    }
  }

  function handleDirectNav() {
    let href = "";
    try {
      href = document.documentElement.dataset.hanNavReq || "";
      delete document.documentElement.dataset.hanNavReq;
    } catch (_e) {}
    if (!href) return;
    try {
      const { platform } = window.__hanSpotifyFindServices();
      const hist = platform && typeof platform.getHistory === "function" ? platform.getHistory() : null;
      if (hist && typeof hist.push === "function") {
        hist.push(href);
        return;
      }
    } catch (_e) {}
    try {
      window.history.pushState({}, "", href);
      window.dispatchEvent(new PopStateEvent("popstate"));
    } catch (_e) {}
  }

  function handleDirectQueue() {
    const reply = (obj) => {
      window.dispatchEvent(new CustomEvent("han_spotify_direct_queue_result", { detail: JSON.stringify(obj) }));
    };
    try {
      const { playerAPI } = window.__hanSpotifyFindServices();
      if (!playerAPI || typeof playerAPI.getQueue !== "function") {
        return reply({ ok: false, error: "no_player_api" });
      }
      const q = playerAPI.getQueue();
      const out = [];
      const seen = new Set();
      const pushList = (arr) => {
        if (!Array.isArray(arr)) return;
        for (const item of arr) {
          if (out.length >= 25) break;
          const parsed = trackFromNode(item);
          if (!parsed) continue;
          const k = parsed.href || parsed.uri || parsed.title;
          if (seen.has(k)) continue;
          seen.add(k);
          out.push({
            index: out.length,
            ariaRowIndex: -1,
            ...parsed,
            isPlaying: out.length === 0 && q?.current?.uri === parsed.uri,
          });
        }
      };
      if (q) {
        pushList(q.queued);
        pushList(q.nextUp);
      }
      return reply({ ok: true, tracks: out });
    } catch (e) {
      return reply({ ok: false, error: String((e && e.message) || "queue_error") });
    }
  }

  function mapTrackItems(rawItems, limit = 300) {
    const out = [];
    const seen = new Set();
    if (!Array.isArray(rawItems)) return out;
    for (let i = 0; i < rawItems.length && out.length < limit; i++) {
      const item = rawItems[i];
      const parsed = trackFromNode(item);
      if (!parsed) continue;
      const uid = String(item?.uid || parsed.uid || "").slice(0, 80);
      const dedupeKey = uid ? `${parsed.href}:${uid}` : `${parsed.href}:${i}`;
      if (seen.has(dedupeKey)) continue;
      seen.add(dedupeKey);
      out.push({
        index: out.length,
        ariaRowIndex: -1,
        ...parsed,
        uid,
        isPlaying: false,
      });
    }
    return out;
  }

  function extractLibraryCover(images) {
    if (!Array.isArray(images) || images.length === 0) return "";
    const valid = images
      .filter((s) => s && typeof s.url === "string" && s.url.startsWith("https://"))
      .sort((a, b) => (Number(a.width) || 300) - (Number(b.width) || 300));
    return (valid[0] && valid[0].url) || "";
  }

  async function handleDirectLibrary() {
    const reply = (obj) => {
      window.dispatchEvent(new CustomEvent("han_spotify_direct_library_result", { detail: JSON.stringify(obj) }));
    };
    try {
      const libApi = getRegistryService("LibraryAPI");
      const rootApi = getRegistryService("RootlistAPI");
      let rawItems = [];
      let fromApi = false;

      if (libApi && typeof libApi.getContents === "function") {
        fromApi = true;
        const res = await libApi.getContents({ limit: 45, offset: 0 });
        if (Array.isArray(res?.items)) rawItems = res.items;
      }
      if (rawItems.length === 0 && rootApi && typeof rootApi.getContents === "function") {
        fromApi = true;
        const res = await rootApi.getContents({ limit: 45 });
        if (Array.isArray(res?.items)) rawItems = res.items;
      }

      if (!fromApi) return reply({ ok: false, error: "no_library_api" });

      const likedEntry = {
        id: "/collection/tracks",
        href: "/collection/tracks",
        rowIndex: -1,
        title: "Liked Songs",
        subtitle: "",
        kind: "liked",
        art: "https://misc.scdn.co/liked-songs/liked-songs-640.jpg",
      };

      const collections = [];
      const seen = new Set(["/collection/tracks"]);
      const kindMap = { playlist: "playlist", album: "album", artist: "artist", show: "podcast", podcast: "podcast" };
      for (const item of rawItems) {
        if (!item || typeof item !== "object" || collections.length >= 44) continue;
        const itemType = String(item.type || "").toLowerCase();
        const kind = kindMap[itemType];
        if (!kind) continue;
        const href = uriToHref(item.uri);
        const title = String(item.name || "").trim().slice(0, 90);
        if (!href || !title || seen.has(href)) continue;
        seen.add(href);
        const rawSub = item.owner?.name || item.owner?.displayName || item.artists?.[0]?.name || "";
        collections.push({
          id: href,
          href,
          rowIndex: -1,
          title,
          subtitle: String(rawSub || "").trim().slice(0, 90),
          kind,
          art: extractLibraryCover(item.images),
        });
      }

      return reply({ ok: true, items: [likedEntry, ...collections], fromApi: true });
    } catch (e) {
      return reply({ ok: false, error: String(e?.message || e) });
    }
  }

  async function handleDirectContext() {
    let req = null;
    try {
      const raw = document.documentElement.dataset.hanCtxReq || "";
      delete document.documentElement.dataset.hanCtxReq;
      req = raw ? JSON.parse(raw) : null;
    } catch (_e) {}
    const reqId = String(req?._reqId || "");
    const reply = (obj) => {
      window.dispatchEvent(new CustomEvent("han_spotify_direct_context_result", { detail: JSON.stringify(Object.assign({}, obj, { _reqId: reqId })) }));
    };
    const href = String(req?.href || "").split("?")[0];
    const limit = Math.max(1, Math.min(300, Number(req?.limit) || 300));
    if (!href) return reply({ ok: false, error: "missing_href" });

    try {
      if (href === "/collection/tracks") {
        const libApi = getRegistryService("LibraryAPI");
        if (!libApi || typeof libApi.getTracks !== "function") {
          return reply({ ok: false, error: "no_library_tracks_api" });
        }
        const res = await libApi.getTracks({ limit, offset: 0 });
        const tracks = mapTrackItems(res?.items, limit);
        if (tracks.length === 0 && (Number(res?.totalLength) || 0) > 0) {
          return reply({ ok: false, error: "empty_library_tracks" });
        }
        return reply({
          ok: true,
          href: "/collection/tracks",
          title: "Liked Songs",
          totalCount: Number(res?.totalLength || tracks.length) || tracks.length,
          tracks,
        });
      }

      if (href.startsWith("/playlist/")) {
        const id = href.slice("/playlist/".length).split("/")[0];
        if (!id) return reply({ ok: false, error: "invalid_playlist" });
        const plApi = getRegistryService("PlaylistAPI");
        if (!plApi || typeof plApi.getContents !== "function") {
          return reply({ ok: false, error: "no_playlist_api" });
        }
        const uri = `spotify:playlist:${id}`;
        const [meta, contents] = await Promise.all([
          typeof plApi.getMetadata === "function" ? plApi.getMetadata(uri, {}).catch(() => null) : Promise.resolve(null),
          plApi.getContents(uri, { limit, offset: 0 }),
        ]);
        const tracks = mapTrackItems(contents?.items, limit);
        if (tracks.length === 0 && (Number(contents?.totalLength) || 0) > 0) {
          return reply({ ok: false, error: "empty_playlist_contents" });
        }
        return reply({
          ok: true,
          href,
          title: String(meta?.name || req?.title || "").trim().slice(0, 100),
          totalCount: Number(contents?.totalLength || tracks.length) || tracks.length,
          tracks,
        });
      }

      return reply({ ok: false, error: "unsupported_direct_context" });
    } catch (e) {
      return reply({ ok: false, error: String(e?.message || e) });
    }
  }

  window.__hanSpotifyHandlers = {
    directPlay: handleDirectPlay,
    directNav: handleDirectNav,
    directQueue: handleDirectQueue,
    directLibrary: handleDirectLibrary,
    directContext: handleDirectContext,
  };

  if (!window.__hanSpotifyServiceListenersAdded) {
    window.__hanSpotifyServiceListenersAdded = true;
    window.addEventListener("han_spotify_direct_play", () => {
      void window.__hanSpotifyHandlers?.directPlay?.();
    });
    window.addEventListener("han_spotify_direct_nav", () => {
      window.__hanSpotifyHandlers?.directNav?.();
    });
    window.addEventListener("han_spotify_direct_queue", () => {
      window.__hanSpotifyHandlers?.directQueue?.();
    });
  }
  if (!window.__hanSpotifyDirectApiListenersAdded) {
    window.__hanSpotifyDirectApiListenersAdded = true;
    window.addEventListener("han_spotify_direct_library", () => {
      void window.__hanSpotifyHandlers?.directLibrary?.();
    });
    window.addEventListener("han_spotify_direct_context", () => {
      void window.__hanSpotifyHandlers?.directContext?.();
    });
  }

  if (!window.__hanSpotifyFiberListenerAdded) {
    window.__hanSpotifyFiberListenerAdded = true;
    window.addEventListener("han_spotify_extract_fiber_tracks", () => {
      if (typeof window.__hanSpotifyDispatchFiberTracks === "function") {
        void window.__hanSpotifyDispatchFiberTracks();
      }
    });
  }

  if (!window.__hanSpotifyPendingRafs) {
    window.__hanSpotifyPendingRafs = new Map();
  }

  if (!window.__hanSpotifyCacheListenerAdded) {
    window.__hanSpotifyCacheListenerAdded = true;
    window.addEventListener("han_spotify_request_cache", () => {
      if (!(window.__hanSpotifyTrackCache instanceof Map)) return;
      for (const payload of window.__hanSpotifyTrackCache.values()) {
        window.dispatchEvent(new CustomEvent("han_spotify_api_data", { detail: payload }));
      }
    });
    const setPump = (active) => {
      window.__hanSpotifyRafPumpActive = !!active;
      if (active && window.__hanSpotifyPendingRafs instanceof Map && window.__hanSpotifyPendingRafs.size > 0) {
        const pending = Array.from(window.__hanSpotifyPendingRafs.entries());
        for (const [_id, fn] of pending) {
          setTimeout(() => fn(performance.now()), 16);
        }
      }
    };
    window.addEventListener("han_spotify_raf_pump_on", () => setPump(true));
    window.addEventListener("han_spotify_raf_pump_off", () => setPump(false));
  }

  if (!window.__hanSpotifyRafWrapped && typeof window.requestAnimationFrame === "function") {
    window.__hanSpotifyRafWrapped = true;
    const nativeRaf = window.requestAnimationFrame.bind(window);
    const nativeCancelRaf = typeof window.cancelAnimationFrame === "function" ? window.cancelAnimationFrame.bind(window) : null;
    window.requestAnimationFrame = function (cb) {
      if (typeof cb !== "function") return nativeRaf(cb);
      let done = false;
      let id = 0;
      const runOnce = (ts) => {
        if (done) return;
        done = true;
        window.__hanSpotifyPendingRafs.delete(id);
        cb(typeof ts === "number" ? ts : performance.now());
      };
      runOnce._cancel = () => {
        done = true;
        window.__hanSpotifyPendingRafs.delete(id);
      };
      id = nativeRaf(runOnce);
      window.__hanSpotifyPendingRafs.set(id, runOnce);
      if (window.__hanSpotifyRafPumpActive) {
        setTimeout(() => runOnce(performance.now()), 16);
      }
      return id;
    };
    if (nativeCancelRaf) {
      window.cancelAnimationFrame = function (id) {
        const runner = window.__hanSpotifyPendingRafs.get(id);
        if (runner && runner._cancel) runner._cancel();
        return nativeCancelRaf(id);
      };
    }
  }

  if (!window.__hanSpotifyFetchWrapped) {
    window.__hanSpotifyFetchWrapped = true;
    window.fetch = async function (...args) {
      let reqBodyText = "";
      try {
        const req = args[0];
        if (req && typeof req === "object" && typeof req.clone === "function" && (!args[1] || !args[1].body)) {
          reqBodyText = await req.clone().text().catch(() => "");
        }
      } catch (_e) {}

      const response = await origFetch.apply(this, args);
      try {
        const urlStr = typeof args[0] === "string" ? args[0] : args[0]?.url || "";
        if (!urlStr) return response;
        const parsedUrl = new URL(urlStr, location.origin);
        if (!ALLOWED_HOSTS.has(parsedUrl.hostname)) return response;

        const ctype = (response.headers.get("content-type") || "").toLowerCase();
        if (!ctype.includes("json")) return response;

        const reqMeta = parseRequestMeta(args, parsedUrl);
        if (reqBodyText && (!reqMeta.op || Object.keys(reqMeta.vars).length === 0)) {
          try {
            const parsedBody = JSON.parse(reqBodyText);
            if (!reqMeta.op && typeof parsedBody.operationName === "string") reqMeta.op = parsedBody.operationName;
            if (parsedBody.variables && typeof parsedBody.variables === "object") {
              reqMeta.vars = Object.assign({}, parsedBody.variables, reqMeta.vars);
            }
          } catch (_e) {}
        }

        response
          .clone()
          .json()
          .then((json) => {
            if (typeof window.__hanSpotifyHandleFetch === "function") {
              window.__hanSpotifyHandleFetch(parsedUrl, urlStr, reqMeta, json);
            }
          })
          .catch(() => {});
      } catch (_err) {}
      return response;
    };
  }
})();
