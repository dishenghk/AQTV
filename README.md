# AQTV

原生 **Apple TV（tvOS 17+）** 第三方夸克网盘影院客户端，使用 **SwiftUI + UIKit + KSPlayer（VideoToolbox / Metal / FFmpeg）** 构建，针对 Siri Remote 焦点导航与大屏观影体验深度打磨。

![AQTV Preview](assets/preview.png)

> **免责声明 / Disclaimer**
> 本项目为非官方第三方开源客户端，仅用于技术学习与个人自建部署，与夸克官方无任何关联。项目仓库不包含任何官方私有凭据或商标素材，请自行遵守相关服务条款。

---

## 核心特性

- **原生 tvOS 影院体验**
  - 悬浮暗烟熏毛玻璃侧边栏（展开/收起自适应高度，支持方向键/右键/确认键/返回键丝滑切换）
  - 沉浸式首页 Hero 舞台、最近观看续播、自然排序文件浏览器（支持筛选、排序、网格/列表视图切换）
  - 原生 3 层 3D 视差 App Icon 与 Top Shelf 视觉资产
- **双引擎专业播放器**
  - **智能双引擎**：HLS 流媒体走 `KSAVPlayer` + Apple 原生自适应前向缓冲（支持暂停继续缓存）；MKV / 原画直链走 `KSMEPlayer`（FFmpeg + VideoToolbox 硬件解码 + Metal 渲染）
  - 支持 **4K / 杜比视界 / HDR**、动态范围与帧率自动匹配、无 4K 权限账号自动降级
  - **Siri Remote 精细播控**：轻点左右快进/快退 15 秒、长按右方向键 2.0x 临时倍速、触控板与方向键拖拽预览、下拉呼出倒序选集条、**纯播放态 2.5 秒双击返回防误触**
  - 右下角可切换半透明「统计信息」面板（解码通路、分辨率、实时帧率/丢帧、码率、网速、缓冲健康度）
  - 支持内嵌字幕（含 PGS/ASS）及同目录 / `Subs` 子目录外挂字幕自动发现与时间轴偏移微调
- **本地磁盘缓存持久化**
  - 内置轻量级纯 Swift 本地回环代理（`LocalMediaCacheProxy`）+ `Library/Caches` 磁盘缓存引擎（`MediaDiskCacheManager`）
  - 采用去签名稳定缓存键，误退重进即使重新签发播放地址仍可直接命中本地已缓存分片
  - 完善的容量与数量治理策略：原子落盘、7 天 TTL 过期清理、影片数量 LRU 上限、总容量 LRU 上限（默认 2 GB / 最近 5 部）、设备剩余空间低于 1 GB 红线自动保护，支持在「我的 -> 缓存持久化」实时查看与一键清理
- **网盘追剧订阅（近 7 天增量更新）**
  - 左侧订阅页自动聚合近 7 天新增剧集，右侧实时预览新增文件与缩略图
  - 严格增量转存（`save_all: false` + 非空 `fid_list` 校验），自动匹配已有剧集目录，杜绝误触发全量重复转存

---

## 环境要求

- macOS 14+ & Xcode 15+（需安装 tvOS SDK）
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）
- Apple TV 4K（tvOS 17+）或 Xcode tvOS Simulator

---

## 快速开始

### 1. 拉取依赖并生成工程

```bash
git clone https://github.com/dishenghk/AQTV.git
cd AQTV
./scripts/bootstrap.sh
```

脚本会自动拉取锁定版本的 `KSPlayer` 与 `FFmpegKit` 到 `Vendor/` 目录，并运行 `xcodegen generate` 生成 `AQTV.xcodeproj`。

### 2. 配置本地 API 凭据（可选）

> 不配置凭据也可直接构建运行，在登录页点击 **「体验演示影院」** 即可体验全部 UI、播放器与测试能力。

如需登录真实网盘，请复制模板并填入自行获取的配置：

```bash
cp AQTV/Resources/QuarkSecrets.example.plist AQTV/Resources/QuarkSecrets.plist
```

编辑 `AQTV/Resources/QuarkSecrets.plist`（该文件已被 `.gitignore` 严格忽略，切勿提交到公开仓库），填入：
- `QUARK_API_HOST`
- `QUARK_TOKEN_HOST`
- `QUARK_CLIENT_ID`
- `QUARK_SIGN_KEY`

修改完后重新运行一次 `xcodegen generate`（确保 plist 被加入工程资源）。

### 3. 运行单元测试

```bash
DEST=$(xcrun simctl list devices available "Apple TV" | grep -m1 -oE '[0-9A-F-]{36}')
xcodebuild -project AQTV.xcodeproj -scheme AQTV \
  -destination "platform=tvOS Simulator,id=$DEST" \
  test
```

### 4. 部署到 Apple TV 真机

1. 用 Xcode 打开 `AQTV.xcodeproj`，在 `Signing & Capabilities` 中选择你的 Apple 开发者账号（免费个人 Apple ID 也可自签名 7 天）。
2. 选择局域网内配对好的 Apple TV 真机，点击 Run（`⌘R`），或使用命令行构建安装：

```bash
xcodebuild -project AQTV.xcodeproj -scheme AQTV -configuration Debug \
  -destination "platform=tvOS,id=<YOUR_APPLE_TV_UDID>" \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates build
```

---

## 目录结构

```text
AQTV/
├── AQTV/
│   ├── App/                 # 应用入口、全局状态、悬浮侧边栏
│   ├── Core/
│   │   ├── Networking/      # API 客户端、请求签名、数据模型
│   │   └── Storage/         # Keychain、设置存储、观看记录、磁盘缓存与本地代理
│   ├── Features/
│   │   ├── Home/            # 影院首页与 Hero 舞台
│   │   ├── Subscriptions/   # 近 7 天订阅增量更新模块
│   │   ├── Files/           # 网盘文件浏览、筛选与排序
│   │   ├── Player/          # KSPlayer/AVPlayer 双引擎播放器、拖拽预览、字幕
│   │   ├── Search/          # 全局搜索
│   │   ├── Profile/         # 账号信息、解码与缓存设置
│   │   └── Shared/          # 主题、玻璃态组件与通用卡片
│   └── Resources/           # BrandAssets 图标、Info.plist、凭据模板
├── AQTVTests/            # 单元测试（签名、自然排序、字幕、抽帧、订阅、磁盘缓存）
├── scripts/bootstrap.sh     # 一键拉取依赖与生成工程
└── project.yml              # XcodeGen 工程声明
```

---

## 致谢与协议

- 播放器核心基于 [KSPlayer](https://github.com/kingslay/KSPlayer) 与 [FFmpegKit](https://github.com/kingslay/FFmpegKit)。
- 本项目遵循 **GNU General Public License v3.0** 协议开源，详见 [LICENSE](LICENSE)。
