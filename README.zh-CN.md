# pi-km-switch

[English](README.md)

用 Mac 上的键盘和鼠标操作你的其他电脑。按一下快捷键，树莓派就通过蓝牙把键鼠转过去。对方看到的只是一套普通的蓝牙键鼠，不用装任何软件。

```text
键盘和鼠标 → Mac ── 一根 USB-C 线 ── 树莓派 4B ── 蓝牙 → 最多再接四台电脑
```

## 开始之前

需要一台 Mac、一块树莓派 4B、一张 16 GB 以上的 microSD 卡、一个读卡器和一根能传数据的 USB-C 线。树莓派由 Mac 通过这根线供电。

| | |
|---|---|
| **测过（只有一套设备）** | 树莓派 4B rev 1.4（4 GB）。主电脑是 macOS 26.7，配一把蓝牙键盘和一只罗技蓝牙鼠标。同时连着三台：macOS 15.8、macOS 27.2 和 Windows 11。连接中断或树莓派重启之后，三台都能自己连回来；macOS 15.8 那台自己重启后也能。 |
| **没测过** | 用 Imager 写一张真卡、再对它运行 `./prepare.py`：目前是用同一套代码准备了一份系统镜像的副本，真的树莓派 4B 用它开了两次机，都正常；树莓派 5 和 Zero；第四台蓝牙电脑（[芯片](docs/DESIGN.md)上限是四台）；iPad；电脑睡眠后能否连回来；用 MacBook 自带键盘、苹果触控板或妙控鼠标当输入。 |
| **做不到** | 主电脑必须是 Mac，而且要醒着、没锁屏。触控板手势不会转过去。 |

> [!WARNING]
> 谁控制了你的 Mac 账户，或拿到树莓派里的那张卡，就能在所有连着的电脑上打字。卡丢了，请退出 KM Switch，在每台电脑上忽略 kmswitch，再准备一张新卡。[哪些有保护，哪些没有](SECURITY.md)

只有两台电脑、愿意接线，可以看 [DeskHop](https://github.com/hrvach/deskhop)。每台电脑都能装软件，可以看 [Deskflow](https://github.com/deskflow/deskflow) 或 [Synergy](https://support.symless.com/hc/en-us/articles/33747192706833-Installing-Synergy-on-Windows)。

## 安装

1. **下载文件。** 在终端里运行 `xcode-select --install`，装上苹果的命令行工具，里面有 Git、Python 和 Swift 编译器。装完后运行 `git clone https://github.com/Tutuo-Inc/pi-km-switch.git && cd pi-km-switch`。
2. **写卡。** 在 [Raspberry Pi Imager](https://www.raspberrypi.com/software/) 里选 Raspberry Pi 4，再选 Raspberry Pi OS (other) → Raspberry Pi OS Lite (64-bit)，要基于 Debian 13（trixie）的版本。跳过自定义设置。**Imager 会清空整张卡，请核对选的是不是这张。** 写完后把卡拔出来再插回去，会出现名为 `bootfs` 的磁盘。
3. **准备卡。** Mac 联网时运行 `./prepare.py`。它只接受刚写好的卡，往里面加入切换软件和专给这块树莓派用的登录钥匙，核对后弹出。
4. **接上树莓派。** 把卡插进树莓派，用 USB-C 口连到 Mac。如果 macOS 问要不要允许配件连接，请允许。树莓派的其他接口都空着，互联网共享保持关闭。如果弹出键盘设置助理，直接关掉。第一次开机要几分钟，头五分钟不要拔线。`./km kmctl status` 里出现 `"bluez": true` 就好了。
5. **配对其他电脑，一次一台。** 运行 `./pair.sh 2 笔记本`。数字就是以后的快捷键，名字会显示在菜单里。Mac 用 2 和 3，Windows 等 PC 用 4 和 5：在 4 和 5 上，空格旁边的键当 Alt 用，和 PC 键盘一样。然后在那台电脑上选 kmswitch：
   - macOS：系统设置 → 蓝牙，把鼠标移到 kmswitch 上，点“连接”
   - Windows 11：设置 → 蓝牙和其他设备 → 添加设备 → 蓝牙
   - iPadOS：设置 → 蓝牙

   它会显示六位数字。30 秒内在终端里输入并按回车。
6. **安装 Mac 应用。** 运行 `./mac/install.sh`，然后在“系统设置 → 隐私与安全性 → 辅助功能”里打开 KM Switch。如果 macOS 还问到本地网络或输入监控，请允许；如果它提示“退出并重新打开”，就选这个。看到“键鼠切换已就绪”就能用了，以后登录时自动启动。

## 使用

| 按键 | |
|---|---|
| Control + Option + 2 … 5 | 把键鼠交给那台电脑 |
| Control + Option + 1 | 回到 Mac |
| Control + Option + Tab | 在 Mac 和上一台电脑之间来回切 |

菜单栏一直显示你正在哪台电脑上打字。输密码前先看一眼。

如果打字时连接断了，应用会提示，并在 0.8 秒内不接收键盘输入，然后把键盘还给 Mac。所以看到提示就先停手。Mac 锁屏、睡眠，或 Mac 上有密码框时，会立即回到本机。

无线键盘或鼠标中途休眠也没关系，醒来后会接着用在同一台电脑上。

菜单里的“退出”会让应用停到下次登录。想提前打开，用聚焦搜索找 KM Switch。

## 出了问题

- **键盘像是卡住了，或者切到别的电脑后键盘没电了。** 拔掉树莓派，大约两秒后键鼠就回到 Mac。
- **树莓派没反应。** 有些 USB-C 线只能充电，换一根试试。在“隐私与安全性 → 本地网络”里允许 KM Switch。如果是第一次开机就失败，把卡插回 Mac，看 `bootfs` 里的 `km-first-boot.txt`，再从第 2 步重来。
- **配对失败。** 等两分钟的配对时间过去，在那台电脑上忽略 kmswitch，再运行一次 `./pair.sh`。如果 `./km kmctl status` 的 `unassigned` 里有地址，先运行 `./km kmctl forget 地址`。
- **想换一台电脑。** 先在旧电脑上忽略 kmswitch，运行 `./km kmctl forget 2`，再配对新的。
- **SSH 提示主机密钥变了。** 不要绕过。`./km` 核对的是 `./prepare.py` 给这张卡生成的密钥。
- 更多细节：`./km journalctl -b -u km-gadget -u km-switch -u bluetooth`。不要把卡里的内容发给别人。

## 修改和更新

- [pi/km.toml](pi/km.toml) 里可以改每个位置的 Alt/Command 顺序。改过 `pi/` 里的东西后运行 `./deploy.sh`；如果改的是蓝牙或 USB 设置，之后再把树莓派拔下来几秒。
- 改过应用后重新运行 `./mac/install.sh`，加上 `--uninstall` 就是卸载。有 Developer ID 或 Apple Development 证书时会自动用来签名；没有的话，每次重新构建后 macOS 都会再要一次辅助功能权限。可以用 `SIGN_IDENTITY` 指定证书。
- 树莓派不连任何网络，所以不会自动收到安全更新。请隔一段时间用最新镜像重新写一张卡，再重新配对。
- 把键鼠直接插在树莓派上，不用装应用也应该能用：按住 Caps Lock 再按 1 到 5。这一条只用模拟设备测过。

[设计说明](docs/DESIGN.md) · [安全说明](SECURITY.md) · [致谢](CREDITS.md) · [MIT 许可](LICENSE)

由 [Octuo](https://www.tutuo.ai/en/?utm_source=github&utm_medium=repo&utm_campaign=pi-km-switch) 里的智能体编写，由真人提出需求并实测。
