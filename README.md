# MetalTabbar

**用 SwiftUI 和 Metal 实现的 iOS 浮动玻璃标签栏。**

`SwiftUI` · `Metal` · [MIT](LICENSE)

已验证支持 **iOS 15–27.x**。

## 效果演示

**标签切换与胶囊动效**

https://github.com/user-attachments/assets/b79b6cbb-526a-4185-b99b-27011cde2c16

**底栏近景与实时背景折射**

https://github.com/user-attachments/assets/678fe98f-98ca-47bf-84fb-007b9b63ee17

MP4 文件：[标签切换](docs/metaltabbar-demo.mp4) · [背景折射](docs/metaltabbar-demo-2.mp4)

## 特性

- **玻璃折射** · 通过 `GlassBackdrop` 采样背景，绘制栏底和选中胶囊。
- **拖动与回弹** · 选中胶囊随手势滑动，通过弹簧动画回到对应位置。
- **SwiftUI 状态驱动** · 通过 `Binding` 管理选中项，可为每个标签保留独立的页面状态。

## 接入

当前版本处于阶段 0。将三个 Swift 文件加入包含背景采样和渲染实现的 `GlassKit` Swift Package target，再用 `.copy(...)` 将 `Resources/TabThumb.msl` 加入该 target 的资源列表，供 `Bundle.module` 加载。

用 `.glassTabBar(selection:items:)` 为当前视图添加标签栏。

```swift
import GlassKit
import SwiftUI

struct Tabs: View {
    private enum Page: Hashable { case home, profile }

    let backdrop: GlassBackdropTexture
    @State private var selected: Page = .home

    var body: some View {
        GlassBackdrop(texture: backdrop) {
            Text(selected == .home ? "首页" : "我的")
                .glassTabBar(selection: $selected, items: [
                    GlassTabItem("首页", systemImage: "house", value: .home),
                    GlassTabItem("我的", systemImage: "person.crop.circle", value: .profile)
                ])
        }
    }
}
```

需要为不同标签创建独立页面时，使用 `GlassTabView(selection:items:content:)`。

## 源码

| 文件 | 职责 |
| --- | --- |
| [GlassTabView.swift](GlassTabView.swift) | 标签栏布局、选择和交互 |
| [TabThumbMotion.swift](TabThumbMotion.swift) | 选中胶囊的移动、拖拽和回弹 |
| [TabThumbSurface.swift](TabThumbSurface.swift) · [TabThumb.msl](Resources/TabThumb.msl) | Metal 材质与折射绘制 |

## 开源许可

开发者为 **SHTM**。本项目采用 [MIT 许可证](LICENSE)。
