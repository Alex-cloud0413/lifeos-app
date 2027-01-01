# 个人版 2.0 界面资源

- **应用图标**　Mac 和 iPhone 共用 [Icon Composer 配置](../Config/AppIcon.icon/icon.json)和[四色圆环与勾形路径](../Config/AppIcon.icon/Assets/Check.svg)。[配色与设备回读](foreground-sync.md)记录了色值、参考来源和真机图标。
- **界面标记**　[DaylineMark](../Design/DaylineDesign.swift) 绘制应用内标志。[TaskPalette](../Design/TaskPalette.swift) 定义四色加号与状态颜色，浅深色文字使用[颜色资源](../Design/Assets.xcassets/)。
- **字体与符号**　界面使用系统字体和 SF Symbols，仓库不分发字体文件。
- **纸纹素材**　仓库保留[使用图像生成工具制作的静态纸纹](../Design/Assets.xcassets/PaperTexture.imageset/paper.png)。个人版的 `PaperSurface` 使用系统背景色。

## 重新生成兼容图标

在仓库根目录使用 [AppKit 绘制脚本](../scripts/make_icon.swift)生成 PNG。

```sh
swift scripts/make_icon.swift App/Assets.xcassets/AppIcon.appiconset
```

修改图形时同步核对矢量路径、兼容 PNG 和应用内标记。项目自有代码、图标绘制和文档采用 [MIT 许可证](../LICENSE)，纸纹作为项目素材一同提供。

## 纸纹生成提示词

```text
Square seamless static background texture for a premium minimalist task app. Pure white paper filling every edge, sparse shallow softly wrinkled creases and nearly invisible fibers. Neutral monochrome, extremely high-key diffuse light, whisper-soft shadows. No beige, blue, purple, dirty speckles, hard folds, vignette, borders, objects, text or logos. Calm writing surface suitable beneath small black UI text.
```
