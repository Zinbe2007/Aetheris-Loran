# 沉浸式歌词舞台 · 性能测试工具

这些脚本通过 **Qt WebEngine 的 CDP（Chrome DevTools Protocol）** 直接驱动真实歌词页面，
注入可重复的合成歌词 / 播放时钟，测量 rAF 帧间隔、长任务、GPU/CPU 与内存。

> 依赖：Python 3 + `websockets`（`pip install websockets`）。
> 测试不修改应用代码，也不依赖在线音乐登录或真实音频。
> 若 `9223` 端口被其他进程占用，把端口换成 `9333` 等空闲端口即可。

## 1. 启动带调试端口的应用

```bash
DISPLAY=:0 \
QTWEBENGINE_CHROMIUM_FLAGS="--remote-debugging-port=9223" \
./build/appAetherisLoran --view lyrics --windowed
```

`--view lyrics` 会直接进入沉浸式歌词舞台。若使用独立 X11 / Xephyr 会话，
把 `DISPLAY` 换成对应显示号即可。

## 2. 常规帧时间与长任务

```bash
# 参数：端口 运行秒数 主题 full|static|nobg
python3 tests/perf/lyrics_stage_probe.py 9223 30 liuguang full
```

输出 `fps / meanMs / p50 / p95 / p99 / max / over33 / longTasks` 等。

## 3. 压力场景

```bash
# 快速切行（约 11 行/秒，Folia）
python3 tests/perf/lyrics_stage_stress.py 9223 seek 12

# 按 1 行/秒推进，覆盖 60+ 行（更接近真实播放的冷缓存路径）
python3 tests/perf/lyrics_stage_stress.py 9223 walk 60

# 每 250ms 切换主题（布局 / 背景重建）
python3 tests/perf/lyrics_stage_stress.py 9223 theme 12
```

## 4. 30 分钟长稳

```bash
# 参数：端口 持续秒数 输出 JSON
python3 tests/perf/lyrics_stage_soak.py 9223 1800 /tmp/lyrics_soak_30m.json
```

每 60 秒输出一个窗口的帧时间 / 长任务 / JS 堆 / 精灵数量，
同时每 5 秒采样 GPU、进程 CPU 与 RSS。

## 5. 判定建议

- **帧时间**：p95 应稳定在 16.67ms（60Hz）或对应刷新率的一帧内；p99 不应频繁出现 33ms。
- **长任务**：稳态播放时 `longTasks` 应为 0；切歌瞬间允许一次布局/首屏栅格化。
- **GPU**：4K/60 下不应持续接近 100%；Folia 活跃时相对隐藏舞台的增量应保持可控。
- **内存**：JS 堆与 RSS 在 30 分钟内不应持续单调增长。

> **长稳测试前必须关闭屏保 / DPMS 并保持窗口可见**：
> `xset s off -dpms`。如果显示器休眠或窗口被完全遮挡，Chromium 会把 rAF
> 节流到约 1Hz，测到的 1000ms 帧间隔是环境问题，不是渲染卡顿。

> 说明：本机 Qt 6.4 WebEngine 的 rAF 上限为 60Hz；高刷适配逻辑
> （90/120Hz）会在 WebEngine 实际以更高频率出帧时自动启用。