# Mac 与 Windows 互传半格

在 Mac 上运行 [PairTransfer.swift](PairTransfer.swift)，需要 Swift 工具链。脚本只转移半格定义和编辑参数，原图请另行复制。两张原图放在同一个文件夹里，保留文件名，避免同名。半格文件可能包含原来的目录名，只发给可信设备。

以下步骤适用于 Mac Build 6 和已支持这些调色工具的 Windows 版本。较早的 Windows 版本可能会忽略它不支持的调色项。

## 从 Mac 到 Windows

先在 Mac 保存编辑。要带上整组调色，请在原存储位置打包。先把半格文件单独拷到桌面再打包，可能找不到与它配套的编辑记录。

在访达按 ⇧⌘G，前往 `~/Library/Application Support/`。按实际编辑位置选源文件。

| 编辑位置 | 半格文件 | 脚本查找整组编辑的位置 |
| --- | --- | --- |
| Build 6 项目 | `FrameMatter/Projects/<项目 UUID>/Pairs/` | 同一项目的 `Edits/` |
| Build 6 全局 | `FrameMatter/Sidecars/Pairs/` | `FrameMatter/Sidecars/` |
| 旧版 | `SpektraLab/Sidecars/Pairs/` 或 `SpektraLab/Projects/<项目 UUID>/Pairs/` | 对应的旧版全局或项目目录 |

项目文件夹以 UUID 命名，可在其中的 `project.json` 查看项目名。项目副本和全局副本可能同名，项目只读自己的编辑记录。新版全局目录缺少编辑时，脚本也会检查旧目录。若迁移前后的路径不同，只在两份半格文件同名且内容完全相同时使用旧路径对应的记录。

在脚本所在目录运行以下命令，将示例路径换成实际路径。输出目录要已存在，输出文件要用新名字。

```sh
swift PairTransfer.swift pack "/原位置/双格.spektrapair" "/转移目录/双格.spektrapair"
```

如果终端提示「未找到整组设置」，输出只含布局和单格编辑。需要整组调色时，先检查选择的项目和源文件。已经漏掉整组编辑的旧包，需要从仍有这些编辑的 Mac 原项目重新打包。

把打好的文件与原图放到 Windows 同一目录。在效果页的半格区域选择「导入半格文件」。程序按文件名匹配原图，找不到时会请你定位。打开后核对两格顺序、裁剪和整组调色。

## 从 Windows 到 Mac

在 Windows 效果页的半格区域选择「导出半格文件」。使用脚本时可以留空「Mac 原图目录」。把文件和两张原图传到 Mac。即使已填 Mac 路径，也要运行 `unpack` 才能把内嵌的整组调色拆成 Mac 可读取的编辑记录。

**想与现有编辑隔离时，建议直接创建新项目。**

```sh
swift PairTransfer.swift unpack "/转移目录/双格.spektrapair" "/Mac 上的原图目录" --new-project "半格回传"
```

脚本在 `FrameMatter/Projects/` 下创建一个新 UUID 目录，写入 `project.json`、`Pairs/` 和 `Edits/`。项目队列只含这组半格，原图仍在原位置。重新打开 Mac 版，在项目列表按名称查找。即使项目同名，也不会覆盖旧项目。

**想把半格添加到已有项目时，先按默认方式导入。**

```sh
swift PairTransfer.swift unpack "/转移目录/双格.spektrapair" "/Mac 上的原图目录"
```

默认新建在 `~/Library/Application Support/FrameMatter/Sidecars/Pairs/`，对应的整组编辑保存在上一级 `Sidecars/`。终端会打印新半格的完整路径。在 Mac 版将这份半格文件添加到目标项目，或新建项目时导入原图目录。脚本不会直接改动已有项目的队列。若在该项目中已经单独编辑过原图，Build 6 打开半格时会优先采用原图自己的解码和裁剪，建议用独立项目核对转移结果。

## 兼容范围

- 旧命令末尾的可选 `Sidecars` 目录仍然有效。显式指定后只使用该全局目录。例如给旧版 Mac 导入时，在默认的 `unpack` 命令末尾追加 `"$HOME/Library/Application Support/SpektraLab/Sidecars"`。不要把项目的 `Edits` 目录当作 `Sidecars` 传入。
- 保留左右格顺序、间距、旋转、摆位、单格几何裁剪、打印微调、曝光和调色。脚本转换输入冷暖与色调、阴影和高光平衡、色轮强度、点颜色、柔光镜尺度、漏光方向和纹理翻转的两端表示。Build 6 在半格模式下使用每格的裁剪，并会在编辑器中重置整组几何裁剪。整组裁剪值仍会写入转移时的编辑记录。
- 不转移原图身份记录、单格测光缓存和双重曝光引用的第三张照片。已设定的片号和片边种子会保留。尚未初始化的片边在 Windows 首次打开时会生成片号和种子。不同平台的解码和预览可能有差异。
