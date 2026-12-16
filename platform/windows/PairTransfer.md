# Mac 与 Windows 转移半格

半格文件引用原图，不包含原图本身。请保留两张原图的文件名，把文件和照片一起传输。Mac 会分开保存半格与整卷编辑记录。附带的 [PairTransfer.swift](PairTransfer.swift) 使用 Mac 的 Sidecar.key 规则查找和创建这两部分，不修改已有项目。

### 从 Mac 到 Windows

1. Mac 上在访达按 Command+Shift+G，前往 `~/Library/Application Support/SpektraLab/Sidecars/Pairs`。
2. 只转移布局与两格编辑，直接复制对应的 .spektrapair。想同时携带整卷编辑，在本目录运行下方命令，替换路径。输出文件必须是新文件。

```sh
swift PairTransfer.swift pack "/原半格文件路径/原片.spektrapair" "/转移目录/双格.spektrapair"
```

3. 在 Windows 的文件菜单选择“导入半格文件”，也可把文件拖进编辑窗口。同目录会按文件名匹配原图，找不到时手动定位。导入创建独立副本，不改原文件。原图重名时请先区分文件名。

### 从 Windows 到 Mac

1. 在效果页半格区域点“导出半格文件”。如果知道目标 Mac 文件夹的绝对路径，可填入“Mac 原图目录”。这样可以直接把文件复制进 Mac 的 Pairs 目录，再在 Mac 版打开原图目录。为避免覆盖，使用新的文件名。
2. 原图位置不同或需要携带共享调色时，优先使用下方命令。它会按文件名核对两张原图，把路径改为 Mac 本地路径，并在当前用户的 Mac 应用数据目录创建新的项目和随附设置。原图目录应包含两张图。

```sh
swift PairTransfer.swift unpack "/转移目录/双格.spektrapair" "/Mac 上的原图目录"
```

3. 在 Mac 版重新打开原图目录。使用命令需要 Swift 工具链。默认只交换两张原图，不自动带入双曝引用的第三张照片。部分平台独有的显影选项不保证完全相同。若不希望转移时暴露原目录名称，请留意 JSON 中的路径。
