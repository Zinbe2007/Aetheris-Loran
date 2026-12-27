# 字体资源目录 (assets/fonts)

Aetheris 观澜 · Loran 全系统统一使用 **MiSans**（小米科技）：

- `MiSans-Regular.ttf` / `MiSans-Medium.ttf` / `MiSans-Demibold.ttf` / `MiSans-Bold.ttf`
- 覆盖简体中文、拉丁、数字与常用符号；`Theme.fontFamily` 与 `fontFamilyDisplay` 均为 `MiSans`。
- 运行时由 `main.cpp` 的 `installBundledFonts()` 注册到 Qt 字体数据库；QML 侧仅保留一个
  FontLoader 作为纯 QML 预览/测试环境的兜底。
- 系统安装路径：`/usr/share/fonts/misans/`，供 QtWebEngine、SDDM、Fcitx 与外部应用使用。

`MaterialIconsRound-Regular.otf`：系统线性图标字体（Apache License 2.0），不属于正文排版字体。

## MiSans 授权（重要）

MiSans **不是开源字体**。官方许可允许免费商用与嵌入软件，但要求：

1. 在软件中特别注明使用了 MiSans；
2. 不得改编/二次开发字体文件；
3. 不得单独再分发、售卖或再许可字体软件本身。

完整文本见 `licenses/MiSans-License.txt`。Aetheris 在“设置 → 关于 → 开源软件声明/字体授权”
中注明使用 MiSans。公开发行包含字体文件的镜像前，发布方必须复核再分发条款；本项目不假设
可以无限制分发。

## 已移除的旧字体

`NotoSansSC-Variable.ttf` 与 `Marcellus-Regular.ttf` 已被 MiSans 取代，不再打包，避免两套
正文/品牌字体造成回退不一致。
