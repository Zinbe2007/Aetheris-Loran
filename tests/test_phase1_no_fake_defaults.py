#!/usr/bin/env python3
"""Phase 1: 假功能回归守卫。

扫描关键源码，禁止 Phase 1 已清理的硬编码演示数据重新出现。
这是静态守卫，不能替代真实服务测试。
"""
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

CHECKS = [
    ("src/media/media_engine.cpp", ["initDefaultLibrary", "Interstellar.2014", "Dune.Part.Two.2024"]),
    ("src/media/media_scraper.cpp", ["rating = 8.5", "豆瓣精选条目", "populateDoubanMetadata"]),
    ("qml/services/MediaService.qml", ["fallbackMediaLibrary", "fallbackPreviewClips", "Interstellar.mkv"]),
    ("qml/models/AppModel.qml", ["50+ 应用", "heroTitle: \"星际穿越\""]),
    ("qml/components/TopBar.qml", ["晴 22"]),
    ("src/system_service.cpp", ["114.114.114.114 / 8.8.8.8", "192.168.1.1", "Aetheris-LivingRoom-5G"]),
    ("qml/services/WeatherService.qml", ["Number(WeatherLatitude)", "Number(WeatherLongitude)",
                                          "晴 22"]),
    # 文件管理不得再用虚构 SSD/USB/NAS 或演示文件冒充真实存储。
    ("qml/services/FileService.qml", ["Sandisk4K", "aetheris_nas", "generateFallbackFiles",
                                      "Interstellar.mkv", "/home/zinbe"]),
    ("qml/pages/MediaCenterPage.qml", ["/home/zinbe/Videos"]),
]


def main():
    ok = True
    for rel, banned in CHECKS:
        path = os.path.join(ROOT, rel)
        if not os.path.exists(path):
            print(f"FAIL: missing {rel}")
            ok = False
            continue
        text = open(path, encoding="utf-8").read()
        for token in banned:
            if token in text:
                print(f"FAIL: {rel} still contains banned fake token: {token}")
                ok = False
        print(f"PASS: {rel} clean")
    print("RESULT:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())