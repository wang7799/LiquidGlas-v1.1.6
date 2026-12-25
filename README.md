# LiquidGlas v1.1.6

iOS 控制中心**液态玻璃效果 + 音量/亮度百分比**越狱插件（Theos / rootless）。

本仓库是 `LiquidGlas-v1.0.1` 的干净重建：只包含本项目自己的源码，**不含任何参考项目的二进制**，
并通过 GitHub Actions 自动构建 deb 与发布 Release。

## 功能

- **玻璃材质**（`LGGlassMaterial`）：色调体 + 顶部高光渐变 + 圆角 + 细边框，叠加在控制中心面板内容之下，
  幂等、自动跟随尺寸、不拦截触摸。全部由偏好驱动，实时生效。
- **百分比显示**（`LGPercentageDisplay`）：控制中心音量/亮度滑条上的实时百分比，含保底浮层、
  彩色图标、加载横幅等开关。
- 注入目标：`com.apple.springboard` + `com.apple.controlcenter`（见 `LiquidGlas.plist`）。

## 设置项

偏好域 `com.wang7799.liquidglas`（NSUserDefaults，可用任意 plist 编辑器修改）：

| 键 | 类型 | 默认 | 说明 |
|---|---|---|---|
| `enableLiquidGlass` | bool | – | 玻璃效果总开关 |
| `glassOpacity` | 0–100 | 85 | 玻璃透明度 |
| `glassBlur` | 0–50 | 15 | 模糊强度（参考值，公共 API 路线不做真实背景模糊） |
| `glossLevel` | 0–100 | 50 | 高光强度 |
| `cornerRadius` | 0–100 | 25 | 圆角 |
| `colorTint` | "#RRGGBB" | #2563eb | 玻璃色调 |
| `showPercentage` 等 | bool | true | 百分比模块开关（见 `tweak.json`） |

## 构建

**CI（推荐）**：推送到 `main` 即触发 `.github/workflows/build.yml`——
macOS runner + Theos(roothide fork) + iPhoneOS16.5 SDK，rootless 构建 deb，
自动上传 artifact 并创建 GitHub Release（版本 `1.1.6-<run_number>`）。

**本地**（需要 macOS + Theos）：

```sh
export THEOS=/path/to/theos   # roothide/theos 兼容版本
sh build.sh rootless          # 或 rootful / roothide / all
```

产物在 `packages/`。验收：`dpkg-deb -I packages/*.deb && dpkg-deb -c packages/*.deb`。

## 安装

Sileo / Zebra 添加 deb 安装，重启 SpringBoard / 控制中心。

## 与 v1.0.1 的差异

- 移除给所有 `UIViewController` 套渐变层的全局 hook（"某些界面样式崩"的根因）。
- 控制中心玻璃改为材质叠加，不再用 `CAShapeLayer` mask（mask 会遮掉面板内容）。
- 删除未接线的 GLSL 字符串、`LiquidGlassEffectManager`、KVC hook、`BGWidgetRenderer.m`。
- `LiquidGlas.m` → `Hooks/LiquidGlasMain.xm`（Theos 只对 Logos 扩展名做预处理，原 `.m` 写法无法编译）。
- filter plist 命名为 `LiquidGlas.plist`（与 `TWEAK_NAME` 一致，Theos 才会自动安装）。
- 包名保持 `com.wang7799.liquidglas`，与旧版 deb 的升级关系不断裂。

## 已知限制

- 玻璃是 glassmorphism 观感（色调+高光+圆角+边框），不是 iOS 26 真折射/背景模糊——公共 API 路线的天花板。
- 暂不含 PreferenceLoader 设置面板；后续可用 `axs-ios-tweaks` 技能生成面板工程合入。