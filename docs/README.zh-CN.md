[English](../README.md) | 简体中文

# Paperlike 13K 控制

用于 Dasung Paperlike 13K 墨水屏显示器的菜单栏应用（已在 13KF 上测试：黑白、带前光），基于
[plateaukao/paperlike13k_macos](https://github.com/plateaukao/paperlike13k_macos)。
它通过 CH340 USB 串口与显示器的控制器通信。

<p align="center">
  <img src="screenshot01.png" alt="Paperlike Control 菜单" width="280">
  <img src="screenshot02.png" alt="Paperlike Control 设置" width="280">
</p>

## 下载

从 [Releases](https://github.com/silverzhaojr/paperlike13k_macos/releases) 页面下载适合你 Mac 的压缩包，解压即可。需要 macOS 13 或更高版本。

- `Paperlike13KControl-<版本号>-arm64.zip`：Apple 芯片（M1 及以后）
- `Paperlike13KControl-<版本号>-x86_64.zip`：Intel 芯片

在终端里运行 `uname -m` 可以确认你的 Mac 是哪一种。

应用没有签名，所以 macOS 第一次会阻止运行。可以右键点击应用，选择"打开"，或者去掉隔离标记：

```bash
xattr -dr com.apple.quarantine Paperlike13KControl.app
```

## 构建

需要 Swift 命令行工具，系统为 macOS 13 或更高版本。用 `swiftc --version` 检查。如果提示找不到命令，运行 `xcode-select --install` 并按提示操作，或者从 App Store 安装 Xcode。

```bash
bash build.sh
open Paperlike13KControl.app
```

这会为你 Mac 的芯片架构构建。要为另一种架构构建，设置 `ARCH`，例如 `ARCH=x86_64 bash build.sh`。

生成的应用包是当前目录下的 `Paperlike13KControl.app`。它是菜单栏应用，所以 Dock 里没有图标。

## 控制内容

| 控件 | 发送的命令 |
|------|-----------|
| 模式：网页、文字、图像、动态 | `0x02`，值 1–4 |
| 对比度 | `0x01`，1–9。显示器为每种模式分别保存一个值。 |
| 前光：关闭、冷光、暖光、混合 | `0x07`，值 0–3 |
| 亮度 | `0x09`，0–100。前光关闭时显示器会报告 0，所以滑块会保留这里最后设置的值。 |
| 色温 | `0x08`，0（暖）到 100（冷）。设置色温会把前光切换为混合。前光关闭时设备报告 70，所以滑块会保留这里最后设置的值。 |
| 刷新 | `0x03`，选项 1。 |

菜单标题下面会显示面板类型，以及是否带前光。对于没有前光的显示器，前光、亮度和色温控件会被隐藏。

应用通过 CH340 适配器的 USB ID（`1A86:7523`）查找显示器，并使用第一个能正常响应的串口。如果按 USB ID 找不到 CH340，会退而查找名为 `cu.usbserial*` 或 `cu.wchusbserial*` 的端口。

每次打开菜单时，应用都会和显示器的最新状态同步，因为显示器自己的按键可能改变模式和前光。应用没有后台轮询。

状态圆点在控制器有响应时为绿色，没有响应时为红色，并会说明原因：没有找到显示器、控制器没有响应、串口无法打开，或者 USB 连接已断开。

如果菜单保持打开时拔掉了数据线，圆点会保持绿色。下次你修改设置时，菜单会提示连接已断开，并将设置灰显。

## 其他行为

- 刷新和四种模式的全局快捷键通过 Carbon 实现，不需要辅助功能权限。快捷键必须包含 ⌘、⌥ 或 ⌃。
- 登录时启动使用系统的登录项（`SMAppService`）。
- 界面支持英文和简体中文。默认跟随系统语言。要选择其他语言，打开"设置 → 通用 → 语言"。切换后立即生效。
- 应用启动时会在帧缓冲上把 `enableDither` 设为 false，这样 macOS 不会为墨水屏对图像做抖动处理。macOS 重启后会重置这个设置（参见 [Stillcolor](https://github.com/aiaf/Stillcolor/)），所以应用每次启动都会重新设置。除此之外不改动其他设置。

## 故障排除

- **未检测到显示器，请检查 USB 连接**：请使用能传输数据的 USB 线。可以运行 `ls /dev/cu.usbserial-*` 检查。
- **无法打开串口：…**（冒号后面是系统给出的错误信息，中文系统上显示的是系统译文，英文系统上是 Resource busy）：有其他程序占用了串口（命令行工具，或其他 Paperlike 应用）。退出它们，然后重新打开菜单。应用会以独占方式打开串口，所以运行期间也会阻止其他程序使用它。
- **显示器没有响应，请重新插拔 USB 线**：CH340 已连接，但显示器的控制器没有回应。检查数据线，拔下后重新插上。
- **显示器的按键改变了菜单没有显示的设置**：重新打开菜单。每次打开时都会同步。

## 命令行工具

`tools/paperlike13K.py` 可以在命令行中控制同一台显示器，命令和取值范围与应用相同。它可以在 macOS 和 Linux 上运行（Linux 上端口通常是 `/dev/ttyUSB0` 或类似名称）。协议基于 [codefastdieyoung/paperlike-rs](https://github.com/codefastdieyoung/paperlike-rs)。

应用和脚本不会互相调用。两者都以独占方式打开串口，所以同一时间只能有一个在使用；另一个会失败，提示"Resource busy"。如果不指定端口参数，脚本会使用找到的第一个 CH340。

```bash
pip install pyserial
python3 tools/paperlike13K.py -i     # 读取当前设置
python3 tools/paperlike13K.py -m 3   # 模式
python3 tools/paperlike13K.py -c 4   # 对比度，1–9
python3 tools/paperlike13K.py -l 1   # 前光
python3 tools/paperlike13K.py -t 50  # 色温，0–100
python3 tools/paperlike13K.py -f 30  # 亮度，0–100
python3 tools/paperlike13K.py -r     # 刷新
```

## 串口协议

CH340，115200 8N1，无流控，DTR 和 RTS 为低电平。数据包是 24 个大写十六进制字符，MCU 区分大小写，不能使用小写。

```
5FF5 CC OO 000000000000 A0FA
```

`CC` 是命令字节。`OO` 是选项字节：设置参数时是值（`5FF5 02 03 …` 设置模式 3），查询时是参数编号（`5FF5 0A 07 …` 查询前光）。请求中六个载荷字节为零，结尾始终是 `A0FA`。

回复使用相同的数据帧：`5FF5 F0 0A PP VV …` 的命令是 `F0`，选项是 `0A`，然后第一个载荷字节是参数编号，第二个是它的值。设置命令的确认是 `5FF5 F0 <cmd> 00 …`。设置值变化时，显示器还会主动发送 `5FF5 <参数> <值> …`（对比度、模式、色温、亮度）。

| CMD | OPT | 含义 |
|-----|-----|------|
| 0x01 | 1–9 | 对比度 |
| 0x02 | 1–4 | 模式。回读值：网页=6，文字=2，图像=3，动态=7。 |
| 0x03 | 1 | 刷新 |
| 0x07 | 0–3 | 前光：0 关闭，1 冷光，2 暖光，3 混合 |
| 0x08 | 0–100 | 色温。设置后前光切换为混合。前光关闭时报告为 70。 |
| 0x09 | 0–100 | 亮度。前光关闭时报告为 0。 |
| 0x0A | 参数 | 查询。回复为 `F0 0A <参数> <值>`。 |
| 0x10 | | MCU 版本。用于确认控制器有响应。 |
| 0x13 | | 显示器型号。应用会在标题下显示它，`-i` 会打印原始回复。1 表示 13K 彩色，2 表示 13K 黑白。 |

`0x10` 和 `0x13` 的回复，在参数和值之后还有四个载荷字节：

| 显示器 | `0x10` 载荷 | `0x13` 载荷 |
|--------|------------|------------|
| 13KF | `10 31 11 10 00 00` | `13 02 00 00 00 00` |
| 13K 彩色（[PaperLike-Native](https://github.com/jyushinn/PaperLike-Native)） | `10 30 11 10 00 01` | `13 01 00 00 00 00` |
