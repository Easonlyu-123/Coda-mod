> **本仓库是 [zylovehh/Coda](https://github.com/zylovehh/Coda) 的修改版**，基于上游 commit [`eebd510`](https://github.com/zylovehh/Coda/commit/eebd510075a9633616fddd98dde70f18516437be)。
> 仅做下述小改动，其余代码与资源保持原版不变。原项目以 AGPL-3.0-or-later 发布，版权归原作者及贡献者所有，详见 [LICENSE](LICENSE)。

## 本仓库相对上游的改动

1. **播放时不自动熄屏**（`Sources/Coda/Features/Player/PlaybackLifecycle.swift`）：iOS 前台播放时开启 `UIApplication.shared.isIdleTimerDisabled = true`（覆盖歌词页与全屏播放页），暂停或切到后台自动恢复系统自动锁屏；无需额外权限。
2. **洛雪音源优先并按序回退**（`Sources/Coda/Core/Player/Unblock/UnblockResolver.swift`）：由并行赛跑改为严格按「洛雪音源 → pyncmd → 已登录平台 → 其他平台 → 汽水」顺序尝试；洛雪单源超时放宽到 12 秒，增加直链 HEAD 探活；洛雪与 pyncmd 的临时失败不再缓存 10 分钟，其他音源失败记忆缩短到 60 秒；只有所有音源都失败才报播放错误，解决偶发「播放错误、退出重进又能放」的问题。

3. **Apple Music 歌单导入并入「我喜欢的音乐」**（`Sources/Coda/Core/API/AppleMusicPlaylistImport.swift`、`Sources/Coda/Features/Pages/AppleMusicImportSheet.swift`、`Tests/CodaCoreTests/AppleMusicPlaylistParserTests.swift`）：导入时匹配到的歌按各自所属平台直接写入该平台的红心收藏，不再单独生成名为「Apple」的本地歌单；写入使用各平台独立账号会话，不切换当前登录平台；导入后刷新「我喜欢的音乐」与红心状态，并展示收藏成功/失败明细（各平台收藏互相独立）。

4. **底部液态玻璃栏对齐 Apple Music**（`Sources/Coda/Features/IOSMainWindow.swift`、`Sources/Coda/Features/GlassTabBar.swift`、`Sources/Coda/Features/Pages/SearchView.swift`、`Tests/CodaCoreTests/AppleMusicChromeLayoutTests.swift`）：搜索使用系统 `.search` role 并与左侧选中圆球同级（位于 `tabViewBottomAccessory` 胶囊之外），展开态三枚按钮合在同一条液态玻璃 Dock 中；向下滚动收起后变成左侧选中圆球 + 中间迷你播放条 + 右侧独立搜索圆球，迷你播放条与系统标签栏共用液态玻璃表面；搜索页由系统搜索框驱动结果，点搜索圆球即程序化激活搜索并自动弹出键盘、取消后回到原标签；且「推荐 / 我的」按选中状态显式设置主题色标签，修复 iOS 26/27 下「我的」选中不变红；收起态播放按钮加圆形高光、封面加细描边；新增搜索置底的纯逻辑测试。

5. **播放偶发失败与加载缓慢的稳健性修复**（`Sources/Coda/Core/Player/Unblock/AudioSourceHTTPClient.swift`、`Sources/Coda/Core/Player/Unblock/LXMusicUnblockSource.swift`、`Sources/Coda/Core/Player/Unblock/UnblockResolver.swift`、`Sources/Coda/Core/Player/PlayerService.swift`、`Tests/CodaCoreTests/AudioSourceRetryTests.swift`）：音源请求对 408/429/5xx 与超时/断线自动重试一次；HEAD 探活只淘汰确定失效的 404/410，不再把需要播放 Referer 的 403 直链误判为死链；洛雪摘取服务整轮失败后短暂退避并换档位再试一次，平台失败记忆缩短到 8 秒，全部音源一轮全空时清除失败记忆并完整重试一次再提示无法播放；平台直链下载失败时也允许救援换源一次；汽水直链任意报错都继续走其它音源；整轮音源全空时清失败记忆最多再完整换源重试两轮，全部失败也停在当前歌曲并提示重试，不再自动跳到下一首；新增重试判定与探活判定的逻辑测试。

6. **播放页「…」菜单项可点开**（`Sources/Coda/Features/Player/NowPlayingView.swift`）：iOS 26/27 下 SwiftUI `Menu` 在全屏播放页内存在命中测试异常（菜单能弹出、按压有动画却不执行动作），改用 UIKit 原生 `UIMenu` / `UIAction` 呈现与上游一致的原生浮层菜单，保留播放控制、歌词来源、歌词时间微调、睡眠定时、前往专辑/歌手、分享、下载、复制链接等全部条目且各项均可正常触发。

7. **长按搜索圆球语音搜歌（新 Siri 灵动岛液态玻璃）**（`Sources/Coda/Features/VoiceSearchOverlay.swift`、`Sources/Coda/Features/VoiceSiriGlass/`、`Sources/Coda/Features/IOSMainWindow.swift`、`Sources/Coda/Features/Pages/SearchView.swift`、`Sources/iOS&iPadOS/Config/Info.plist`）：长按底部搜索键 0.4 秒，直接按 [haplollc/SiriGlass](https://github.com/haplollc/SiriGlass)（MIT License，© Haplo LLC）原版样式从灵动岛倾倒出 iOS 26 液态玻璃球，上半黑色、下半液态玻璃，红绿等彩色 Siri 声波按人声三频段实时起伏，不做额外视觉定制；仅将语音识别的麦克风音频流通过 `.feed` 送入玻璃球，松手后立即以识别词直接展示搜索结果、不弹出系统搜索框与键盘，以「播放」开头的指令自动播放首条匹配歌曲。按真机反馈微调了三频段声波幅度与颜色浓度、把 Drop 出场节奏调成先从小液滴慢慢滴落再逐渐变大，保证最短可见 0.85 秒以完整呈现动画；麦克风 tap 保持轻量，玻璃轮廓采样与帧率上限也做了优化；动画时钟改为按帧累计并限制单帧步长，避免音频会话切换或 shader 编译造成主线程短暂停顿时直接跳过整段滴落动画，同时把 AVAudioSession 切换与 AVAudioEngine 启动移出主线程并提前预热 shader，消除偶发「卡两三秒后瞬间弹出、没有动画」。短按仍保持普通搜索行为，并新增麦克风与语音识别权限说明。同时修复「我的」标签选中着色：iOS 26 会缓存标签视图并在选中稳定后以 `.fill` + `.palette` 覆盖外层前景色，导致拖动时变红、松手后又掉色；改为对图标内层显式着色、保留 `.symbolVariants(.none)` 的线性 `person.crop.circle` 外观，并以选中态作为视图 id 强制刷新缓存，拖动与松手后均稳定显示主题色。

8. **「我的 → 设置」支持 JS 自定义音源与统一音源顺序**（`Sources/Coda/Core/Player/Unblock/CustomJSSourceStore.swift`、`Sources/Coda/Core/Player/Unblock/CustomJSSourceRuntime.swift`、`Sources/Coda/Core/Player/Unblock/AudioSource.swift`、`Sources/Coda/Core/Player/Unblock/UnblockResolver.swift`、`Sources/Coda/Core/Player/Unblock/AudioSourceAttemptTracker.swift`、`Sources/Coda/Features/Pages/CustomJSSourcesView.swift`、`Sources/Coda/Features/Pages/SettingsView.swift`、`Sources/Coda/Core/Player/PlayerServiceIOS.swift`、`Sources/Coda/Features/IOSMainWindow.swift`、`Tests/CodaCoreTests/AudioSourceOrderTests.swift`）：可在设置中粘贴或从文件导入洛雪格式 JS 音源脚本（JavaScriptCore 执行，保持 `lx.on(EVENT_NAMES.request)` / `lx.request` / `musicUrl`、`music/url` 等原解析契约不变），支持启用/停用、编辑、删除；文件导入使用 `public.item` 以兼容文件 App 对 `.js` 的各种类型判定，并兼容 UTF-8/GB18030/UTF-16 编码。补齐了传给 JS 脚本的原平台歌曲 ID（网易 ID / QQ songmid / 酷狗 hash / 汽水 trackID）与按音质映射的 `info.type`，让安卓洛雪可用的脚本在本应用也能取到直链。内置 6 个音源与多个自定义音源合并为同一可拖拽/箭头排序列表，播放时严格按该顺序逐个尝试；文件选择器与顺序迁移、JS 取链字段、音源尝试提示均有逻辑测试覆盖。iOS 端播放失败不再自动跳下一首，整轮失败后清失败记忆最多重试三轮，仍失败才停在当前歌曲提示；解析期间在屏幕顶部实时显示「正在尝试 <音源名>」胶囊，换源时同步刷新。

## 打包

推送到 `main` 或手动触发 **Export Unsigned IPA** 工作流，在 Actions 的 Artifacts 中下载未签名 IPA（自签安装）。

---

<p align="center">
  <img src="docs/assets/icon.png" width="128" alt="Coda 图标">
</p>

<h1 align="center">Coda</h1>

<h3 align="center">好的音乐，没有“围墙”</h3>

<p align="center">面向 Mac、iPhone 与 iPad 的原生 SwiftUI 音乐客户端。</p>

<p align="center">
  macOS 15+ · iOS / iPadOS 16+ · 开源免费
</p>

<p align="center">
  <img src="docs/assets/screenshots/mac/player.png" width="88%" alt="Mac 正在播放：同步歌词与流动背景">
</p>

<p align="center">
  <img src="docs/assets/screenshots/ios/bigcover-1.png" width="19%" alt="正在播放：果实">
  <img src="docs/assets/screenshots/ios/bigcover-2.png" width="19%" alt="正在播放：WILDFLOWER">
  <img src="docs/assets/screenshots/ios/bigcover-4.png" width="19%" alt="正在播放：海浪">
  <img src="docs/assets/screenshots/ios/bigcover-6.png" width="19%" alt="正在播放：阿司匹林">
  <img src="docs/assets/screenshots/ios/bigcover-11.png" width="19%" alt="正在播放：Havana">
</p>

---

## 所有曲库，一个入口。

网易云音乐、QQ 音乐、酷狗音乐、汽水音乐，在同一个界面里搜索、收藏、播放，不必在四个 App 之间来回跳转。

扫码或导入凭证即可登录。所有平台的账号并排陈列，在线状态与会员身份一目了然，轻点即可切换。登录数据可一键导出到剪贴板，换一台设备再导入，无需重新扫码。

<p align="center">
  <img src="docs/assets/screenshots/ios/home.png" width="23%" alt="网易云音乐首页">
  <img src="docs/assets/screenshots/ios/home-qq.png" width="23%" alt="QQ 音乐首页">
  <img src="docs/assets/screenshots/ios/home-kugou.png" width="23%" alt="酷狗音乐首页">
  <img src="docs/assets/screenshots/ios/home-qishui.png" width="23%" alt="汽水音乐首页">
</p>
<p align="center"><sub>网易云音乐 · QQ 音乐 · 酷狗音乐 · 汽水音乐</sub></p>

## 每张封面，都是一种颜色。

正在播放页从专辑封面取色，背景随旋律缓缓流动。冷调的深海、暖调的落日、黑白的森林，每首歌都有自己的房间。

<p align="center">
  <img src="docs/assets/screenshots/ios/bigcover-3.png" width="23%" alt="正在播放：爱人">
  <img src="docs/assets/screenshots/ios/bigcover-5.png" width="23%" alt="正在播放：太聪明">
  <img src="docs/assets/screenshots/ios/bigcover-7.png" width="23%" alt="正在播放：浴室">
  <img src="docs/assets/screenshots/ios/bigcover-8.png" width="23%" alt="正在播放：总有一天你会出现在我身边">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ios/bigcover-9.png" width="23%" alt="正在播放：不称职的天才">
  <img src="docs/assets/screenshots/ios/bigcover-10.png" width="23%" alt="正在播放：暴风雨">
  <img src="docs/assets/screenshots/ios/bigcover-12.png" width="23%" alt="正在播放：Cruel Summer">
  <img src="docs/assets/screenshots/ios/bigcover-13.png" width="23%" alt="正在播放：exile">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ios/player-4.png" width="23%" alt="正在播放：还在流浪">
  <img src="docs/assets/screenshots/ios/player-5.png" width="23%" alt="正在播放：我不难过">
  <img src="docs/assets/screenshots/ios/player-7.png" width="23%" alt="正在播放：スパークル">
  <img src="docs/assets/screenshots/ios/player-14.png" width="23%" alt="正在播放：我想念">
</p>
<p align="center"><sub>封面取色的正在播放页</sub></p>

## 歌词，随音乐一起流动。

逐行同步，也可逐字同步。翻译就在原文下方，日语歌曲附带罗马音与假名注音。歌词来源在多个平台间自动优选，只留下正文，不再被作词、作曲、版权声明打断。

<p align="center">
  <img src="docs/assets/screenshots/ios/lyrics-6.png" width="23%" alt="逐字歌词：我想念">
  <img src="docs/assets/screenshots/ios/lyrics-7.png" width="23%" alt="逐字歌词：绅士">
  <img src="docs/assets/screenshots/ios/lyrics-4.png" width="23%" alt="逐字歌词：季候风">
  <img src="docs/assets/screenshots/ios/comments.png" width="23%" alt="歌曲评论">
</p>
<p align="center"><sub>歌词 · 评论</sub></p>

## 发现，从每天开始。

每日推荐、私人雷达、精选歌单、排行榜。单曲、歌手、专辑、歌单，一次搜索全部呈现。

<p align="center">
  <img src="docs/assets/screenshots/ios/featured.png" width="23%" alt="精选：歌单与排行榜">
  <img src="docs/assets/screenshots/ios/search.png" width="23%" alt="搜索：歌手的单曲">
  <img src="docs/assets/screenshots/ios/artist-3.png" width="23%" alt="歌手页：王菲">
  <img src="docs/assets/screenshots/ios/artist-5.png" width="23%" alt="歌手页：赵雷">
</p>
<p align="center"><sub>精选 · 搜索 · 歌手</sub></p>

## 专辑与歌单，各有各的样子。

页面底色同样取自封面，深色专辑沉静，浅色专辑明亮。封面、曲目数、时长与发行日期安放在同一处，一键播放或收藏。

<p align="center">
  <img src="docs/assets/screenshots/ios/album-3.png" width="23%" alt="专辑：11月的萧邦">
  <img src="docs/assets/screenshots/ios/album-5.png" width="23%" alt="专辑：魔杰座">
  <img src="docs/assets/screenshots/ios/album-7.png" width="23%" alt="专辑：ヨスガノソラ">
  <img src="docs/assets/screenshots/ios/album-12.png" width="23%" alt="专辑：君の名は。">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ios/album-10.png" width="23%" alt="专辑：未完成">
  <img src="docs/assets/screenshots/ios/album-13.png" width="23%" alt="专辑：初。爱">
  <img src="docs/assets/screenshots/ios/album-16.png" width="23%" alt="专辑：署前街少年">
  <img src="docs/assets/screenshots/ios/album-17.png" width="23%" alt="专辑：绅士">
</p>
<p align="center"><sub>专辑</sub></p>

---

## 每块屏幕，都是原生体验。

一套 SwiftUI 界面，随窗口大小、设备尺寸与横竖屏自然适配。

### iPhone

握在手里刚刚好。喜欢的音乐、创建与收藏的歌单、最近播放、下载与云盘，都在你的资料库里。迷你播放条轻点即放大为正在播放页；横过来，页面一分为二：左边是封面，右边是歌词。

<p align="center">
  <img src="docs/assets/screenshots/ios/lyrics.png" width="18%" alt="正在播放：歌词">
  <img src="docs/assets/screenshots/ios/landscape-player.png" width="64%" alt="横屏正在播放与同步歌词">
</p>
<p align="center"><sub>iOS 16 正在播放</sub></p>

### iPad

侧边栏收纳平台、资料库与歌单，悬浮迷你播放条始终触手可及。横屏时，推荐货架横向舒展，探索页按分类陈列歌单，正在播放与歌词或评论并排而立。

<p align="center">
  <img src="docs/assets/screenshots/ipad/home.png" width="48%" alt="横屏推荐与侧边栏">
  <img src="docs/assets/screenshots/ipad/explore.png" width="48%" alt="探索：搜索与分类歌单">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ipad/player.png" width="48%" alt="横屏正在播放与同步歌词">
  <img src="docs/assets/screenshots/ipad/comments.png" width="48%" alt="横屏正在播放与歌曲评论">
</p>
<p align="center">
  <img src="docs/assets/screenshots/ipad/playlist.png" width="48%" alt="歌单页双列歌曲">
  <img src="docs/assets/screenshots/ipad/artist.png" width="48%" alt="歌手页与热门单曲">
</p>
<p align="center"><sub>iPadOS 26 · 推荐 · 探索 · 正在播放 · 评论 · 歌单 · 歌手</sub></p>

### Mac

为桌面而生的大画布。侧边栏一目了然，悬浮播放条安静地停在底部，点开即放大为全屏播放页，把歌词变成整面墙的风景。

<p align="center">
  <img src="docs/assets/screenshots/mac/home.png" width="48%" alt="Mac 推荐页与侧边栏、悬浮播放条">
  <img src="docs/assets/screenshots/mac/explore.png" width="48%" alt="Mac 探索页">
</p>
<p align="center">
  <img src="docs/assets/screenshots/mac/lyrics.png" width="48%" alt="Mac 正在播放与同步歌词">
  <img src="docs/assets/screenshots/mac/comments.png" width="48%" alt="Mac 正在播放与歌曲评论">
</p>
<p align="center">
  <img src="docs/assets/screenshots/mac/album.png" width="48%" alt="Mac 专辑页">
  <img src="docs/assets/screenshots/mac/artist.png" width="48%" alt="Mac 歌手页">
</p>
<p align="center"><sub>macOS · 推荐 · 探索 · 正在播放 · 评论 · 专辑 · 歌手</sub></p>

---

## 灰色歌曲，也能播放。

无版权或已下架的歌曲不再是一行灰字。Coda 会在其他已启用的音源中自动匹配同一首歌，找到后直接播放，歌单与播放顺序保持不变。汽水音乐只给出试听片段时同样自动换源；内置洛雪音源，以 Swift 原生实现，无需 JS 运行时。

## 还有更多

- **Automix**：歌曲之间平滑过渡。
- **音频频谱**：跟着节拍跳动。
- **CarPlay**：上车继续听。

## 下载

前往 [Releases](https://github.com/Wow-CaiCai/Coda/releases) 获取最新版本，更新内容见 [CHANGELOG](CHANGELOG.md)。

- **Mac**：使用 ad-hoc 签名，未经公证，首次打开需在「系统设置 › 隐私与安全性」中允许。应用内置自动更新。
- **iPhone / iPad**：提供未签名 IPA，可通过 AltStore 或 SideStore 安装，并添加源以接收更新。

## 站在开源的肩膀上

以下开源仓库让 Coda 成为可能：


| 仓库                                                                                                                                                                                            | 在 Coda 中的作用             |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------ |
| [missuo/kumone](https://github.com/missuo/kumone)                                                                                                                                               | 上游项目                     |
| [youshen2/MeloX](https://github.com/youshen2/MeloX)                                                                                                                                             | 逐字歌词解析、同步与滚动动效 |
| [dimitris-c/AudioStreaming](https://github.com/dimitris-c/AudioStreaming)                                                                                                                       | iOS 流式播放                 |
| [XIaodou0416/Beans-Music](https://github.com/XIaodou0416/Beans-Music)                                                                                                                           | QQ 音乐、酷狗音乐接口与登录  |
| [WXRIW/Lyricify-Lyrics-Helper](https://github.com/WXRIW/Lyricify-Lyrics-Helper)                                                                                                                 | 多平台歌词获取与 KRC 解码    |
| [guowenye/qishui-api](https://github.com/guowenye/qishui-api) · [sodahub-org/libresoda](https://github.com/sodahub-org/libresoda) · [sodahub-org/sodam](https://github.com/sodahub-org/sodam) | 汽水音乐接口、播放与音频解密 |
| [yakult-green-tea/qq-music-api](https://github.com/yakult-green-tea/qq-music-api) · [jixunmoe/qmweb-sign](https://github.com/jixunmoe/qmweb-sign)                                              | QQ 音乐收藏操作与请求签名    |
| [NeteaseCloudMusicApiEnhanced/api-enhanced](https://github.com/NeteaseCloudMusicApiEnhanced/api-enhanced)                                                                                       | 网易云音乐听歌记录上报       |
| [lucide-icons/lucide](https://github.com/lucide-icons/lucide)                                                                                                                                   | 一些界面图标                 |
| [sparkle-project/Sparkle](https://github.com/sparkle-project/Sparkle)                                                                                                                           | macOS 自动更新               |

以下仓库作为接口协议或视觉参考，未复制源码：


| 仓库                                                                                                                                                                                                                                                        | 参考内容                                |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------- |
| [MakcRe/KuGouMusicApi](https://github.com/MakcRe/KuGouMusicApi) · [moli-lihuashi/Mineradio-Vision](https://github.com/moli-lihuashi/Mineradio-Vision) · [1970905901/kgka_Music_hl](https://github.com/1970905901/kgka_Music_hl)                           | 酷狗歌单、云盘、听歌历史与会员接口      |
| [jsososo/QQMusicApi](https://github.com/jsososo/QQMusicApi) · [Yyyangshenghao/simple-music](https://github.com/Yyyangshenghao/simple-music) · [GitHub-ZC/wp_MusicApi](https://github.com/GitHub-ZC/wp_MusicApi)                                           | QQ 音乐歌单、歌手、专辑、搜索与播放接口 |
| [MeoProject/lx-music-api-server](https://github.com/MeoProject/lx-music-api-server) · [chongya369/qqmusic-api-py](https://github.com/chongya369/qqmusic-api-py)                                                                                            | QQ 音乐会员身份                         |
| [XxHuberrr/Mineradio-paused](https://github.com/XxHuberrr/Mineradio-paused) · [zihe114514/qishui-reverse-report](https://github.com/zihe114514/qishui-reverse-report) · [Px-asen/Twilight-Echo-plugins](https://github.com/Px-asen/Twilight-Echo-plugins) | 汽水音乐登录与二次验证流程              |
| [guohuiyuan/music-lib](https://github.com/guohuiyuan/music-lib)                                                                                                                                                                                             | libresoda 的原始实现                    |
| [jayfunc/BetterLyrics](https://github.com/jayfunc/BetterLyrics)                                                                                                                                                                                             | 流光背景与歌词高亮的视觉参考            |
| [FFmpeg/FFmpeg](https://github.com/FFmpeg/FFmpeg)                                                                                                                                                                                                           | MP4 重排思路                            |
| [pdone/lx-music-source](https://github.com/pdone/lx-music-source)                                                                                                                                                                                           | 洛雪音源解析接口                        |

Coda 以 [AGPL-3.0-or-later](LICENSE) 发布；部分改编文件保留原许可证，并在文件头以 `SPDX-License-Identifier` 标明。

