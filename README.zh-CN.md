# pi-km-switch

[English](README.md)

用 Mac 的键鼠操作其他电脑，按快捷键切换，最多接四台。对方只看到蓝牙键鼠，无需装软件。

```text
键盘＋鼠标 → Mac ── 一根 USB-C 线 ── 树莓派 4B ── 蓝牙 → 最多四台电脑
```

需要已唤醒且未锁屏的 Mac、树莓派 4B、至少 16 GB 的 microSD 卡、读卡器和一根 USB-C 数据线。Mac 通过它供电。

## 适合我吗？

- **只实测过一套设备。** 树莓派 4B rev 1.4（4 GB），主机运行 macOS 26.7，配蓝牙键盘和罗技蓝牙鼠标。同时连接了 macOS 15.8、macOS 27.2 和 Windows 11 三台电脑。断线或树莓派重启后三台都能自动重连，15.8 那台自身重启后也能。
- **还没试过。** 用 Imager 写实体卡后运行 `./prepare.py`（同样处理的镜像副本已在 4B 真机上启动两次）、树莓派 5 和 Zero、第四台电脑、iPad、睡眠后重连、MacBook 内置键盘。
- **部分测过。** 在 macOS 27.2 的 MacBook 上，应用能正确读出自带触控板的移动、点击和双指滚动。实际转发到其他电脑、妙控鼠标都还没试过。滚动像鼠标滚轮一样一格一格走，其他手势不转发。

有线、USB 接收器和蓝牙键鼠可以混用，数量不限。所有按键都能转发，包括各语言键盘的专用键和多媒体键。鼠标最多支持八键。普通键可同时按六个，修饰键另算。

苹果键盘顶排传出的是 F1–F12。Fn／地球仪键和 Mac 的“修饰键”设置不转发。请先退出 Karabiner-Elements 等独占键盘的程序。

> [!WARNING]
> 谁控制了你的 Mac 账户或拿到这张卡，就能在所有已连接的电脑上打字。切勿分享卡里的内容。卡丢了，请退出 KM Switch，在每台电脑上忽略 kmswitch，再准备新卡。[安全说明](SECURITY.md)

## 安装

1. 在终端运行 `xcode-select --install`。等 Git、Python 和 Swift 装好，再运行 `git clone https://github.com/Tutuo-Inc/pi-km-switch.git && cd pi-km-switch`。
2. **Imager 会清空整张卡，请核对选中的磁盘。** 在 [Raspberry Pi Imager](https://www.raspberrypi.com/software/) 中选 Raspberry Pi 4 → Raspberry Pi OS (other) → Raspberry Pi OS Lite (64-bit)，选基于 Debian 13（trixie）的版本。跳过自定义设置，写完后拔卡再插回。
3. 看到 `bootfs` 后，保持联网，运行 `./prepare.py`。脚本检查卡是否刚写好，添加软件和密钥，核对后弹出卡。准备另一张卡会替换这台 Mac 信任的主机密钥。
4. 树莓派插卡，用 USB-C 接 Mac。允许配件连接，关掉键盘设置助理。其他接口留空，关闭互联网共享。**头五分钟别拔线。** 等到 `./km kmctl status` 显示 `"bluez": true`。
5. 逐台运行 `./pair.sh 2 笔记本`，换成各自的编号和菜单名称。Mac 用 2、3，PC 用 4、5（空格旁是 Alt）。按终端提示打开蓝牙设置，选 kmswitch。把对方显示的六位数字输到终端，30 秒内按回车。
6. 运行 `./mac/install.sh`。在“系统设置 → 隐私与安全性 → 辅助功能”中开启 KM Switch。若提示访问本地网络、监控输入，请允许。若提示“退出并重新打开”，选它。看到“键鼠切换已就绪”即可，以后登录时自动启动。

## 切换

按住 **Control + Option**，按 **2–5** 选电脑，按 **1** 回本机，按 **Tab** 在本机和上次选的电脑间切换。无线键鼠唤醒后仍控制原来那台。

想用鼠标切换，在菜单里打开“鼠标侧键切换电脑”。按前进键换到下一台已连接的电脑，按后退键换到上一台，本机也算在内。插着树莓派时，这两个键在任何程序里都不再前进、后退。

键鼠也可直接插在树莓派上，按住 Caps Lock 再按 1–5 切换，无需应用。这种用法只用模拟设备测过。

**输密码前先看菜单栏。看到连接警告立即停手。** 应用会忽略 0.8 秒的输入，再把键鼠还给 Mac。Mac 锁屏、睡眠或启用安全输入时立即切回。

## 排查问题

- **卡住或键鼠没电？** 拔掉树莓派，等约两秒。
- **没回应？** 检查本地网络权限，换根数据线。首次启动失败时，查看 `bootfs` 上的 `km-first-boot.txt`，从第 2 步重来。
- **配对失败？** 等两分钟的配对时间结束，在对方电脑上忽略 kmswitch。若第 4 步显示 `unassigned` 地址，运行 `./km kmctl forget ADDRESS`（把 ADDRESS 换成该地址），再做第 5 步。
- **换电脑？** 在旧电脑上忽略 kmswitch。以 2 号为例，运行 `./km kmctl forget 2`，再做第 5 步。
- **SSH 提示主机密钥变了？** 切勿绕过检查。[诊断与反馈](SECURITY.md#diagnostics)
- 选“退出”后下次登录时自启。要让系统提前启动应用，运行 `launchctl kickstart gui/$(id -u)/local.kmswitch.studio`。

## 更新

先退出应用，再用 `./mac/install.sh` 重装或用 `./mac/install.sh --uninstall` 卸载。树莓派离线，不能自动更新安全补丁。请定期用新镜像制卡，重新配对。

[设计、更新和直连树莓派的键鼠](docs/DESIGN.md) · [致谢](CREDITS.md) · [MIT 许可](LICENSE)

由 [Octuo](https://www.tutuo.ai/en/?utm_source=github&utm_medium=repo&utm_campaign=pi-km-switch) 智能体编写，真人指导并测试。
