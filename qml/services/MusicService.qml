import QtQuick

// =============================================================================
// Aetheris 观澜 · Loran - 本地音乐服务 (MusicService)
// =============================================================================
// 架构：
// 1. 曲库扫描、元数据解析、.lrc 歌词、歌单、收藏、最近播放与插件注册均由
//    Rust 服务 `aetheris-music-service` 完成；本文件只做状态同步与播控调度。
// 2. 底层音频解码复用仓库既有 `MusicPlayerController` (libmpv)。
// 3. 默认仅启用 `local` 本地音乐源；不包含任何在线音乐登录墙、假数据或演示曲库。
// =============================================================================

QtObject {
    id: musicService

    property var shellInterface: null
    property var nativeBridge: null
    property var orchestrator: null
    property var playbackAdapter: null

    readonly property string providerId: "music.local"
    readonly property bool backendReady: playbackAdapter ? (playbackAdapter.libraryServiceReady === true) : false
    readonly property bool hasAudioOutput: playbackAdapter ? (playbackAdapter.hasAudioOutput !== false) : true

    // -------------------------------------------------------------------------
    // 信号
    // -------------------------------------------------------------------------
    signal toastRequested(string message)
    signal queueUpdated()
    signal lyricsUpdated()
    signal playerViewRequested(bool openLyrics)

    function isAudioPath(path) {
        var clean = String(path || "").trim().toLowerCase()
        if (clean.length === 0) return false
        var dot = clean.lastIndexOf(".")
        if (dot < 0) return false
        var ext = clean.slice(dot + 1)
        return ext === "mp3" || ext === "flac" || ext === "wav" || ext === "aac"
            || ext === "ogg" || ext === "m4a" || ext === "opus" || ext === "ape"
            || ext === "wma" || ext === "alac" || ext === "aiff" || ext === "dsf"
    }

    function _buildLocalTrackStub(filePath) {
        var normalized = String(filePath || "")
        for (var i = 0; i < songs.length; ++i) {
            if (songs[i] && songs[i].path === normalized)
                return songs[i]
        }
        var slash = normalized.lastIndexOf("/")
        var fileName = slash >= 0 ? normalized.slice(slash + 1) : normalized
        var dirPath = slash >= 0 ? normalized.slice(0, slash) : ""
        var dirSlash = dirPath.lastIndexOf("/")
        var folderName = dirSlash >= 0 ? dirPath.slice(dirSlash + 1) : "本地音频"
        var dot = fileName.lastIndexOf(".")
        var title = dot > 0 ? fileName.slice(0, dot) : fileName
        var ext = dot >= 0 ? fileName.slice(dot + 1).toUpperCase() : ""
        return {
            id: { provider_id: "local", item_id: "file:" + normalized },
            title: title,
            artist: "本地音频",
            album: folderName || "本地目录",
            format: ext,
            path: normalized,
            duration_ms: 0,
            artwork_uri: "",
            has_lyrics: false,
            is_favorite: false,
            status: "ok"
        }
    }

    // 统一音频播放入口：供「文件」「影视」等其他应用直接路由到本地音乐播放内核与 UI
    function playLocalFile(filePath, siblingItems, openLyricsView) {
        var target = String(filePath || "").trim()
        if (target.length === 0) return false

        var trackList = []
        var startIdx = 0
        if (siblingItems && siblingItems.length > 0) {
            for (var i = 0; i < siblingItems.length; ++i) {
                var item = siblingItems[i]
                var p = (typeof item === "string") ? item : String((item && (item.filePath || item.path)) || "")
                if (p.length === 0) continue
                if (p === target) startIdx = trackList.length
                trackList.push(_buildLocalTrackStub(p))
            }
        }
        if (trackList.length === 0) {
            trackList.push(_buildLocalTrackStub(target))
            startIdx = 0
        }

        var started = playCollection(trackList, startIdx)
        if (!started) return false

        // 异步调用 Rust local-music 服务补充真实标签、封面、采样率与时长
        if (backendReady) {
            callService("track.inspect", { path: target }, function(res) {
                if (!res || !res.ok || !res.data || !res.data.track) return
                var enriched = res.data.track
                var updatedQueue = queue.slice()
                for (var q = 0; q < updatedQueue.length; ++q) {
                    if (updatedQueue[q] && updatedQueue[q].path === target) {
                        updatedQueue[q] = enriched
                        break
                    }
                }
                queue = updatedQueue
                if (currentTrack && currentTrack.path === target) {
                    currentTrack = enriched
                    if (enriched.duration_ms && enriched.duration_ms > 0)
                        durationSec = Math.round(enriched.duration_ms / 1000)
                    loadLyricsForTrack(enriched)
                    syncWithShell()
                }
                queueUpdated()
            })
        }

        playerViewRequested(openLyricsView !== false)
        return true
    }

    // -------------------------------------------------------------------------
    // 内部 RPC 调度（转发至 Rust aetheris-music-service）
    // -------------------------------------------------------------------------
    property int _nextReqId: 1
    property var _pendingCallbacks: ({})

    function callService(method, params, callback) {
        if (!playbackAdapter || !playbackAdapter.sendLibraryRequest) {
            if (callback) callback({ ok: false, error: "本地音乐服务尚未连接" })
            return -1
        }
        var id = _nextReqId++
        if (callback) {
            var map = _pendingCallbacks
            map[id] = callback
            _pendingCallbacks = map
        }
        var payload = "{}"
        try {
            payload = JSON.stringify(params || {})
        } catch (e) {
            payload = "{}"
        }
        playbackAdapter.sendLibraryRequest(id, method, payload)
        return id
    }

    function handleServiceResponse(requestId, responseJson) {
        var parsed = null
        try {
            parsed = JSON.parse(responseJson)
        } catch (e) {
            parsed = { ok: false, error: "无法解析本地音乐服务响应" }
        }
        var cb = _pendingCallbacks[requestId]
        if (cb) {
            delete _pendingCallbacks[requestId]
            cb(parsed)
        }
    }

    // -------------------------------------------------------------------------
    // 曲库状态（全部来自 Rust 服务真实索引）
    // -------------------------------------------------------------------------
    property var directories: []
    property var songs: []
    property var albums: []
    property var artists: []
    property var folders: []
    property var favorites: []
    property var recentTracks: []
    property var playlists: []
    property var warnings: []
    property var providers: []
    property var mountPoints: []
    property var dirListing: ({ current: "", parent: null, entries: [], error: null })
    property bool dirListingLoading: false

    property bool scanning: false
    property bool libraryLoaded: false
    property string lastScanSummary: ""
    property string lastError: ""

    // 兼容别名
    readonly property var tracks: songs
    readonly property var songsView: songs
    readonly property var albumsView: albums
    readonly property var artistsView: artists
    readonly property var playlistsView: playlists
    readonly property bool hasLibrary: songs.length > 0

    // 详情钻取
    property string detailKind: "" // "" | "album" | "artist" | "folder" | "playlist"
    property string detailId: ""
    property string detailTitle: ""
    property string detailSubtitle: ""
    property string detailArtwork: ""
    property var detailTracks: []
    property bool detailLoading: false

    // 搜索
    property string searchQuery: ""
    property bool searchLoading: false
    property var searchResults: ({ tracks: [], albums: [], artists: [], playlists: [] })
    readonly property int searchResultCount: searchResults && searchResults.tracks
        ? searchResults.tracks.length + (searchResults.albums ? searchResults.albums.length : 0)
          + (searchResults.artists ? searchResults.artists.length : 0)
          + (searchResults.playlists ? searchResults.playlists.length : 0)
        : 0

    // -------------------------------------------------------------------------
    // 播放状态
    // -------------------------------------------------------------------------
    property string playbackState: "idle" // idle | playing | paused | stopped
    readonly property bool isPlaying: playbackState === "playing"

    property var currentTrack: null
    property int positionSec: 0
    property int positionMs: 0
    property int durationSec: 0
    readonly property real progress: durationSec > 0
        ? Math.max(0.0, Math.min(1.0, positionSec / durationSec))
        : 0.0

    property int volume: 72
    property int volumeBeforeMute: 72
    property bool muted: false
    property bool shuffleEnabled: false
    property string repeatMode: "off" // off | all | one

    property var queue: []
    property int queueIndex: -1

    // 当前歌词
    property var currentLyrics: null
    property int activeLyricIndex: -1
    readonly property bool hasLyricsLines: currentLyrics !== null
        && currentLyrics.has_synced === true
        && currentLyrics.lines
        && currentLyrics.lines.length > 0

    readonly property string currentTitle: currentTrack ? (currentTrack.title || "未命名曲目") : ""
    readonly property string currentArtist: currentTrack ? (currentTrack.artist || "未知艺术家") : ""
    readonly property string currentAlbum: currentTrack ? (currentTrack.album || "未知专辑") : ""
    readonly property string currentFormat: currentTrack ? (currentTrack.format || "") : ""
    readonly property string currentArtwork: currentTrack ? (currentTrack.artwork_uri || "") : ""
    readonly property string currentQualityLabel: {
        if (!currentTrack) return ""
        var parts = []
        if (currentTrack.format) parts.push(currentTrack.format)
        if (currentTrack.sample_rate) parts.push((currentTrack.sample_rate / 1000).toFixed(currentTrack.sample_rate % 1000 === 0 ? 0 : 1) + " kHz")
        if (currentTrack.bit_depth) parts.push(currentTrack.bit_depth + " bit")
        else if (currentTrack.bitrate_kbps) parts.push(currentTrack.bitrate_kbps + " kbps")
        return parts.join(" · ")
    }

    readonly property string formattedPosition: formatTime(positionSec)
    readonly property string formattedDuration: formatTime(durationSec)
    readonly property string repeatLabel: repeatMode === "one" ? "单曲循环"
        : (repeatMode === "all" ? "列表循环" : "顺序播放")
    readonly property string shuffleLabel: shuffleEnabled ? "随机播放" : "顺序播放"
    readonly property string queueSummary: queue.length > 0
        ? (queue.length + " 首 · " + (Math.max(0, queueIndex) + 1) + "/" + queue.length)
        : "播放队列为空"

    // -------------------------------------------------------------------------
    // 快照应用
    // -------------------------------------------------------------------------
    function applySnapshot(snap) {
        if (!snap) return
        directories = snap.directories || []
        songs = snap.tracks || []
        albums = snap.albums || []
        artists = snap.artists || []
        folders = snap.folders || []
        favorites = snap.favorites || []
        recentTracks = snap.recent || []
        playlists = snap.playlists || []
        warnings = snap.warnings || []
        if (snap.providers) providers = snap.providers

        // 仅在尚未建立当前播放队列时恢复上次持久化队列
        if (snap.queue && queue.length === 0 && snap.queue.tracks && snap.queue.tracks.length > 0) {
            queue = snap.queue.tracks
            queueIndex = snap.queue.current_index !== undefined ? Number(snap.queue.current_index) : 0
            shuffleEnabled = snap.queue.shuffle === true
            repeatMode = snap.queue.repeat_mode || "off"
            if (queueIndex >= 0 && queueIndex < queue.length && !currentTrack) {
                currentTrack = queue[queueIndex]
                durationSec = Math.round((currentTrack.duration_ms || 0) / 1000)
                loadLyricsForTrack(currentTrack)
            }
            queueUpdated()
        }

        // 同步 currentTrack 的收藏态
        if (currentTrack && currentTrack.id) {
            var curItemId = currentTrack.id.item_id
            for (var i = 0; i < songs.length; ++i) {
                if (songs[i].id && songs[i].id.item_id === curItemId) {
                    currentTrack = songs[i]
                    break
                }
            }
        }

        libraryLoaded = true
        lastError = ""
        syncWithShell()
    }

    function refreshMounts() {
        if (!backendReady) {
            mountPoints = []
            return
        }
        callService("fs.mounts", {}, function(res) {
            if (res && res.ok && res.data && res.data.mounts) {
                mountPoints = res.data.mounts
            } else {
                mountPoints = []
            }
        })
    }

    function listDirectory(path) {
        if (!backendReady) {
            dirListing = { current: "", parent: null, entries: [], error: "本地音乐服务尚未连接" }
            return
        }
        dirListingLoading = true
        callService("fs.list_dir", { path: String(path || "") }, function(res) {
            dirListingLoading = false
            if (res && res.ok && res.data) {
                dirListing = res.data
            } else {
                dirListing = { current: String(path || ""), parent: null, entries: [], error: (res && res.error) ? res.error : "读取目录失败" }
            }
        })
    }

    function refreshLibrary() {
        if (!backendReady) {
            libraryLoaded = true
            syncWithShell()
            return
        }
        callService("library.snapshot", {}, function(res) {
            if (res && res.ok && res.data) {
                applySnapshot(res.data)
            } else {
                lastError = (res && res.error) ? res.error : "读取本地音乐库失败"
            }
        })
    }

    function addDirectory(path) {
        var clean = String(path || "").trim()
        if (clean.length === 0) {
            notify("请输入有效的本地目录路径")
            return false
        }
        scanning = true
        lastError = ""
        callService("library.add_directory", { path: clean }, function(res) {
            scanning = false
            if (res && res.ok && res.data) {
                applySnapshot(res.data.snapshot)
                var report = res.data.report
                var msg = "已添加目录并索引 " + (report ? report.total_tracks : songs.length) + " 首音频"
                if (report && report.corrupt_count > 0)
                    msg += "（发现 " + report.corrupt_count + " 个异常文件）"
                lastScanSummary = msg
                notify(msg)
            } else {
                lastError = (res && res.error) ? res.error : "添加目录失败"
                notify(lastError)
            }
        })
        return true
    }

    function removeDirectory(path) {
        scanning = true
        callService("library.remove_directory", { path: String(path || "") }, function(res) {
            scanning = false
            if (res && res.ok && res.data) {
                applySnapshot(res.data.snapshot)
                notify("已移除目录并更新索引")
            } else {
                notify((res && res.error) ? res.error : "移除目录失败")
            }
        })
    }

    function rescanLibrary() {
        if (!backendReady) {
            notify("本地音乐服务尚未连接")
            return
        }
        if (directories.length === 0) {
            notify("请先添加本地音乐目录")
            return
        }
        scanning = true
        lastError = ""
        callService("library.scan", {}, function(res) {
            scanning = false
            if (res && res.ok && res.data) {
                applySnapshot(res.data.snapshot)
                var report = res.data.report
                var msg = "扫描完成：" + (report ? report.total_tracks : songs.length) + " 首曲目"
                if (report && report.corrupt_count > 0)
                    msg += "，" + report.corrupt_count + " 个异常"
                if (report && report.warnings && report.warnings.length > 0)
                    msg += "，" + report.warnings.length + " 条目录提示"
                lastScanSummary = msg
                notify(msg)
            } else {
                lastError = (res && res.error) ? res.error : "扫描失败"
                notify(lastError)
            }
        })
    }

    // -------------------------------------------------------------------------
    // 详情钻取
    // -------------------------------------------------------------------------
    function openCollection(kind, item) {
        if (!item) return
        detailKind = kind
        detailId = item.id || ""
        detailTitle = item.title || ""
        detailSubtitle = item.subtitle || ""
        detailArtwork = item.artwork_uri || ""
        detailTracks = []
        detailLoading = true
        callService("library.browse", { kind: kind, parent_id: detailId, limit: 1000 }, function(res) {
            detailLoading = false
            if (res && res.ok && res.data) {
                detailTracks = res.data.tracks || []
            } else {
                detailTracks = []
                notify((res && res.error) ? res.error : "读取列表失败")
            }
        })
    }

    function closeDetail() {
        detailKind = ""
        detailId = ""
        detailTitle = ""
        detailSubtitle = ""
        detailArtwork = ""
        detailTracks = []
        detailLoading = false
    }

    // -------------------------------------------------------------------------
    // 搜索（纯本地）
    // -------------------------------------------------------------------------
    function searchLocal(term) {
        var keyword = String(term || "").trim()
        searchQuery = keyword
        if (keyword.length === 0) {
            searchResults = { tracks: [], albums: [], artists: [], playlists: [] }
            searchLoading = false
            return
        }
        searchLoading = true
        callService("library.search", { query: keyword, limit: 40 }, function(res) {
            searchLoading = false
            if (res && res.ok && res.data) {
                searchResults = res.data
            } else {
                searchResults = { tracks: [], albums: [], artists: [], playlists: [] }
            }
        })
    }

    // -------------------------------------------------------------------------
    // 收藏 / 歌单
    // -------------------------------------------------------------------------
    function trackItemId(track) {
        if (!track) return ""
        if (track.id && track.id.item_id) return String(track.id.item_id)
        if (track.trackId) return String(track.trackId)
        return ""
    }

    function toggleFavorite(track) {
        var tid = trackItemId(track || currentTrack)
        if (!tid) return
        callService("favorites.toggle", { track_id: tid }, function(res) {
            if (res && res.ok && res.data) {
                applySnapshot(res.data.snapshot)
                notify(res.data.is_favorite ? "已加入收藏" : "已取消收藏")
            } else {
                notify((res && res.error) ? res.error : "操作失败")
            }
        })
    }

    function createPlaylist(name) {
        var clean = String(name || "").trim()
        if (clean.length === 0) {
            notify("请输入歌单名称")
            return
        }
        callService("playlists.create", { name: clean }, function(res) {
            if (res && res.ok && res.data) {
                applySnapshot(res.data.snapshot)
                notify("已创建歌单：" + clean)
            } else {
                notify((res && res.error) ? res.error : "创建歌单失败")
            }
        })
    }

    function deletePlaylist(playlistId) {
        callService("playlists.delete", { id: String(playlistId || "") }, function(res) {
            if (res && res.ok && res.data) {
                applySnapshot(res.data.snapshot)
                if (detailKind === "playlist" && detailId === playlistId) closeDetail()
                notify("已删除歌单")
            } else {
                notify((res && res.error) ? res.error : "删除歌单失败")
            }
        })
    }

    function addTrackToPlaylist(playlistId, track) {
        var tid = trackItemId(track)
        if (!tid) return
        callService("playlists.add_track", { playlist_id: String(playlistId), track_id: tid }, function(res) {
            if (res && res.ok && res.data) {
                applySnapshot(res.data.snapshot)
                notify("已添加到歌单")
            } else {
                notify((res && res.error) ? res.error : "添加失败")
            }
        })
    }

    function removeTrackFromPlaylist(playlistId, track) {
        var tid = trackItemId(track)
        if (!tid) return
        callService("playlists.remove_track", { playlist_id: String(playlistId), track_id: tid }, function(res) {
            if (res && res.ok && res.data) {
                applySnapshot(res.data.snapshot)
                if (detailKind === "playlist" && detailId === playlistId) {
                    openCollection("playlist", { id: detailId, title: detailTitle, subtitle: detailSubtitle })
                }
                notify("已从歌单移除")
            } else {
                notify((res && res.error) ? res.error : "移除失败")
            }
        })
    }

    // -------------------------------------------------------------------------
    // 歌词
    // -------------------------------------------------------------------------
    function loadLyricsForTrack(track) {
        currentLyrics = null
        activeLyricIndex = -1
        lyricsUpdated()
        if (!track || !track.path) return
        callService("lyrics.get", { path: track.path, track_id: trackItemId(track) }, function(res) {
            if (res && res.ok && res.data && res.data.lyrics) {
                currentLyrics = res.data.lyrics
                updateActiveLyric(positionMs)
                lyricsUpdated()
            }
        })
    }

    function updateActiveLyric(posMs) {
        if (!hasLyricsLines) {
            activeLyricIndex = -1
            return
        }
        var lines = currentLyrics.lines
        var idx = -1
        for (var i = 0; i < lines.length; ++i) {
            if (lines[i].time_ms <= posMs) idx = i
            else break
        }
        if (idx !== activeLyricIndex) activeLyricIndex = idx
    }

    // -------------------------------------------------------------------------
    // 播放队列持久化与控制
    // -------------------------------------------------------------------------
    function persistQueue() {
        var ids = []
        for (var i = 0; i < queue.length; ++i) {
            var id = trackItemId(queue[i])
            if (id) ids.push(id)
        }
        callService("queue.save", {
            track_ids: ids,
            current_index: queueIndex,
            shuffle: shuffleEnabled,
            repeat_mode: repeatMode
        }, null)
    }

    function playTrack(track) {
        if (!track) return false
        return playCollection([track], 0)
    }

    function playCollection(trackList, startIndex) {
        if (!trackList || trackList.length === 0) {
            notify("当前列表没有可播放曲目")
            return false
        }
        var target = Math.max(0, Math.min(trackList.length - 1, Number(startIndex) || 0))
        var chosen = trackList[target]
        if (chosen.status === "corrupt" || chosen.status === "unreadable") {
            notify("该音频文件已损坏或无法读取：" + (chosen.error_message || chosen.title))
            return false
        }
        var playable = []
        var skipped = 0
        var newTarget = 0
        for (var i = 0; i < trackList.length; ++i) {
            var item = trackList[i]
            if (item && (item.status === "corrupt" || item.status === "unreadable")) {
                skipped++
                continue
            }
            if (i === target) newTarget = playable.length
            playable.push(item)
        }
        if (playable.length === 0) {
            notify("当前列表没有可播放的正常音频文件")
            return false
        }
        queue = playable
        queueIndex = newTarget
        startTrack(playable[newTarget])
        if (skipped > 0)
            notify("已跳过 " + skipped + " 个损坏或不可读文件")
        queueUpdated()
        persistQueue()
        return true
    }

    function startTrack(track) {
        if (!track) return
        currentTrack = track
        positionSec = 0
        positionMs = 0
        durationSec = Math.round((track.duration_ms || 0) / 1000)
        playbackState = "playing"
        lastError = ""
        loadLyricsForTrack(track)

        if (orchestrator)
            orchestrator.notifyUserPlaybackIntent(providerId)

        if (playbackAdapter) {
            playbackAdapter.load(track)
            playbackAdapter.play()
        }

        var tid = trackItemId(track)
        if (tid) {
            callService("recent.record", { track_id: tid }, function(res) {
                if (res && res.ok && res.data && res.data.snapshot) {
                    recentTracks = res.data.snapshot.recent || []
                }
            })
        }
        syncWithShell()
    }

    function playQueueIndex(index) {
        var target = Number(index)
        if (isNaN(target) || target < 0 || target >= queue.length) return false
        queueIndex = target
        startTrack(queue[target])
        persistQueue()
        return true
    }

    function removeFromQueue(index) {
        var idx = Number(index)
        if (isNaN(idx) || idx < 0 || idx >= queue.length) return
        var copy = queue.slice()
        copy.splice(idx, 1)
        queue = copy
        if (queue.length === 0) {
            queueIndex = -1
            stop()
        } else if (idx < queueIndex) {
            queueIndex -= 1
        } else if (idx === queueIndex) {
            queueIndex = Math.min(queueIndex, queue.length - 1)
        }
        queueUpdated()
        persistQueue()
    }

    function clearQueue() {
        queue = []
        queueIndex = -1
        stop()
        queueUpdated()
        persistQueue()
    }

    function play() {
        if (!currentTrack) {
            if (queue.length > 0) return playQueueIndex(Math.max(0, queueIndex))
            if (songs.length > 0) return playCollection(songs, 0)
            notify("本地音乐库为空，请先添加目录")
            return false
        }
        playbackState = "playing"
        if (playbackAdapter) playbackAdapter.play()
        if (orchestrator) orchestrator.notifyUserPlaybackIntent(providerId)
        syncWithShell()
        return true
    }

    function pause() {
        if (!currentTrack) return false
        playbackState = "paused"
        if (playbackAdapter) playbackAdapter.pause()
        syncWithShell()
        return true
    }

    function stop() {
        playbackState = "stopped"
        positionSec = 0
        positionMs = 0
        if (playbackAdapter) playbackAdapter.stop()
        syncWithShell()
    }

    function togglePlayPause() {
        return playbackState === "playing" ? pause() : play()
    }

    function next(fromAutoEnd) {
        if (queue.length === 0) {
            notify("播放队列为空")
            return false
        }
        if (fromAutoEnd && repeatMode === "one") {
            startTrack(queue[Math.max(0, queueIndex)])
            return true
        }
        var nextIdx = queueIndex + 1
        if (shuffleEnabled && queue.length > 1) {
            var candidate = queueIndex
            var guard = 0
            while (candidate === queueIndex && guard < 12) {
                candidate = Math.floor(Math.random() * queue.length)
                guard++
            }
            nextIdx = candidate
        } else if (nextIdx >= queue.length) {
            if (repeatMode === "all" || !fromAutoEnd) {
                nextIdx = 0
            } else {
                playbackState = "stopped"
                positionSec = 0
                positionMs = 0
                syncWithShell()
                return false
            }
        }
        return playQueueIndex(nextIdx)
    }

    function previous() {
        if (queue.length === 0) {
            notify("播放队列为空")
            return false
        }
        if (positionSec > 3) {
            seekTo(0)
            return true
        }
        var prevIdx = queueIndex - 1
        if (prevIdx < 0) prevIdx = queue.length - 1
        return playQueueIndex(prevIdx)
    }

    function seekTo(seconds) {
        var maxSec = durationSec > 0 ? durationSec : Math.max(0, Number(seconds) || 0)
        var target = Math.max(0, Math.min(maxSec, Math.round(Number(seconds) || 0)))
        positionSec = target
        positionMs = target * 1000
        updateActiveLyric(positionMs)
        if (playbackAdapter) playbackAdapter.seek(target)
        return positionSec
    }

    function seekBy(deltaSeconds) {
        return seekTo(positionSec + (Number(deltaSeconds) || 0))
    }

    function setVolume(value) {
        volume = Math.max(0, Math.min(100, Math.round(Number(value) || 0)))
        if (volume > 0) {
            volumeBeforeMute = volume
            muted = false
        }
        if (playbackAdapter) playbackAdapter.setVolume(volume)
    }

    function toggleMute() {
        if (!muted) {
            volumeBeforeMute = Math.max(1, volume)
            muted = true
            if (playbackAdapter) playbackAdapter.setMuted(true)
        } else {
            muted = false
            volume = Math.max(1, volumeBeforeMute)
            if (playbackAdapter) {
                playbackAdapter.setMuted(false)
                playbackAdapter.setVolume(volume)
            }
        }
    }

    function toggleShuffle() {
        shuffleEnabled = !shuffleEnabled
        persistQueue()
        notify(shuffleEnabled ? "已开启随机播放" : "已切换为顺序播放")
    }

    function cycleRepeat() {
        repeatMode = repeatMode === "off" ? "all" : (repeatMode === "all" ? "one" : "off")
        persistQueue()
        notify("循环模式：" + repeatLabel)
    }

    // -------------------------------------------------------------------------
    // Shell 联动
    // -------------------------------------------------------------------------
    function syncWithShell() {
        if (!shellInterface) return
        var title = currentTrack ? currentTitle : "本地音乐"
        var tags = []
        if (currentTrack) {
            tags.push(playbackState === "playing" ? "正在播放" : "已暂停")
            if (currentFormat) tags.push(currentFormat)
            if (currentArtist) tags.push(currentArtist)
        } else {
            tags = ["本地音乐", songs.length > 0 ? (songs.length + " 首曲目") : "空音乐库", "歌词同步"]
        }
        var description = currentTrack
            ? (currentAlbum + " · " + currentArtist)
            : (songs.length > 0
                ? "本地音频索引已就绪，支持专辑、艺术家、文件夹、歌单与 .lrc 歌词"
                : "添加本地音乐目录即可扫描并播放音频文件")
        shellInterface.updateShelf("music", title, tags, description,
                                   currentTrack ? "打开本地音乐" : "进入音乐", "music:open")
    }

    function notify(message) {
        if (!message) return
        if (shellInterface) shellInterface.showToast(message)
        else toastRequested(message)
    }

    function formatTime(seconds) {
        var total = Math.max(0, Math.round(Number(seconds) || 0))
        var h = Math.floor(total / 3600)
        var m = Math.floor((total % 3600) / 60)
        var s = total % 60
        var mm = (m < 10 ? "0" : "") + m
        var ss = (s < 10 ? "0" : "") + s
        if (h > 0) return ((h < 10 ? "0" : "") + h) + ":" + mm + ":" + ss
        return mm + ":" + ss
    }

    // -------------------------------------------------------------------------
    // 绑定 libmpv 与 Rust 服务信号
    // -------------------------------------------------------------------------
    property var adapterConnections: Connections {
        target: musicService.playbackAdapter
        ignoreUnknownSignals: true

        function onLibraryResponse(requestId, responseJson) {
            musicService.handleServiceResponse(requestId, responseJson)
        }

        function onLibraryServiceReadyChanged() {
            if (musicService.playbackAdapter && musicService.playbackAdapter.libraryServiceReady)
                musicService.refreshLibrary()
        }

        function onPositionChanged() {
            if (!musicService.playbackAdapter) return
            musicService.positionSec = Number(musicService.playbackAdapter.positionSec) || 0
        }

        function onPositionMsChanged() {
            if (!musicService.playbackAdapter) return
            var ms = Number(musicService.playbackAdapter.positionMs) || 0
            musicService.positionMs = ms
            musicService.updateActiveLyric(ms)
        }

        function onDurationChanged() {
            if (!musicService.playbackAdapter) return
            var d = Number(musicService.playbackAdapter.durationSec) || 0
            if (d > 0) musicService.durationSec = d
        }

        function onPlaybackEnded() {
            musicService.next(true)
        }

        function onErrorOccurred(message) {
            if (message) {
                musicService.lastError = message
                musicService.notify(message)
            }
        }
    }

    onPlaybackAdapterChanged: {
        if (playbackAdapter) refreshLibrary()
        syncWithShell()
    }

    Component.onCompleted: {
        if (playbackAdapter) refreshLibrary()
        syncWithShell()
    }
}
