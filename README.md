# pvm-edid

让 Apple Silicon 的 Mac 经过 USB-C 转 VGA 转接器，在显像管监视器上输出合适的画面。为 Sony PVM-D14L5J 写的，换一份 EDID 也能用在别的 CRT 上。

主体是一个桌面应用 **Non**（“侬”，我给这台 PVM 起的名字），做三件事：

- **连接。** PVM 的 RGB 输入没有 EDID（显示器告诉电脑自己支持什么的那份数据），转接器就给 Mac 报一份自己的通用列表，macOS 从里面挑出来的分辨率不是同步不上，就是比例不对。Non 把那一路的 EDID 换成自己写的一份，再切到选好的信号；拔插和唤醒之后自动再来一次。
- **480p 的 4:3 桌面。** 真正的 480 行信号，扫描线是监视器自己扫出来的，桌面比例又是对的。做法见下面。
- **画面调节。** 可见范围、几何、分区的红蓝汇聚、扫描线、伽马、行时序，全在 Mac 这边改，不动监视器的设置；测试图跟着一起变。

## 使用

1. 装好 Xcode Command Line Tools（没装过的话，第一次运行会自动弹出安装窗口）。
2. 双击 `pvm-auto.command`。它会编译 Non，装进“应用程序”并打开；Non 随即找到转接器、写入 EDID、切到 960×720。
3. 之后直接打开 Non。信号、桌面、测试图和各项调节都在主窗口里；窗口关掉之后它继续工作，从程序坞或菜单栏的图标可以再打开。想让它跟着系统启动，在“侬”菜单里勾上“登录时打开”。

更新源码之后，再双击一次 `pvm-auto.command`。

用 Safari 或 Chrome 下载 zip 的话，macOS 会拦住 `.command` 文件。用 `git clone` 下载就没有这个问题，或者在终端里对解压后的文件夹执行 `xattr -dr com.apple.quarantine <文件夹>`。

遇到不认识的转接器，在“侬”菜单里点“手动选转接器……”选一次，之后会记住。不要选普通显示器；选错了点“还原转接器自己的 EDID”。

### 权限

- **录屏**：用 LoDPI 桌面时需要，因为要先读到虚拟屏的画面才能拉伸。画面只在本机处理，不保存、不上传。给了权限之后要重新打开 Non；macOS 以后可能隔一段时间再确认一次。
- 编译时如果弹出钥匙串，是在用你的 Apple Development 证书签名，点“始终允许”。没有这个证书也能用，只是每次重新编译后，要在系统设置的录屏列表里把 Non 删掉重加一次。
- **辅助功能**：只有点“搬出被盖住的窗口”时才需要。

## 480p 和 LoDPI 桌面

实测这台 Mac 不输出 56 MHz 以下的像素时钟，所以 640×480 这种标准信号发不出来，480 行的信号至少要 1360 像素宽。可是 macOS 会把 1920×480 当成一块方像素的超宽桌面，到了 4:3 的显像管上，内容就被压扁了。

Non 建一块虚拟屏，让 macOS 在上面按普通的 4:3 排版，再把画面横向拉宽，铺满 1920×480。监视器把它压回 4:3，比例正好还原。

| 桌面 | 自动选的信号 | 横向 | 纵向 |
| --- | --- | --- | --- |
| 640×480 | 1920×480 | 3 倍 | 一行对一行 |
| 720×540 | 1440×480 | 2 倍 | 540 行缩到 480 |
| 800×600 | 1920×480 | 2.4 倍 | 600 行缩到 480 |
| 960×720 | 1920×480 | 2 倍 | 720 行缩到 480 |
| 1024×768 | 1920×480 | 1.875 倍 | 768 行缩到 480 |
| 1152×864 | 1920×480 | 1.67 倍 | 864 行缩到 480 |
| 1280×960 | 1920×480 | 1.5 倍 | 两行合一行 |
| 854×480（16:9） | 1920×480 | 2.25 倍 | 一行对一行 |
| 960×540（16:9） | 1920×480 | 2 倍 | 540 行缩到 480 |
| 1280×720（16:9） | 1920×480 | 1.5 倍 | 720 行缩到 480 |

- 640×480 最清楚，也最挤；行数越多地方越大，小字越虚。
- 也可以自己指定 1920×480、1440×480 或 1360×480。
- 720p 信号下同样能用这些桌面，低分辨率的画面配 240 或 360 线扫描线很合适。720p 想保持清晰又要调几何，就选 960×720，那是逐点对应的。
- 监视器切到 16:9 时，“形状”也选 16:9。桌面和画面形状不一样时会留黑边，不会变形。
- 从直通换到 LoDPI 时，原来开在监视器上的窗口会被盖住，菜单里会出现“搬出被盖住的窗口”。

## 测试图和调节

主窗口开在 Mac 自己的屏幕上，上半部分选测试图，下半部分是滑块；测试图铺在监视器上，拖滑块时马上跟着变。键盘也能操作：左右方向键换图，Esc 关掉。不开 Non 的话，用浏览器打开 `pattern.html` 拖过去，按 F 全屏。

720p 和 480p 各记一套。扫描线、颜色、留黑在直通时也能用，而且不抓屏；其余的要先选一档 LoDPI 桌面。几何、汇聚、扫描线和颜色可以存成预设；可见范围、位置和留黑跟着监视器走，不进预设。

### 可见范围

显像管总有一圈画面落在看不见的边上（过扫描）。把看得见的部分占多宽、多高告诉 Non，虚拟桌面就裁成那么大，正好放进去：640×480 在宽 92%、高 94% 时是 588×450。像素的大小不变，仍然一行对一行，不会变虚。

点“可见边框”来找这两个数：白框是桌面的边，蓝色是桌面以外的部分。先用“左右”“上下”对正，再把宽和高调到四条白边都刚好露出来。

### 画面、几何、汇聚、颜色

- **画面**：缩放、扫描线和暗线深浅。扫描线按整行对齐，改了高度也不会出现摩尔纹。
- **几何**：顶部收窄、底部收窄（相当于 U.PIN、L.PIN）、梯形、枕形、倾斜、弓形。
- **汇聚**：把画面分成 3×3 个位置，分别挪动红色和蓝色，去就绿色。
- **颜色**：伽马、黑位、红绿蓝增益。

软件只能在信号已有的行数里裁切、移动或缩放，不能让显像管扫得更高；上下的黑边要靠监视器自己的 V SIZE。

### 时序

监视器在每行开头的一小段黑里校准黑电平，这叫钳位。如果钳位的那一下落在了画面上，亮的就被当成了黑，大面积的亮画面会发暗、不匀。PVM 的维修菜单里可以用 CLP P DLY 挪动钳位的时刻；Non 从信号这边解决同一个问题：

- **左边、右边留黑**：每行的头尾留一点黑，马上生效，信号不变。可见范围小于 100% 时，桌面两侧本来就是黑的，已经算在里面。
- **同步宽度、画面右移**：改 EDID 里的行时序，一行的总长不变。同步脉冲窄一些，后面的黑（后肩）就长一些，画面基本不动。监视器要重新同步，会黑屏几秒；之后 Non 会问画面正不正常，15 秒内不点“保留”就自动还原。
- “钳位”测试图用来看要留多少：每条白带离边缘的距离不同，哪一条开始不发暗，就留那条上写的数。

如果转接器和监视器之间还有会重做同步的盒子，同步宽度传不过去，要先关掉它的同步处理。Extron 的 RGB 160xi 是把 DDSP 拨到 On，这时它的 H SHIFT 旋钮不起作用。

## 限制

- LoDPI 桌面要抓屏再重画，会多出一点延迟，主窗口第一行会显示测到的数值。看视频没有感觉，动作游戏不合适。
- 受版权保护的视频（Netflix、Apple TV+ 等）在 LoDPI 桌面上是黑块，系统不让抓。直通时不受影响。
- 抓屏期间，屏幕右上角有一个系统的紫色小点，关不掉。
- **换显示器之前先查它支持的行频。** 这份 EDID 只为 PVM-D14L5J 写。行频超出范围，轻则不同步，老显像管电视和监视器还可能受损。
- 用到的 IOAVService、CGS 和 CGVirtualDisplay 是 Apple 没有公开的接口，系统更新后可能失效；只支持 Apple Silicon，macOS 14 以上，测过的是 26 和 27。
- 对转接器的改动不写进硬件，重启或拔插后自动恢复。Non 退出或崩溃时，虚拟屏随之消失。
- 只在我自己的一台 Mac 和一台监视器上用过。改行时序目前只对着模拟的监视器测过（见“测试”），真机上可能还有没碰到的问题。

## 命令行

同一个程序带上命令就是命令行工具，`./build.sh` 之后可以直接用 `./pvm-edid`：

```sh
./pvm-edid list                          # 列出外接输出
./pvm-edid apply 1 PVM-D14L5J_v3.bin     # 给第 1 路写入 EDID
./pvm-edid extend 960x720                # 切到 960×720 扩展桌面
./pvm-edid modes                         # 列出全部模式，包括 macOS 藏起来的
./pvm-edid setmode 12                    # 切到第 12 个模式
./pvm-edid reset                         # 恢复转接器原来的 EDID
```

Non 开着的时候会把信号切回菜单里选的那一种，要用 `extend` 或 `setmode` 就先退出它。`run.sh` 和 `modes.sh` 是带提示的版本，分别对应 `apply` 和 `setmode`。

## EDID 里的模式

| 分辨率 | 行频 | 场频 |
| --- | --- | --- |
| 1280×720、960×720、1024×720 | 45 kHz | 60 Hz |
| 1360×480、1440×480、1920×480 | 31.47 kHz | 59.94 Hz |
| 1920×576 | 31.25 kHz | 50 Hz |
| 2880×240 | 15.73 kHz | 60 Hz |
| 2880×288 | 15.63 kHz | 50 Hz |

960×720 用的是 720p 的时序，只是每行的像素按 4:3 减少；在监视器上把画面高度调到铺满 4:3，圆就是圆的。240 线和 288 线的模式把一行的像素拉得很密，好让转接器的像素时钟不至于太低，不过我的 Mac 仍然不肯切过去。

要用在别的显示器上：换掉 `PVM-D14L5J_v3.bin`，再把 `src/pvm.h` 里的 `kPVMVendor`、`kPVMModel` 改成新 EDID 里的厂商和产品编号，程序靠这两个值认出目标显示器。

## 测试

`tests/run.sh` 先核对换算和着色器，再建一块虚拟屏冒充 PVM，让真的 Non 对着它走一遍，把每块屏幕的样子存成图片。GitHub 上可以在 Actions 里手动运行。

## 致谢与许可

写入 EDID 的办法来自 danii1 的 [force-edid](https://gist.github.com/danii1/99fa5f849a4d42807418259abfbf03d5)；读取和切换模式的数据结构来自 [displayplacer](https://github.com/jakehilborn/displayplacer)（MIT，© 2015 jakehilborn）；虚拟屏接口的用法参考了 [Chromium](https://source.chromium.org/chromium/chromium/src/+/main:ui/display/mac/test/virtual_display_util_mac.mm) 和 [DeskPad](https://github.com/Stengo/DeskPad)。其余代码用 [MIT](LICENSE) 许可。本项目与 Sony 没有关系。

---

**In English.** A desktop app for Apple Silicon Macs that drives a CRT monitor through a USB-C to VGA adapter. It overrides the adapter's EDID at runtime, keeps the chosen signal across replugs and sleep, and can lay the desktop out on a low-resolution virtual screen that is stretched onto a real 480-line signal, so a 4:3 tube shows square pixels with its own scanlines. The desktop can be cut to the part the tube shows, so overscan hides nothing. Geometry, per-region convergence, scanlines, gamma and the line timing are adjusted from the Mac, with test patterns that follow along. The bundled EDID is for the Sony PVM-D14L5J: check your monitor's horizontal scan range before using it with anything else, because an unsupported rate can damage old CRTs. It relies on private macOS APIs, changes only the output you pick, and is undone by a restart, a replug or `./pvm-edid reset`. The interface is in Chinese.
