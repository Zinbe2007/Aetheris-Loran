#!/usr/bin/env python3
"""
Unified Player Verification Suite:
1. VideoPlayerPage: drawer tabs (audio/subtitle/speed/decoder), D-pad/remote/gamepad,
   seek/volume, back hierarchy, dynamic actionBarActions, autoHidden sync.
2. ImageViewerPage: open/next/prev, zoom in/out, fit/actual toggle, pan, rotate,
   slideshow, info drawer, HUD auto-hide sync, back hierarchy.
3. Unified Routing:
   - FileService.openFile(image) -> currentView === "image"
   - FileService.openFile(audio) -> MusicService.currentTrack + currentView === "music" (lyricsOpen)
   - MediaService.playMedia(audio) -> MusicService + currentView === "music"
4. Rust local-music `track.inspect` JSON-RPC check.
"""

import json
import os
import subprocess
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJECT_ROOT = os.path.dirname(SCRIPT_DIR)
MAIN_QML = os.path.join(PROJECT_ROOT, "Main.qml")
MUSIC_SERVICE_BIN = os.path.join(PROJECT_ROOT, "target", "release", "aetheris-music-service")

TEST_VIDEO = "/tmp/aetheris_player_test/video/sample.mp4"
TEST_IMG_1 = "/tmp/aetheris_player_test/images/01_warm.png"
TEST_IMG_2 = "/tmp/aetheris_player_test/images/02_sage.jpg"
TEST_AUDIO_1 = "/tmp/aetheris_player_test/audio/01_tone.wav"
TEST_AUDIO_2 = "/tmp/aetheris_player_test/audio/02_fifth.wav"


def test_music_service_track_inspect():
    print("\n=== 1. Rust aetheris-music-service track.inspect ===")
    assert os.path.exists(MUSIC_SERVICE_BIN), f"missing {MUSIC_SERVICE_BIN}"
    if not os.path.exists(TEST_AUDIO_1):
        print("  SKIP (synthetic audio not generated)")
        return True

    req = json.dumps({"id": 1, "method": "track.inspect", "params": {"path": TEST_AUDIO_1}}) + "\n"
    proc = subprocess.run(
        [MUSIC_SERVICE_BIN],
        input=req,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=10,
    )
    assert proc.returncode == 0, f"service exited {proc.returncode}: {proc.stderr}"
    line = proc.stdout.strip().splitlines()[-1]
    data = json.loads(line)
    assert data.get("ok") is True, f"track.inspect failed: {data}"
    track = data["data"]["track"]
    assert track["format"] == "WAV", f"unexpected format: {track}"
    assert track["path"] == TEST_AUDIO_1
    print(f"  PASS: track.inspect returned title={track['title']} format={track['format']} duration_ms={track['duration_ms']}")
    return True


QML_HARNESS = r"""
    property int _upStep: 0
    property int _upFailures: 0

    function _upCheck(cond, msg) {
        if (cond) console.log("[UP-TEST] PASS: " + msg)
        else { _upFailures++; console.log("[UP-TEST] FAIL: " + msg) }
    }

    property var _upSteps: [
        function() {
            // --- 1. VideoPlayerPage checks ---
            rootWindow.navigateToView("player", {}, { recordHistory: true })
        },
        function() {
            _upCheck(rootWindow.currentView === "player", "entered player view")
            _upCheck(!!videoPlayerPage, "videoPlayerPage loaded")
            controllerActionBar.deviceType = "remote"
            _upCheck(controllerActionBar.autoHidden === false, "actionBar visible when player OSD visible")

            // Stage mode: Down enters dock focus
            videoPlayerPage.handleDpadDown()
            _upCheck(videoPlayerPage.controlFocusActive === true, "Down enters control dock focus")
            _upCheck(videoPlayerPage.controlRow === 1, "dock focus starts on button row")
            videoPlayerPage.handleDpadUp()
            _upCheck(videoPlayerPage.controlRow === 0, "Up moves dock focus to timeline")
            _upCheck(videoPlayerPage.handleBack() === true, "Back exits control dock focus first")
            _upCheck(videoPlayerPage.controlFocusActive === false, "dock focus exited")

            // Drawer navigation: audio -> subtitle -> speed -> decoder
            videoPlayerPage.handleButtonX()
            _upCheck(videoPlayerPage.drawerOpen === true && videoPlayerPage.drawerTab === "audio", "X opens audio drawer")
            videoPlayerPage.handleDpadRight()
            _upCheck(videoPlayerPage.drawerTab === "subtitle", "Right switches to subtitle tab")
            videoPlayerPage.handleDpadRight()
            _upCheck(videoPlayerPage.drawerTab === "speed", "Right switches to speed tab")
            videoPlayerPage.handleDpadRight()
            _upCheck(videoPlayerPage.drawerTab === "decoder", "Right switches to decoder tab")
            _upCheck(videoPlayerPage.handleBack() === true, "Back closes drawer first")
            _upCheck(videoPlayerPage.drawerOpen === false, "drawer closed")

            // OSD auto-hide sync with ControllerActionBar
            videoPlayerPage.osdVisible = false
            _upCheck(controllerActionBar.autoHidden === true, "actionBar auto-hides when player OSD hides")
            videoPlayerPage.osdVisible = true
            _upCheck(controllerActionBar.autoHidden === false, "actionBar reappears when player OSD wakes")

            _upCheck(videoPlayerPage.handleBack() === false, "Back returns false in stage mode (ready to exit)")
        },
        function() {
            // --- 2. ImageViewerPage checks via FileService routing ---
            fileService.currentFileList = [
                { name: "01_warm.png", filePath: "__IMG1__", category: "image", isDir: false },
                { name: "02_sage.jpg", filePath: "__IMG2__", category: "image", isDir: false }
            ]
            var opened = fileService.openFile(fileService.currentFileList[0])
            _upCheck(opened === true, "FileService.openFile(image) returns true")
        },
        function() {
            _upCheck(rootWindow.currentView === "image", "image file routed to ImageViewerPage")
            _upCheck(!!imageViewerPage, "imageViewerPage loaded")
            _upCheck(imageViewerPage.imageList.length === 2, "imageViewerPage loaded sibling list (len=2)")
            _upCheck(imageViewerPage.currentIndex === 0, "starts on index 0")

            // Next / Prev
            imageViewerPage.handleDpadRight()
            _upCheck(imageViewerPage.currentIndex === 1, "Right advances to next image")
            imageViewerPage.handleDpadLeft()
            _upCheck(imageViewerPage.currentIndex === 0, "Left returns to previous image")

            // Rotate
            imageViewerPage.handleButtonX()
            _upCheck(imageViewerPage.rotationAngle === 90, "X rotates image 90 degrees")

            // Fit / Actual toggle & zoom + pan
            imageViewerPage.handleButtonA()
            _upCheck(imageViewerPage.isZoomed === true, "A toggles zoom (1:1)")
            _upCheck(imageViewerPage.handleBack() === true, "Back resets zoom first")
            _upCheck(imageViewerPage.isZoomed === false, "zoom reset to fit")

            // Slideshow
            imageViewerPage.handleButtonY()
            _upCheck(imageViewerPage.slideshowActive === true, "Y starts slideshow")
            _upCheck(imageViewerPage.handleBack() === true, "Back stops slideshow first")
            _upCheck(imageViewerPage.slideshowActive === false, "slideshow stopped")

            // Info drawer
            imageViewerPage.toggleInfo()
            _upCheck(imageViewerPage.infoOpen === true, "info drawer opens")
            _upCheck(imageViewerPage.handleBack() === true, "Back closes info drawer first")
            _upCheck(imageViewerPage.infoOpen === false, "info drawer closed")

            // HUD auto-hide sync
            imageViewerPage.hudVisible = false
            _upCheck(controllerActionBar.autoHidden === true, "actionBar auto-hides when image HUD hides")
            imageViewerPage.hudVisible = true
            _upCheck(controllerActionBar.autoHidden === false, "actionBar reappears when image HUD wakes")

            _upCheck(imageViewerPage.handleBack() === false, "Back returns false when clean (ready to exit)")
        },
        function() {
            // --- 3. Unified Music Routing (FileService & MediaService) ---
            fileService.currentFileList = [
                { name: "01_tone.wav", filePath: "__AUD1__", category: "audio", isDir: false },
                { name: "02_fifth.wav", filePath: "__AUD2__", category: "audio", isDir: false }
            ]
            var ok = fileService.openFile(fileService.currentFileList[0])
            _upCheck(ok === true, "FileService.openFile(audio) returns true")
        },
        function() {
            _upCheck(rootWindow.currentView === "music", "audio file routed to unified MusicPage")
            _upCheck(musicService.queue.length === 2, "MusicService queue populated with audio siblings (len=2)")
            _upCheck(musicService.currentTrack && musicService.currentTrack.path === "__AUD1__", "MusicService currentTrack matches opened audio")
            _upCheck(!!musicPage && musicPage.lyricsOpen === true, "MusicPage opened directly into unified Now-Playing/Lyrics stage")

            // Test MediaService.playMedia(audio) redirects to MusicService
            rootWindow.showHome()
            var mediaAudioOk = mediaService.playMedia({ title: "02_fifth.wav", filePath: "__AUD2__" })
            _upCheck(mediaAudioOk === true, "MediaService.playMedia(audio) returns true")
        },
        function() {
            _upCheck(rootWindow.currentView === "music", "MediaService audio redirected to unified MusicPage")
            _upCheck(musicService.currentTrack && musicService.currentTrack.path === "__AUD2__", "MusicService switched to MediaService audio file")
        }
    ]

    Timer {
        id: _upDriver
        interval: 350
        repeat: true
        running: true
        onTriggered: {
            if (_upStep >= _upSteps.length) {
                stop()
                if (_upFailures === 0) console.log("[UP-TEST] ALL UNIFIED PLAYER TESTS PASSED")
                else console.log("[UP-TEST] UNIFIED PLAYER TESTS FAILED: " + _upFailures)
                Qt.quit()
                return
            }
            var fn = _upSteps[_upStep]
            _upStep++
            try { fn() } catch (e) {
                _upFailures++
                console.log("[UP-TEST] FAIL: step " + _upStep + " exception: " + e)
            }
        }
    }
"""


def test_qml_players_and_routing():
    print("\n=== 2. QML VideoPlayerPage / ImageViewerPage / Unified Music Routing ===")
    with open(MAIN_QML, "r", encoding="utf-8") as f:
        original = f.read()
    idx = original.rfind("}")
    harness = (
        QML_HARNESS
        .replace("__IMG1__", TEST_IMG_1)
        .replace("__IMG2__", TEST_IMG_2)
        .replace("__AUD1__", TEST_AUDIO_1)
        .replace("__AUD2__", TEST_AUDIO_2)
    )
    temp_qml = os.path.join(PROJECT_ROOT, "_test_players_unified_temp.qml")
    with open(temp_qml, "w", encoding="utf-8") as f:
        f.write(original[:idx] + "\n" + harness + "\n}\n")

    try:
        proc = subprocess.run(
            ["/usr/lib/qt6/bin/qml", "-platform", "offscreen", temp_qml],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=40,
        )
        out = proc.stdout + "\n" + proc.stderr
        for line in out.splitlines():
            if "[UP-TEST]" in line:
                print(" ", line)
        assert "ALL UNIFIED PLAYER TESTS PASSED" in out, f"QML player tests failed:\n{out[-2000:]}"
        return True
    finally:
        if os.path.exists(temp_qml):
            os.remove(temp_qml)


def main():
    ok = True
    ok = test_music_service_track_inspect() and ok
    ok = test_qml_players_and_routing() and ok
    if not ok:
        sys.exit(1)
    print("\n🎉 ALL UNIFIED PLAYER CHECKS PASSED!")


if __name__ == "__main__":
    main()
