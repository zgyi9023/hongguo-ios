# 红三方（Mac / iOS / Apple TV）

> 本仓库是 [OOIUa/hongguo-ios](https://github.com/OOIUa/hongguo-ios)（有个果 iOS）的个人改版，基于上游 commit `d43e4ed`，按 **GPL-3.0-only** 分发，保留上游 LICENSE、第三方通知与归属链接。非官方客户端，与红果短剧及其运营方无隶属关系。Android 版在 [zgyi9023/hongguo-android](https://github.com/zgyi9023/hongguo-android)（上游 [OOIUa/hongguo-android](https://github.com/OOIUa/hongguo-android)）。

## 下载

- **Mac 版（当前发布）**：[GitHub Releases 最新版](https://github.com/zgyi9023/hongguo-ios/releases/latest)，下载 `hongsanfang-mac-<版本>.zip`，解压把「红三方.app」拖进「应用程序」。macOS 13+，Apple Silicon 验证。
- **Apple TV 版（tvOS 17+）**：[GitHub Releases](https://github.com/zgyi9023/hongguo-ios/releases) 下载 `hongsanfang-tvos-<版本>.ipa`（未签名），用 atvloadly 等侧载工具签名安装；免费 Apple ID 签名 7 天有效，atvloadly 常开可自动续签（每台设备最多 3 个侧载 App）。顶部 Tab：推荐轮播（上下键切剧、静音预览、确认播放）/ 发现 / 搜索 / 排行 / 历史（独立一级页，手动同步按钮）/ 片单 / 我的（扫码登录、自动同步开关、弹幕设置、画质提升开关与强度、背景音压低档位）；播放页左右快进退 10 秒、上下切集、选集面板带已看标记、弹幕/倍速/清晰度/画质提升/背景音压低。离线下载在 tvOS 不提供，观看记录靠云端自动同步。
- **iOS 版：暂未发布。** 代码路径保留（与 Mac 共用源码），发布前应用内更新检查指向本仓库、暂无 iOS 清单时会优雅报错；全能签源 `distribution/source.json` 为占位、暂无条目。

### Mac 安装说明

Mac 包为 ad-hoc 签名（无开发者团队签名），首次打开若被 Gatekeeper 拦截：右键 App →「打开」；仍拦截则终端执行：

```bash
xattr -dr com.apple.quarantine /Applications/红三方.app
```

升级直接下载新 zip 覆盖替换旧 App，本地历史/收藏/登录态保留。应用内「我的 → 关于软件 → 检查更新」指向本仓库发布页（Mac 不走 iOS 的全能签 IPA 流程）。

账号加密密钥说明：ad-hoc 签名的 Catalyst App 无钥匙串 entitlement（实测 `SecItemAdd` 返回 -34018），Mac 版把账号加密密钥存 App 容器内文件（目录 0700、文件 0600、排除备份）。这弱于系统钥匙串——能读你用户目录的人理论上能读到密钥；将来有开发者签名可迁回钥匙串，旧数据仍可解密。iOS 路径仍用系统钥匙串，不受影响。

## 改版内容（Mac Catalyst 优先，iOS 代码路径保留）

- 开启 Mac Catalyst（macOS 13+），窗口最小 900×600；应用改名「红三方」，Bundle ID `com.hongguo.hongsanfang`，图标为官方播放环轮廓的红橙粉渐变 + 底部三点；关于页开源/发布/下载指向自有仓库并保留上游归属行。
- 选集已看标记：存量按进度推算（看到第几集、之前算已看），之后实际起播过的逐集记录，跳集不误标跳过的集；云历史合并播种；删/清历史同步清标记（含收藏副本）；详情页、播放器选集网格已看集变暗 + 右下对勾徽标，投屏选集带「（已看）」后缀。多季各季独立 drama ID、按各季进度与标记显示。
- 发现页分类分页修复：默认排序改热度（原「最新上架」上游池子仅约 35 部），空页/整页重复且游标前进时有界续扫，不再两页到底；手动选「最新上架」仍可用。
- Mac 资源优先：试看/下一集预加载默认关（设置里可开）、图片缓存上限下调（内存 16MB/磁盘 100MB）、封面预取 9→4、弹幕限 30fps 且同屏上限 60 条；窗口非激活时停首页试看；播放缓冲维持 3 秒上限。
- Mac 验证码登录密钥存储修复（0.1.1）：见上「账号加密密钥说明」。
- 选季浏览（0.1.3）：点季只切换选集网格浏览该季集数、不自动播放，点具体集数才播；播放季红底、浏览季描边，文案标明当前/浏览季。
- Mac 桌面化第一期（0.2.0）：左侧边栏主界面（可收起、记住状态）；推荐 feed 滚轮/↑↓ 切条；播放页视频居中、选季选集在视频下方可折叠（弹幕/评论页签同区）；桌面控制条（进度拖动+悬停时间、音量、倍速、清晰度显示实际档位如「自动 · 1080p」、弹幕开关、全屏）；键盘空格/←→快退快进/↑↓切集/F 全屏/M 静音/[ ] 倍速/Esc；鼠标手势（按住 2 倍速、左右拖进度、上下滑切集、滚轮切集，可在选集区底部关闭）；换集上下滑动效（减弱动态效果时降级）；选季条左右箭头+鼠标拖动横滑。弹幕按视频高度自适应字号、深描边+阴影、只铺画面区，新增显示区域（顶部/全屏/底部）设置。
- Mac 桌面化第二期（0.3.0）：找剧页顶部常驻搜索（回车搜索、Esc 清空）+ 类型/全部筛选组横条 + 海报墙（窗口自适应列数、悬停放大与播放钮、已看进度角标、海报按卡片尺寸降采样解码）；搜索结果海报墙；排行榜双列榜单；新剧/收藏/历史桌面网格，收藏历史右键菜单（继续播放/详情/移除）；片单去掉手机滑动分页；下载页卡片网格（整剧卡片+集数按钮、右键删单集）；详情页双栏比例优化（左信息栏含播放钮、右选季选集，Esc/⌘[ 返回，窄窗单栏）；我的/设置限宽居中。
- 编码探查（0.3.0 附带结论）：游客下 Android/TV/iOS 设备画像、device_level 1/3、fallback 地址全部 codec_type 变体（0/1/2/3/4、force_codec=h264）均无 H.264 档，服务端只下发 HEVC（bytevc1/h265，低档部分为不可解码 bytevc2）；最高档 1080p 码率约 0.56–0.61Mbps，自动已选可得最高档，清晰度上限在服务端码率。DEBUG 构建保留档位探针（HONGSANFANG_DEBUG_CODEC_PROBE）。
- 画面锐化（0.3.1，Mac）：播放页清晰度菜单与设置页「画质与倍速」新增锐化滑杆 0–100，默认 35、记住设置，0 为关闭走原生画面零额外开销。实现为 AVPlayerItemVideoOutput 取 NV12 帧 + Metal luma unsharp-mask shader（按帧 YCbCr 矩阵附件转 RGB，0.3.4 修复 limited-range 色度未展开的色彩变淡、开/关色彩一致；Retina 物理像素、弹幕仍在最上层）；进画中画/后台听剧自动回退原生层。服务端码率上限不变，锐化只提升边缘细节，过高会放大噪点。
- Apple TV 完整版（tvOS 0.1.0）：同仓新增 appletvos 平台与焦点引擎 UI（推荐轮播/发现/搜索/排行/片单/我的/播放页遥控语义），扫码登录，自动同步默认开可关+手动同步按钮，分层图标与 Top Shelf；WebKit 官网登录、通知提醒、DLNA 投屏、离线下载在 tvOS 条件编译关闭。
- Apple TV 画质提升（tvOS 0.1.3）：移植 Mac Metal 锐化管线（NV12 直通、亮度 unsharp），默认开启、强度适中（45，大屏距离远略高于 Mac），「我的 → 画质提升」与播放菜单均可开关/调强度（弱/适中/强/很强），关闭走原生画面零开销；附带低码率去块软阈值，渲染上限 1080p；0.1.4 修复锐化管线 limited-range 色度未展开导致的色彩变淡（按帧的 YCbCr 矩阵附件选 709/601/2020 系数、去掉饱和增强，开/关色彩一致只边缘更清晰）；同版修复播放菜单（画质/倍速/清晰度）选择时闪烁（系统 Menu 改自绘稳定面板、打开期间不自动隐藏控制栏），页面/面板切换加苹果风格过渡（选集右滑、菜单上滑、控制栏淡入上移、Tab 淡入，尊重「减弱动态效果」）（源流最高 1080p 约 0.6Mbps，后处理只改善观感、变不出原始细节）。
- Apple TV 布局缩放（tvOS 0.1.2）：推荐页按可用宽度等比分配信息区/海报区（40/60）并尊重安全区边距，不再挤出屏幕；发现/搜索/排行/历史/片单统一 90pt 安全边距，海报网格固定 6 列大卡、标题字号放大，1080p 与 4K 输出均完整显示；卡片焦点改橙色描边+轻微放大、去掉原生白色焦点罩（历史/发现/排行/片单统一）；播放控制栏收进安全区且遥控焦点可逐钮移动（确认键唤出、左右选择、返回收起，选集面板可聚焦）；历史独立为一级 Tab（推荐/发现/搜索/排行/历史/片单/我的），手动同步按钮在历史页右上角，片单保留收藏/点赞/预约切换。
- Apple TV 修复（tvOS 0.1.1）：推荐轮播预览有声无画（预览层挂载条件死锁）与未静音修复，预览默认静音、进播放有声；分层图标/Top Shelf 换红三方红渐变播放环+三点；tvOS 产物名改 ASCII（Hongsanfang，显示名仍红三方），atvloadly 侧载不再需重打包，覆盖安装后主屏图标若未刷新重启 Apple TV 即可。选集/季标签/按钮焦点改橙色描边+轻微放大（去掉白色糊块）；播放页控制栏横排单行、确认键进焦点模式方向键选按钮、返回收起、闲置自动隐藏；发现/排行/片单等 Tab 页去背景大字水印、深色背景、海报墙收紧铺满。短信登录：tvOS 补文件密钥兜底（免费签名无钥匙串 entitlement，与 Mac 同源）、获取验证码按钮可用条件放宽、平台验证时引导扫码、错误提示带错误码。
- 播放记录自动同步（0.3.3，Mac）：此前进度上报默认关闭、进片单/历史页不拉云端，跨设备记录容易对不上。改为自动同步默认开启（播放中/暂停/退出上报，启动/回前台/进片单与历史页自动拉取合并，联网恢复重试失败同步），设置中「自动同步播放记录」可手动关闭（关闭后不上报不拉取、本地记录照常），历史页新增「手动同步」按钮显示同步中/上次同步时间/失败重试，关闭状态下仍可单次触发。
- 推荐 feed 操作按钮移位（0.3.2，Mac）：收藏/评论/选集从画面右侧竖排移到画面左下角横排胶囊（半透明深底+描边、悬停加深），贴合视频画面左缘、位于标题与「立即播放」之间不遮挡；iOS 保持右侧竖栏，播放页下方选集/评论区不变。
- 背景音压低（tvOS 0.1.5 / Mac 0.3.5）：设置「声音 → 背景音压低」自动/关/弱/强/AI增强，播放菜单可快速切换、记住档位，默认自动（高性能设备强档、低性能弱档），关档原生声音零开销。实现为现有音频 tap 内 Mid/Side + 谱中心掩膜（STFT 1024，约 16ms 延迟）+ 90Hz 高通 + 对白频段轻提，再接已有响度限幅；合成对白+BGM 实测弱档压 BGM 约 6.4dB、强档约 8.3dB。AI增强（DeepFilterNet3）spike 结论：压制过强（停顿段 BGM 近乎抹除、对白电平约 -3dB、单声道化），未达可发质量，本版模型未并入，选 AI 时降级为强档并明示；模型约 4.2MB（CoreML FP16，MIT/Apache-2.0 双许可），后续按需下载并入。听感待实机验证。
- 剧集更新滞后修复（tvOS 0.1.6 / Mac 0.3.6）：详情内存缓存此前 6 小时，手机端已更新、Apple 端还显示旧集数。改为 10 分钟；卡片/追更记录已知集数多于缓存时，缓存满 60 秒即绕过现拉（60 秒下限防止「全 X 集」含未播集数导致每次打开都请求）；部分响应不再覆盖更全的缓存选集。tvOS 进历史/片单页新增触发追更集数刷新（此前只同步观看历史；Mac/iOS 片单页原有触发，10 分钟节流）。首页启动缓存卡片 24 小时→2 小时，集数角标不再滞后一天（新 feed 本就在其后刷新覆盖）。临时办法（旧版）：杀掉 App 重开清内存缓存即可看到新集。
- Apple TV 推荐构成与预览声音（tvOS 0.1.7）：推荐页此前走 short_play 分类浏览、写死只有真人短剧；改为与手机/Mac 相同的混合推荐频道（GuessPager，tab_type 16），真人剧与漫剧交错，登录态/曝光上报与首页一致。推荐预览改默认有声，信息面板新增静音/取消静音按钮（方向键可达、状态持久化、切剧保持），进全屏播放音量一致。Mac 推荐本就是混合频道，无此问题。
- Apple TV 推荐页遥控与播放修复（tvOS 0.1.8）：推荐页上下键此前同时移动菜单焦点并切换上下部剧（整页 onMoveCommand 与焦点引擎双触发）。改为模式分离：焦点在信息面板按钮区时方向键只移动焦点；预览画面为独立焦点区，焦点移到画面时上下切剧、确认播放、左键回按钮区。立即播放此前对部分推荐卡返回空（预览靠首集 VID 已在播、详情目录接口却返回空），改为优先复用预览已加载的详情并交接已缓冲播放器，详情仍取不到时以首集 VID 兜底进播放，不再空返回。
- Apple TV 选集面板内选季（tvOS 0.1.9）：播放页选集面板顶部加季标签行（多季才显示，单季不占位），与详情页同一套逻辑——点季只浏览该季集数不自动播放，点集才播放（跨季切换到该季继续，播放季进度先按本季保存）；播放季红底、浏览季描边，文案标明当前/浏览季，已看标记按各季显示，当前播放集标「播放中」。打开面板默认回到播放季、焦点落在当前集，方向键在季标签与集数网格间移动，返回键关面板回控制栏。Mac 播放页此前已有（视频下方选集区内选季、浏览不自动播），本版不发 Mac。
- Mac 体积优化（0.3.7）：0.3.4–0.3.6 的 Mac 包误打成双架构（arm64+x86_64）且未 strip 符号，可执行文件涨到约 44.7MB、zip 约 11MB（0.3.2 时为 arm64 单架构已 strip，zip 约 3.3MB）。本版恢复 arm64 单架构 + Release strip（工程设置 COPY_PHASE_STRIP/STRIP_INSTALLED_PRODUCT 防复发），功能不变。对比同类桌面播放器（短剧播放器 App 本体约 64MB，双架构单文件），红三方本体仍小得多。
- 已知限制：鼠标手势/键盘/全屏需真机手感验证；清晰度上限取决于服务端下发档位。

构建（Xcode，ad-hoc 签名本机运行）：

```bash
xcodebuild -project Hongguo.xcodeproj -scheme Hongguo -configuration Release \
  -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGN_IDENTITY='-' CODE_SIGNING_ALLOWED=YES build
```

> ⚠️ 以下为上游原项目 README（有个果 iOS），其中下载链接、全能签源、徽章均指向**上游原版**，与红三方不是同一应用（Bundle ID 不同、不能覆盖安装），仅作功能与上游说明参考。红三方下载只认本仓库 Releases。

---

<div align="center">

<img src="distribution/icon.png" width="112" alt="有个果 logo">

# 有个果 iOS

**在 iPhone 上发现好剧，随时接着看。**

基于 SwiftUI 与 AVFoundation 构建的原生 iOS 短剧客户端。<br>请求签名、媒体解密、缓存与播放均在本机完成，无需部署服务器或配置 API key。

[![Release](https://img.shields.io/github/v/release/OOIUa/hongguo-ios?label=Release&color=F15A2B)](https://github.com/OOIUa/hongguo-ios/releases/latest) [![iOS](https://img.shields.io/badge/iOS-16.0%2B-000000?logo=apple&logoColor=white)](#下载与安装) [![UI](https://img.shields.io/badge/UI-SwiftUI-F05138?logo=swift&logoColor=white)](#功能一览) [![License](https://img.shields.io/badge/License-GPL--3.0--only-blue)](LICENSE)

[**添加全能签源**](#全能签在线源) · [下载 IPA](https://github.com/OOIUa/hongguo-ios/releases/latest) · [功能一览](#功能一览) · [源码构建](#源码构建) · [反馈问题](https://github.com/OOIUa/hongguo-ios/issues)

</div>

## 下载与安装

发布的是 **无签名 IPA**（iPhone arm64），需要用你自己的签名工具签名后安装。v0.2.0 起支持 iOS 16.0 及以上，旧版需要 iOS 17.0 及以上。

### 全能签在线源

推荐方式：在全能签的「软件源」中添加下面任一地址，之后有新版本会在源里直接显示。三条线路共用一份 `source.json`，加速线路仅为订阅请求添加代理前缀。已使用旧加速地址的用户请重新添加下方地址。

软件源将最新正式版和等待转正的所有 Beta 版放在一起，按构建号（build）从大到小排列，首项可能是 Beta 版。应用内默认只检查正式版。正式版发布后，对应的 Beta 版会从列表移除，仍可在 [GitHub Releases](https://github.com/OOIUa/hongguo-ios/releases) 下载。

| 线路 | 软件源地址 |
| --- | --- |
| 官方 GitHub | `https://raw.githubusercontent.com/OOIUa/hongguo-ios/main/distribution/source.json` |
| 加速一 gh-proxy | `https://gh-proxy.com/https://raw.githubusercontent.com/OOIUa/hongguo-ios/main/distribution/source.json` |
| 加速二 ghfast | `https://ghfast.top/https://raw.githubusercontent.com/OOIUa/hongguo-ios/main/distribution/source.json` |

加速线路由第三方提供，可用性取决于当地网络；连不上时换一条，或切回官方直连。源格式参考[全能签官方源](https://qnq.nuosike.cn/)。

### 手动下载

[v0.2.3-beta.1](https://github.com/OOIUa/hongguo-ios/releases/tag/v0.2.3-beta.1) 为测试版，包含下文的三频道首页、多季选集、本机预约、投屏和下载管理。全能签订阅中可按版本选择，默认应用内更新仍指向正式版。

在 [GitHub Releases](https://github.com/OOIUa/hongguo-ios/releases/latest) 下载 `Hongguo-iOS-<版本>-unsigned.ipa`，同页附有 SHA-256 校验文件和对应源码。

> **已安装旧版？** 覆盖安装即可保留收藏、历史与续播位置。签名时保持相同的 Bundle ID 和兼容的签名配置，否则系统会当成新应用，本机数据和账号登录无法恢复。

应用内「我的 → 关于软件 → 检查更新与全能签源」也能检查新版本：可切换官方与加速线路，下载后核对版本、大小和 SHA-256，再导出给你的签名工具。应用无法自行安装无签名包。

## 功能一览

| 功能 | 说明 |
| --- | --- |
| 首页与推荐 | 首页提供「真人剧」「漫剧」「推荐」三个频道，默认打开推荐。支持本机最近观看一键续播。沉浸暗场首页按观看历史试看，回滑恢复画面和进度，点剧名直达详情。首页下一部预加载默认开启，可在播放设置中关闭 |
| 试看画幅 | 竖屏试看优先居中等比铺满，裁切总量超过 12% 时显示完整画面。正片画幅可在播放器「更多」中单独选择 |
| 发现与搜索 | 左右滑动切换短剧、漫剧和 AI 剧，标题原地缩放。支持按条件筛选、按剧名或关键词搜索 |
| 榜单与剧评 | 演员榜可切换剧星榜、星光榜，点演员即可搜索作品。详情可查看评分、文字剧评与后续页 |
| 剧集详情 | 柔焦头图、左侧完整竖版海报（支持点开看原图）与右侧热度/收藏/剧评数据卡、简介、支持正/倒序切换的选集、相关作品与预约。宽屏并排显示资料与选集，旋转时保留选集位置 |
| 多季选集 | 在详情、播放器和片单的选集面板切换已上线的剧季，按各季进度续播。未上线的季可预约，季号无法确认时不显示切季栏 |
| 本机预约 | 未登录时可在预约榜、详情或选季面板预约。登录后合并查看本机与云端预约，各自独立取消 |
| 竖屏播放 | 顶部点剧名查看详情，底部可选集、开关弹幕和调倍速。原始比例下用模糊背景填充上下留白 |
| 画面比例 | 在「更多」切换原始比例、等比铺满或拉伸填充。拉伸会保留完整画面，人物比例可能变化。评论和画中画保留原始比例 |
| 下载管理 | 从详情页或播放页「更多 → 下载」选择集数和清晰度，在「我的 → 下载管理」播放、重试或删除 |
| 电视投屏 | 播放页「更多」提供 AirPlay 入口和 DLNA 电视控制。投屏期间请保持应用在前台 |
| 边下边播 | 读取视频索引后即可起播，不等整集下完；拖动时按需补齐目标片段，已校验的分块缓存复用 |
| 播放手势 | 轻点显示或隐藏控件；双击任意位置暂停或继续；长按临时加速（至少 2×），长按后左右拖动调整进度；竖屏上下滑动切集；双指外拉清屏 |
| 横屏手势 | 默认左侧上下滑动调亮度、右侧调音量，左右滑动调进度。可在播放设置中将任一侧改为上滑下一集、下滑上一集，或关闭对应手势。轻点画面可查看时间和电量 |
| 播放控制 | 清晰度切换与默认清晰度设置（自动 / 480p / 720p / 1080p，缺档就近回退）、选集面板、无缝自动连播、可选下一集预加载。点击顶部剧名打开详情 |
| 播放倍速 | 0.5× 到 3× 无级调节，支持 0.01× 微调和五个常用倍速。拖动时实时预览，松手保存。「我的 → 软件设置 → 外观设置」可选悬浮玻璃卡（默认）、滚动刻度尺或单手竖滑 |
| 分集评论 | 首页试看和正片均可边看边读评论。竖屏从底部展开，横屏从右侧展开，轻点视频收起 |
| 播放弹幕 | 支持官方表情与文字混排，可调密度、覆盖范围、字号、透明度与速度。20 赞起展示高赞角标 |
| 全屏与小窗 | 横屏播放可锁定防误触，轻点亮度或音量按钮可展开滑杆，长按或上下拖动可直接调节。播放页支持手动小窗，「我的 → 软件设置 → 播放设置」可开启离开应用自动画中画，默认关闭 |
| 片单与历史 | 登录后按剧集合并展示本机与当前账号的收藏和历史。单集看完可从下一集续看，末集标记为已看完。在片单中移除历史只影响这台设备 |
| 观看统计 | 在「我的」查看今日、本周、近 730 天的观看时长及连续观看天数。可在近 16 周热力图上按天查看。首页试看、全屏播放和画中画均按实际观看时间计入，数据保存在本机，可在存储设置中单独清空 |
| 红果账号 | 支持扫码、手机验证码或官网登录。可粘贴以 + 或 00 开头的国际号码，支持 18 个常用区号及自定义区号。账号收藏写入后回读核对，云进度上报默认关闭 |
| 界面风格 | 暖白精修、沉浸暗场、内容卡片三种布局，浅色、深色或跟随系统 |
| iPhone Duo | 用 iOS 27.1 以上 SDK 构建，展开后按内屏尺寸运行；海报网格随屏幕宽度增加列数 |

## 快速上手

1. 从「首页」「发现」或搜索选剧，进入详情后选择集数开始播放。
2. 播放中轻点画面呼出控件，双击任意位置暂停或继续。长按临时加速到至少 2×，长按后左右拖动调整进度。
3. 退出播放器后，在首页或「我的」继续上次的集数与位置。
4. 「我的 → 软件设置」按外观、播放、账号、存储分组，可切换主题样式与外观模式、调整默认清晰度/倍速/弹幕、管理云进度同步，以及按类别查看并清理视频、图片与更新安装包缓存。
5. 「我的」顶部的账号卡片进入红果账号登录。官网会话和手机业务身份分别验证，云账号确认后才开放账号收藏、历史与预约。

### 下载、投屏与上线提醒

- 下载时请保持应用在前台。暂停后继续会重新下载当前集，已完成的分集保留。下载管理仅播放已保存的分集，左滑删除单集，也可删除整剧。下载文件独立于播放缓存，清理缓存不影响下载，卸载会移除本机文件。
- AirPlay 使用系统设备选择器，实际播放能力取决于设备和片源。使用 DLNA 时请将电视和手机接入同一个可信局域网，开启电视的 DLNA 接收功能。下载的剧集也可投屏，控制页可以暂停、调进度、切集和结束投屏。
- 自动搜索 DLNA 设备需要本地网络权限和最终签名支持的[组播权限](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy#Multicast-operations)。搜索不到时，可输入同一子网内电视提供的 HTTP 设备描述地址。只向选定设备提供当前集的临时局域网 HTTP 地址，切集或结束投屏后旧地址失效。请保持投屏控制页在前台。
- 「我的 → 我的预约」可开启本机预约上线提醒。允许通知后，应用打开或回到前台时检查排期，核实正片已上线才会通知。应用关闭时不定时轮询，本机预约不会自动上传。
- 账号暂时无法读取时会保留原资料，可手动重试。网络恢复后会重新验证之前因断网验证失败的账号。观看进度上报开关按账号保存。

## 当前版本边界

- 支持 HTTP 分段读取的普通 MP4 与全样本 CENC 视频，按需下载并解密；索引位于文件尾部也能先读索引再起播。碎片化 MP4、子样本或模式加密暂不支持。
- 当前集的完整分块校验后缓存，退出时保留已完成分块并取消未完成的请求。下一集预加载默认开启（可在播放设置中关闭）：边下边播期间在当前集起播后提前解析下一集索引并预热开头两个分块，手动上滑可直接复用，临近结尾且开启自动连播时自动入队衔接。
- 只在前台播放（小窗除外）。三种风格按 iOS 原生控件适配，共用同一个播放器。
- 本机收藏与历史各最多 200 部，与账号数据分开管理。账号历史读取最近 50 部，预约读取 20 部，收藏展示已读取的批次；不提供完整的云端备份。
- 推荐、真人剧、漫剧三个频道各自记住最近 540 部作品，刷新或重开应用后继续去重；匿名与不同账号分别保存，不上传推荐浏览记录。超过窗口的旧作品仍可能再次出现。
- 本机片单读取失败时保留原文件并暂停写入，可在片单页面重试读取，避免空记录覆盖原数据。
- 账号收藏响应不确定时保留「待核对」状态，不会自动重发收藏请求。
- 云进度上报需主动开启，只上报开启后实际观看的内容，待发送记录按账号隔离并加密保存。

## 源码构建

需要完整 Xcode 及 **iOS 27.1 或更新的 SDK**（`Configuration/Release.json` 的 `minimumBuildSDK`），旧 SDK 构建的包在 iPhone Duo 展开后会按普通 iPhone 尺寸加黑边显示，构建脚本会直接拒绝。部署最低版本 iOS 16.0，无外部 Swift Package 依赖。

```sh
bash scripts/build-unsigned.sh
```

脚本会生成 Xcode 工程、编译 Release 设备目标（关闭代码签名）、打包标准 `Payload/Hongguo.app` 结构，并把 IPA 和 SHA-256 输出到 `dist/`。

在 Xcode 中开发：

```sh
python3 scripts/generate_project.py
open Hongguo.xcodeproj
```

版本号、build、最低系统与更新说明统一在 `Configuration/Release.json` 维护，工程由脚本从中生成。

## 验证

离线测试：

```sh
bash scripts/test-account-rules.sh
bash scripts/test-library.sh
bash scripts/test-watch-stats.sh
bash scripts/test-network.sh
bash scripts/test-media.sh
bash scripts/test-progressive.sh
bash scripts/test-catalog-loader.sh
bash scripts/test-player-session.sh
bash scripts/test-recent-frames.sh
bash scripts/test-level-controls.sh
bash scripts/test-updates.sh
python3 scripts/test-feeds.py
```

实网测试会访问内容源并下载视频，需要显式加 `--live`：

```sh
bash scripts/test-network-live.sh --live
bash scripts/test-media-live.sh --live
bash scripts/test-progressive-live.sh --live
```

测试不需要本人账号，也不会打印设备身份、Cookie、媒体密钥或完整媒体 URL。各版本的验证记录与尚未验证的部分见 [VALIDATION.md](VALIDATION.md)。

## 发布

推送 `v<版本>` 标签后，GitHub Actions 会构建并校验无签名 IPA，上传 Release，再同步全能签软件源与应用内更新清单。完整流程、本机发布与故障恢复见 [RELEASING.md](RELEASING.md)。

## 开源与来源

最初移植自 [OOIUa/hongguo-android](https://github.com/OOIUa/hongguo-android) 0.7.5（`72d5531`），此后随 Android 版本同步功能。应用图标与应用内标识来自 Android 0.7.8（`69c1d5a`）的矢量素材，重新生成方式见 [Branding/README.md](Branding/README.md)。

项目按 GPL-3.0-only 分发，许可证和原作者通知保留在 `Resources/`。签名算法来自 `jackotom/hongguo-drama` 的开源实现，在本机由 JavaScriptCore 执行；设备注册、账号与媒体处理参考 Android 版及其列出的 GPL / MIT 来源。详见 `Resources/ThirdPartyNotices.txt`、`Sources/Networking/PureSign.js` 与各源文件注释。分发安装包时应同时提供对应源码及构建脚本，每个 Release 都附有源码 ZIP。

## Star History

<a href="https://www.star-history.com/#OOIUa/hongguo-ios&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=OOIUa/hongguo-ios&type=Date&theme=dark" />
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=OOIUa/hongguo-ios&type=Date" />
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=OOIUa/hongguo-ios&type=Date" />
  </picture>
</a>
