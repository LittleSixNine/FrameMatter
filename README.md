<p align="center">
  <img src="docs/assets/framematter-icon.png" width="160" height="160" alt="FrameMatter icon">
</p>
<h1 align="center">FrameMatter</h1>

[English](README.en.md)

FrameMatter 是基于 **Hanze Qiu** 的 [SpektraLab](https://github.com/JamesQiu2005/SpektraLab) 的开源分支，沿用其主要界面与交互，并增加颗粒、日期后背、灰尘和漏光等功能，胶片成像模型来自 **Andrea Volpato** 的 [spektrafilm](https://github.com/andreavolpato/spektrafilm)。

上游项目提供了光谱胶片／印放流程、原生 C++/Metal 引擎、胶片和相纸配置、RAW 工作流、半格拼接、导出，以及 CLI／MCP 接口。FrameMatter 保留这些基础，增加颗粒、日期打印和胶片边缘外观的调节能力。

## FrameMatter 新增功能

- **本地项目**　在启动页拖入照片或文件夹即可新建项目，编辑时继续拖入会追加照片。点击左上角的返回按钮可切换项目，也可以勾选「启动时继续上次项目」。同一张原片在不同项目中各自保存调整，复制项目可以保留当前版本再尝试另一种风格。原片移动后可从顶部的缺失提示重新关联。
- **原始曝光直通**　新照片默认直接套片，沿用原片曝光和拍摄时的白平衡。在“手动调整输入”中可直接调节曝光、对比度、亮度、高光、阴影、冷暖、色调和饱和度。默认全部为零，点击重置可恢复直通。胶片和相纸仍会改变亮度与反差。打开“显影前”顶部的“模拟拍摄”，可恢复测光、胶片曝光、宽容度、场景置位和显影前曲线。关闭后保留设置，侧栏显示跳过标记。旧照片和旧预设沿用原有处理方式。
- **输入与白平衡**　开启“模拟拍摄”后，单张 RAW、JPEG、TIFF 可自动估算白平衡，也可用吸管点击中性灰。显影片边开启时需先隐藏片边才能取样。冷暖与色调补偿在胶片模拟前生效，RAW 另保留原有相机色温、色调。同步白平衡会复制已测数值。
- **显影后调色**　白平衡可分别调整整体、阴影和高光。色彩平衡的整体强度可同时减弱各色轮，保留原有设置。「曝光」中的黑白场裁切提示用蓝色标出纯黑，用红色标出有通道触顶的位置。标记仅显示在画布上，导出色域请看软打样。

- **颗粒调节**：开放强度、粒子面积与柔和度，沿用 spektrafilm 已有颗粒模型。
- **日期后背**：增加四种 DSEG7 LCD 字体，与原有点阵样式并存；扩展日期／时间格式，支持自设日期和时间，以及字段间距、大小和亮度调节。135 边距沿照片内容角落到中心的对角线移动，不包含片边。年月日时分秒仅支持片间打印；日时分支持冒号或参考样片式下划线。
- **划痕与灰尘**：增加齿孔摩擦划痕与齿孔边缘磨损。负片扫描灰尘使用 **112 份真实灰度素材：64 份尘粒、32 份短纤维、16 份长纤维**。可调数量、大小、强度和纤维比例，范围可选仅片边或全片；“换一组”更换已保存的随机样式，预览与导出沿用同一分布。
- **漏光**：右侧「效果」中的漏光分组提供贴孔细亮边与孔外柔晕。两种样式分别保存强度、扩散范围和随机图案，细亮边另有覆盖与柔化。漏光开关、随机种子独立于划痕和灰尘，旧版已采用的漏光参数会自动迁移。另有大范围漏光分组，内置41个素材选项，按光形分组，支持方向、侵入范围、大小与柔化，前70%自然叠加、之后逐渐增强冲白；新设置强度默认70%，仍需手动开启；素材随源码和发布包提供。
- **做旧纹理**：收在“划痕与灰尘”卡片内，样式命名为“做旧 1”至“做旧 5”；“划痕与灰尘”位于“印相”下方。五款整幅纹理呈现积尘、擦痕、长划痕和表面磨损。支持强度、左右／上下／双向镜像及 0°／90°／180°／270° 旋转，可与随机灰尘和漏光同时使用，不依赖开启片边；设置随照片保存。默认关闭，启用强度默认 50%；五款素材随源码和发布包提供。
- **八色段 HSL**：后期面板分别调整红、橙、黄、绿、青、蓝、紫、洋红的色相、饱和度与明度，在 ProPhoto 成片上处理。默认中性，调整时无需重新显影。饱和度和明度会保护近灰区域，旧照片保留原有参数，使用过这两项的照片重新打开后观感可能变化。
- **追加照片**　把照片或文件夹拖进窗口，或点击缩略图栏的「导入」，新照片会追加到队尾，重复文件自动跳过。单张导入会切到这张照片，多选时保留当前照片和选区。用「文件 → 打开」（⌘O）可换一批照片。
- **移除照片**　右键单击缩略图，选择「从队列移除」。右键点选区内的照片会移除整组选中照片，点选区外只移除该张。移除保留原片和已保存的编辑。确认时可勾选「不再显示」。
- **预设**　在「保存范围」直接勾选需要的调整。新预设默认包含胶片画幅、胶片和显影后调色。点击卡片名称可展开三级参数，例如「显影后 → 曝光 → 对比度」。缩略图按勾选范围生成，未勾选的片边等效果不参与预览。实际套用时保留照片原有的未勾选调整。旧预设沿用原来的范围。
- **同步**　按住 ⌘ 多选照片，或按 ⌘A 全选。单击选区内的照片可将它设为当前照片。在显影前、胶片、显影后或效果等编辑页右栏底部，点击「同步到 N 张」。右侧齿轮可调整同步范围，单独记忆上次选择。「保存新预设」使用当前照片和同步范围，保存前还可调整。首次默认同步显影前调整、胶片、显影后调色和效果，透视校正、镜头校正、RAW 输入和双重曝光需单独勾选。保留每张照片的裁剪，无法整批撤销。点击栏内的 × 可退出多选。
- **精细调节**　主要调色滑块在默认值附近移动更细，按住 Option 可进一步微调。单击数值可输入，双击滑轨复位。单张照片的暗角在「显影后」的「曝光」中调整。
- **RAW 透视校正**：单张 RAW 可在胶片模拟前调整垂直、水平透视，原图对照使用同一校正；不扭曲随后生成的片边。旧编辑默认关闭，双片合成忽略该项，原单照设置仍保留。
- **导出拍摄信息**：JPEG、TIFF、PNG 导出尽量保留相机品牌与型号、镜头与曝光参数、拍摄时间及其时区、GPS，以及可用的作者、版权、关键词和评级。补充读取部分 RAW 中 ImageIO 漏读的时区；尺寸、方向和 ICC 按成品更新，不复制失效的原图预览或 HDR 增益图。厂商私有字段不保证全部保留。
- **TIFF 压缩可选**：普通 16 位 TIFF 配方可选 LZW 或“无压缩（快速）”，以较少编码等待换取可能更大的文件；已有配方继续使用 LZW。数字中间片导出保持原有方式。
- **导出进度与结果**：导出时显示独立进度窗口，提供进度条、当前文件和已处理数量；单张使用动态进度条，批量显示完成张数。完成后窗口保留明确的成功、提示、失败或停止结果，列出文件名、位置及导出／跳过／失败数量，可在访达中查看；点击“完成”才关闭提示，快速导出也有清晰反馈。
- **135 全宽曝光**：在宽幅格式下增加 69.5 × 35 mm／6×7 模式，照片内容延伸到齿孔之间及外侧，边码叠在曝光画面上，齿孔保持镂空。
- **片边与界面**：支持白色或近黑色齿孔背景；效果面板分组内的子设置标签缩进，层级更清楚。


### 效果示例

135 全宽曝光（示例图片除了全宽效果，还添加了齿孔漏光和灰尘）：

![照片内容延伸到齿孔周围的 135 全宽曝光效果](screenshots/full-width-135.jpg)


日期后背：新增几种 DSEG7 字体，同时针对“日-时-分”格式的后背，支持模拟尼康 MF-16后背的时分下划线，以及 MF-28 后背的“时分秒”“年月日时分秒（片间）”等格式。

![三种日期打印样式的右下角局部横向拼接](screenshots/date-back-closeup.jpg)

齿孔划痕与磨损（过片时内导轨造成的微小摩擦效果）

![齿孔摩擦划痕与边缘磨损局部](screenshots/sprocket-scratches.jpg)

灰尘与纤维

![负片扫描风格的灰尘与纤维](screenshots/dust.jpg)

| 齿孔漏光 | 全片漏光 |
|---|---|
| ![沿齿孔边缘形成的漏光](screenshots/perforation-light-leak.jpg) | ![向画面内部延伸的大范围漏光](screenshots/wide-light-leak.jpg) |



## 下载与安装

### Windows x64

从 [Windows Build 2 发布页](https://github.com/LittleSixNine/FrameMatter/releases/tag/windows-v0.2.0) 下载安装程序，或完整解压便携版 ZIP 后运行 `FrameMatter.exe`。需要 Microsoft Edge WebView2 运行时和支持 Vulkan 的显卡及驱动。两种发行包均未签名，请核对 `SHA256SUMS.txt`。另见 [Windows 构建说明](platform/windows/README.md)和[半格文件互通](platform/windows/PairTransfer.md)。

### macOS

从[发布页面](https://github.com/LittleSixNine/FrameMatter/releases/tag/build-6)下载 DMG，打开后将 FrameMatter 拖入“应用程序”。安装包适用于 Apple silicon Mac，需 macOS 15 或以上。

Mac 版默认在每次启动时检查一次 GitHub 的公开发布列表。设置图标上的橙点表示有新的 Mac 正式版。前往「设置 → 常规 → 软件更新」查看更新说明、下载安装包、推迟提醒 24 小时或跳过这一版。关闭自动检查后仍可手动检查。检查时不会上传照片、项目或本机版本号，下载和安装需自行确认。

当前发布包采用本地 ad-hoc 签名，未进行 Apple 公证，macOS 可能拦截首次打开。仅在确认下载来源与文件可信后，按系统“隐私与安全性”中的提示处理。

## 构建与测试

环境：Apple silicon、macOS 15 及以上、Xcode 26.6，并安装 Metal 工具链。在仓库根目录执行：

```bash
engine/build.sh bundle
python3 modern_UI/Spektrafilm/Tools/gen-project.py
xcodebuild -project modern_UI/Spektrafilm/Spektrafilm.xcodeproj \
  -scheme Spektrafilm -configuration Debug \
  -derivedDataPath modern_UI/Spektrafilm/build/DerivedData build
```

产物：`modern_UI/Spektrafilm/build/DerivedData/Build/Products/Debug/FrameMatter.app`。内部构建目标和模块仍叫 `Spektrafilm`；烘焙资源随仓库提供，运行应用无需 Python。为兼容已有编辑，原有本地设置和编辑文件存储路径继续沿用。

```bash
xcodebuild -project modern_UI/Spektrafilm/Spektrafilm.xcodeproj \
  -scheme SpektrafilmTests -configuration Debug \
  -derivedDataPath modern_UI/Spektrafilm/build/DerivedData test
```

部分测试依赖外部相机素材，缺少时会跳过；有跳过项目的通过结果不代表完整素材覆盖。实现说明见 [ARCHITECTURE.md](ARCHITECTURE.md) 和[前端说明](modern_UI/Spektrafilm/README.md)。

[发布页面](https://github.com/LittleSixNine/FrameMatter/releases) · [问题反馈](https://github.com/LittleSixNine/FrameMatter/issues) · [源码](https://github.com/LittleSixNine/FrameMatter)

FrameMatter 的构建独立于上游安装包，不继承上游的 Developer ID 签名或 Apple 公证。CLI／MCP 默认关闭，在“设置 → 智能体”开启；该面板提供 `framematter` 命令和当前 MCP 配置。

## 原作者与许可

FrameMatter 新增代码及对上游代码的修改贡献：Copyright © 2026 LittleSixNine，依 GPL-3.0-or-later 授权。此声明仅覆盖这些贡献；上游代码和第三方素材保留原有版权、署名及许可。历史提交中的“六九”与 LittleSixNine 为同一贡献者。具体范围见 [版权与贡献说明](COPYRIGHT.txt)。

| 部分 | 作者／来源 | 许可 |
|---|---|---|
| 原始应用、原生 C++/Metal 移植及四款黑白胶片配置 | [Hanze Qiu／SpektraLab](https://github.com/JamesQiu2005/SpektraLab) | GPL-3.0-or-later；配置数据保留其原始声明 |
| 胶片模型、实测彩色配置、印放 LUT | [Andrea Volpato／spektrafilm](https://github.com/andreavolpato/spektrafilm) | 代码 GPL-3.0-or-later；配置与 LUT 为 CC BY-SA 4.0 |
| FrameMatter 新增功能 | [LittleSixNine](https://github.com/LittleSixNine/FrameMatter) | GPL-3.0-or-later |
| 灰尘与纤维扫描素材 | [Daniela Ivanova／Scans of film damage](https://doi.org/10.6084/m9.figshare.21803292) | CC BY 4.0；裁切与提取修改记录随应用提供 |
| 划痕算法参考 | [FilmDamageSimulator](https://github.com/daniela997/FilmDamageSimulator) | MIT |
| DSEG 字体 | [Keshikan／DSEG](https://github.com/keshikan/DSEG) | SIL Open Font License 1.1 |
| Metal C++ 绑定 | Apple／metal-cpp | Apache-2.0 |

完整许可和源码链接见 **FrameMatter → About FrameMatter** 及源码中的许可文件。README 与应用统一使用 FrameMatter 图标。FrameMatter 是独立衍生项目，并非 SpektraLab 或 spektrafilm 的官方发布版本；完整 Git 历史与原作者署名均保留。
