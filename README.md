# pvm-edid

让 Apple Silicon 的 Mac 经过 USB-C 转 VGA 转接器，稳定输出显像管监视器能接受的画面。为 Sony PVM-D14L5J 写的，换一份 EDID 也能用在别的 CRT 上。

PVM 的 RGB 输入没有 EDID（显示器告诉电脑自己支持什么的那份数据），转接器就给 Mac 报一份自己的通用列表。macOS 从里面挑出来的分辨率，不是同步不上，就是比例不对。这个工具在运行时把转接器那一路的 EDID 换成自己写的一份，再把显示器切到 960×720 扩展桌面。

## 使用

1. 装好 Xcode Command Line Tools（没装过的话，第一次运行会自动弹出安装窗口）。
2. 双击 `pvm-auto.command`。它会编译程序、找到转接器、写入 EDID、切到 960×720。
3. 重启或重新插拔转接器之后，再双击一次。

第一次遇到不认识的转接器，它会列出所有外接输出让你选一次，之后记在 `adapters.txt` 里自动识别。不要选普通显示器。选错了就运行 `./pvm-edid reset <编号>` 恢复那一路，再把 `adapters.txt` 里对应的一行删掉。

用 Safari 或 Chrome 下载 zip 的话，macOS 会拦住 `.command` 文件。用 `git clone` 下载就没有这个问题，或者在终端里对解压后的文件夹执行 `xattr -dr com.apple.quarantine <文件夹>`。

也可以自己输命令：

```sh
clang -fobjc-arc -framework Foundation -framework IOKit -framework CoreGraphics -o pvm-edid pvm-edid.m

./pvm-edid list                          # 列出外接输出
./pvm-edid apply 1 PVM-D14L5J_v3.bin     # 给第 1 路写入 EDID
./pvm-edid extend 960x720                # 切到 960×720 扩展桌面
./pvm-edid modes                         # 列出全部模式，包括 macOS 藏起来的
./pvm-edid setmode 12                    # 切到第 12 个模式
./pvm-edid reset                         # 恢复转接器原来的 EDID
```

`run.sh` 和 `modes.sh` 是带提示的版本，分别对应 `apply` 和 `setmode`。

## 测试图

`pattern.html` 是调显示器用的测试图：全白、黑条、灰阶、75% 彩条、纯色、网格加圆、汇聚网格、PLUGE。用浏览器打开，拖到显示器上按 F 全屏，按数字键或左右方向键切换。

## EDID 里的模式

| 分辨率 | 行频 | 场频 |
| --- | --- | --- |
| 1280×720、960×720、1024×720 | 45 kHz | 60 Hz |
| 1360×480、1440×480、1920×480 | 31.47 kHz | 59.94 Hz |
| 1920×576 | 31.25 kHz | 50 Hz |
| 2880×240 | 15.73 kHz | 60 Hz |
| 2880×288 | 15.63 kHz | 50 Hz |

960×720 用的是 720p 的时序，只是每行的像素按 4:3 减少；在监视器上把画面高度调到铺满 4:3，圆就是圆的。240 线和 288 线的模式把一行的像素拉得很密，好让转接器的像素时钟不至于太低。

## 注意

- **换显示器之前先查它支持的行频。** 这份 EDID 只为 PVM-D14L5J 写。行频超出范围，轻则不同步，老显像管电视和监视器还可能受损。
- 用到的 IOAVService 和 CGS 是 Apple 没有公开的接口，系统更新后可能失效；只支持 Apple Silicon。
- 改动只作用于选中的那一路输出，不写进硬件，重启或拔插后自动恢复。
- 只在我自己的一台 Mac 和一台监视器上用过。

要用在别的显示器上：换掉 `PVM-D14L5J_v3.bin`，再把 `pvm-edid.m` 开头的 `kPVMVendor`、`kPVMModel` 改成新 EDID 里的厂商和产品编号，程序靠这两个值认出目标显示器。

## 致谢与许可

写入 EDID 的办法来自 danii1 的 [force-edid](https://gist.github.com/danii1/99fa5f849a4d42807418259abfbf03d5)，读取和切换模式的数据结构来自 [displayplacer](https://github.com/jakehilborn/displayplacer)（MIT，© 2015 jakehilborn）。其余代码用 [MIT](LICENSE) 许可。本项目与 Sony 没有关系。

---

**In English.** A small Objective-C tool for Apple Silicon Macs that overrides the EDID of one USB-C to VGA adapter at runtime and switches a CRT monitor to 960×720 as an extended desktop. The bundled EDID is for the Sony PVM-D14L5J: check your monitor's horizontal scan range before using it with anything else, because an unsupported rate can damage old CRTs. It relies on private macOS APIs, changes only the output you pick, and is undone by a restart, a replug or `./pvm-edid reset`.
