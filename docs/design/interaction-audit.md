# 交互流畅度与页面设计审计

> 2026-12-01 · 范围:全部页面与交互层(播放器、列表、表单、实时字幕、路由/过渡)
> 性质:**静态代码审查 + 设计文档比对**。未做运行时帧率采样(见 §7 验证方法),文中"卡顿"均指代码路径上可判定的结构性风险,不是实测帧耗时。

## 当前实施状态（2026-12-01，首批页面与配置修复）

下方保留原静态审计与历史验证记录；历史“未实现”不等于当前缺陷。

- A1 / A2 / A6：PageStorage、同形骨架、实时跟随动画、译文 AnimatedSize 与减少动效处理已在第 1 批落地。
- A3：视频字幕改为单层换句加真实描边，保留原字体搭配和 30/23 字号，不新增换句动效。
- A4：正常播放按实际几何判断 30%–70% 舒适带；手动接管持续保留，由“回到当前行”、明确 seek 或模式切换恢复；暂停/播放不再强制重定位。
- B8：翻译设置移除 172 px 内部滚动区；组件订阅只观察显示中的 kinds，原两处挂载展示不同组件，不属于重复挂载。
- 本批另修云端预设协议保存、实时翻译状态误报、批译标识映射与窄窗状态栏；未替换模型，未恢复 Azure 评分入口。
- 验证状态：新增回归测试；分析、全量测试与 Windows 构建结果见收尾记录。未做真人音频、模型质量/延迟或运行时帧率实测。

## 0. 一句话结论

**动效本身不缺,缺的是"不动"的纪律。** 全应用已有成体系的 motion token(tokens.json 里 4 档)和十几种隐式动画,真正伤体验的是三类:内容在跳(layout shift)、状态会丢(state loss)、点了没反应(feedback latency)。把这三类修掉,再统一现有 4 档 token 的使用,丝滑度就会有质的变化——不需要新增任何动画语言。

优先级判据:**用户每天碰到 + 修法明确 + 风险低 = P0**。纯观感打磨放 P2/P3。

---

## 1. 体验伤害模型(本报告的骨架)

按模块罗列问题会失焦。更有效的分类是按"用户实际感受到的伤害":

| 类型 | 用户原话 | 本质 | 危害 |
|---|---|---|---|
| **A. 内容在跳** | "点一下回到顶部了"/"闪一下"/"字叠在一起" | CLS、骨架形状不符、无尺寸动画 | 最高 |
| **B. 状态会丢** | "我明明翻到第三页了" | 无状态保持、页面重建 | 高 |
| **C. 点了没反应** | "点了等一下才动"/"不知道点没点上" | 无乐观更新、反馈延迟 | 高 |
| **D. 它动得不一样** | 说不清,但"感觉怪" | 三套过渡语言、同类控件不同手感 | 中 |
| **E. 动得太多/太少** | "花里胡哨"/"太生硬" | 缺 motion budget 约束 | 低 |

下面所有条目都标注它属于哪一类。

---

## 2. P0 — 每天都在伤体验,修法明确

### A1 · 主导航切 Tab 丢失全部页面状态 〔B 类〕

**现象**:从首页进 Library 翻到第 5 页 → 去 Settings → 点回 Library,**回到顶部**,视频/音频/播放列表子 Tab 也重置;播放列表二级页的进入位置同样丢失。

**证据**:
- 主导航用 `context.go` 换页(`lib/features/player/presentation/root_shell.dart:123-140`),旧页销毁、新页重建,并重放一次 180ms 淡入(`lib/core/routing/app_router.dart:50-86`)。
- 全仓 **`PageStorageKey` / `AutomaticKeepAliveClientMixin` 命中数为 0**——没有任何页面做过状态保持。
- TabBarView 三页无 keepalive(`lib/features/library/presentation/widgets/local_library_tab_view.dart:39-63`)。

**为什么最优先**:这是"丝滑"体感的第一杀手。任何过渡动效都救不了"回来发现位置没了"。

**修法**(三选一或组合,风险递增):
1. 列表/网格统一挂 `PageStorageKey`(滚动位置),子 Tab 加 `AutomaticKeepAliveClientMixin`——**最小改动,先做这个**。
2. 用 `StatefulShellRoute.indexedStack` 替换手写 shell 路由,天然保留每个分支的栈与状态。
3. 若保留 `context.go`,至少把每个 Tab 的滚动位置存进 provider。

**验收**:切出再切回,滚动位置误差 0;子 Tab 选中项不变;二级页返回后仍在原位置。

---

### A2 · 骨架形状与真实内容不符,加载完整体重排 〔A 类〕

**现象**:
- Discover 主 feed 真实是**海报网格**,加载态却是**列表骨架**→ 加载完成瞬间整片重排、高度剧变、滚动位置归零。
- 切换频道筛选 → provider 重建 → 立刻回落骨架 → "整片内容塌陷"。
- 打开播放器时右栏先闪一个**居中大 logo**,再变成 14 行列表骨架,再变成真字幕。

**证据**:
- `discover_screen.dart:187-193`(列表骨架)vs `:302-334`(网格内容);`channel_feed_screen.dart:56-59` vs `:101`。
- 筛选切换:`discover_channel_filter_strip.dart:105-115`。
- 播放器右栏两套占位:`expanded_player_widgets.dart:192-201`(SkeletonAppBootstrap)vs `transcript_panel.dart:224`(SkeletonTranscript)。

**修法**:
1. 骨架**必须**与最终内容同形状同栅格(网格骨架用同列数的卡片骨架)。
2. 筛选切换不要清空内容——保留旧内容加半透明遮罩,或至少不要回落骨架。
3. 播放器右栏统一用 `SkeletonTranscript` 一种占位。

**验收**:加载前后元素位置偏移为 0;切换筛选时视口内不出现空白帧。

---

### A3 · 字幕换句时新旧两行叠影 〔A 类〕

**现象**:视频字幕每次换句,新旧两句在 160ms 内**同时绘制并叠在一起**,像重影。

**证据**:`video_caption_overlay.dart:157-162` 用 `AnimatedSwitcher`,默认 `layoutBuilder` 是 Stack,出场层仍在树里、仍在原位;`ValueKey('caption-$cue')`(`:126-127`)确保每句都触发。

**修法**:给 `AnimatedSwitcher` 配 `layoutBuilder`,让出场层绝对定位且不可命中(或直接用 `FadeTransition` + 单一 child 的手写切换);出/入场错峰(out 先 80ms 再 in)。

**验收**:换句过程中任意一帧只有一条字幕可见。

---

### A4 · 播放器字幕自动跟随:每句都强制重对齐 → "抖" 〔A 类 + C 类〕

**现象**:朗读时字幕列表每换一句都"滑一下再定住",即使目标行本来就在视野中央。手动往下翻看时,下一句一到就被**拽回**;有时抑制又卡死不恢复,自动跟随"失灵"。

**根因(已逐行核实)**:控制器本身写了去重守卫,但**调用方把 `force` 当默认值传**,守卫全部失效。

```
transcript_scrollable_list.dart:187  cue 变化      → scheduleScrollIntoView(force: true)
transcript_scrollable_list.dart:191  播放/暂停变化 → scheduleScrollIntoView(force: true)
transcript_scrollable_list.dart:200  Echo 区间变化 → scheduleScrollIntoView(force: true)
```

- 控制器 `:199` 的 `if (!force && activeForUi == _lastScrolledIndex) return;` 是"同一句不重复滚"的守卫。`force` 恒为 `true` 时它**永远不会命中** → 每换一句都重新居中到固定 `alignment: 0.42`(`:21` 常量、`:337-343` 使用)。
- `:190-192` 监听 `playerIsPlayingProvider`:于是**按暂停/播放也会强制把视图拽回当前行**——用户正在下方看笔记时按暂停,视野被抢走。这是"拽回"最刺眼的来源。
- `:184-186`:跳转跨度 `> 1` 行时无条件 `resumeAutoFollow()`,**覆盖用户的手动接管**;而 `:149-158` 又只在一行不可见时才解除抑制 → 两个方向都不对称:翻看时被拽回,翻回后跟随又可能长期失效。
- 远距离 seek 时先 `jumpTo` 线性估算(`:249`),同帧再 `ensureVisible` → "先瞬移再滑行"两段式。
- 语义锚点用**像素比例换算行号**(`:137-145`),Echo 合并卡 / 多行 tile 高度不等时会算偏,进而误判"当前行可见"。

**修法**(按性价比排序):
1. **调用方改为条件 force**:只有"首次进入 / 用户主动跳转 / 视图不在舒适带"才 `force: true`;正常 cue 前进走非 force 路径,让内部去重生效。**这一条改动最小、收益最大。**
2. **播放/暂停不触发滚动**。删掉 `:190-192` 这个监听,或改为"仅在视图已脱离舒适带时才纠正"。
3. **尊重手动接管**:删掉 `:184-186` 的强制 `resumeAutoFollow()`,改由"回到当前行"胶囊显式恢复。
4. **舒适带策略**:中央区域(视口 30%–70%)内的目标行完全不滚;越界才滚到边界对齐。这能消除剩余的所有非必要滚动。
5. 远距离用 `jumpTo` 一帧到位(不带动画),近距离才 `ensureVisible`,避免两段式观感。
6. 可见性判断改用**行索引 + 已测量高度**,不要用像素比例反推行号。

**验收**:连续朗读 100 句,视口内不出现非必要的滚动;手动接管/恢复行为 100% 可预期。

---

### A5 · 点击后"死等":Discover 卡片先入库再跳转 〔C 类〕

**现象**:点 Discover 卡片封面,1 秒以上无任何跳转反馈(只有小按钮转圈),然后才进播放器。

**证据**:`discover_feed_tile.dart:103-115` 先 `await addToLibrary()` 成功后才 `openPlayerRoute`。

**修法**:**乐观跳转**——立即导航(带已知元数据),入库在后台完成;失败才回退并提示。或至少点击瞬间就给出页面级过渡(共享元素/Hero 到播放器骨架)。

**验收**:点击到首帧 < 200ms。

---

### A6 · 实时字幕:新内容硬跳 + 占位不尊重减少动效 〔A 类 + E 类〕

**现象**:每来一句,列表瞬间跳到底;译文从"翻译中…"换成正文时下方气泡整体位移;"回到最新"胶囊瞬间出现;监听中的占位条**无限循环脉冲且不理会系统的减少动效设置**。

**证据**:
- `live_captions_screen.dart:576-584` 在 `build` 里注册 post-frame 回调直接 `jumpTo(maxScrollExtent)`;`:604-626` 新气泡直接 append,无入场动效。
- 译文替换处无 `AnimatedSize`(`:927-970`)。
- 占位 `repeat()` 未检查 `disableAnimations`(`:786-789`)。

**修法**:
1. 跟随改为 `animateTo`,时长 120–160ms,easeOut——实时流用短动画,不要长缓动。
2. 译文高度变化外包 `AnimatedSize`(160ms)。
3. 占位动画检查 `MediaQuery.disableAnimationsOf(context)`,开启时改为静态文字。

**验收**:新句出现时列表平滑下移,不出现整列位移;系统开启"减少动效"后无循环动画。

---

## 3. P1 — 高频场景明显,需少量设计决策

### B1 · Echo 模式切换整体瞬间重排 〔A 类〕

**现象**:切到 Echo,N 行字幕被 1 张合并卡替换,音频模式列宽从 `transcriptMaxListen` 直接跳到 `transcriptMaxEcho`——整块瞬间重排,无过渡。

**证据**:`transcript_virtual_items.dart:25-40`;`audio_player_layout.dart:33-36`;`transcript_echo_region_merged_card.dart:154-172`(卡内同步构建 N 个 tile)。

**修法**:合并卡外层 `AnimatedSize`(220ms) + 列宽变化走 `AnimatedContainer`(220ms,与 token `margin` 一致)。

### B2 · 词汇复习流:评分条挂/卸把卡片压扁 〔A 类〕

**证据**:`vocabulary_review_session_screen.dart:232-355`、`:321-354`,`if (session.flipped)` 直接插入评分条,`Expanded` 里的卡片高度剧变,无 `AnimatedSize`。

**修法**:评分条常驻槽位(未翻转时 `Opacity(0)` + `IgnorePointer`),或外包 `AnimatedSize`。

### B3 · 全屏切换:顶栏瞬删 + 窗口二次 resize 〔A 类〕

**证据**:`expanded_player_widgets.dart:341` 直接 `if (!fullscreen)` 移除顶栏;`window_fullscreen_provider.dart:46-56` 先 `restore()` 再全屏,Windows 上窗口连续变两次。

**修法**:顶栏用 `AnimatedSlide`/`AnimatedSize` 收起(160ms),同时视频 stage 用 `AnimatedContainer` 让高度平滑;窗口尺寸只设置一次。

### B4 · 拖拽分栏/展开侧栏时每帧重排 + 原生 surface resize 〔A 类〕

**证据**:`video_player_layout.dart:114-122`、`:462-467` 每次 `onHorizontalDragUpdate` 都改宽度 notifier;订阅者经 `player_surface_target.dart:182-199` 每帧把新尺寸写进 surface registry → **原生视频每帧 resize**。查词侧栏 `player_margin.dart:148-162` 同理。

**修法**:拖拽中只移动一个**占位分隔线**(overlay,不参与布局),`onDragEnd` 才落地真实尺寸;或拖拽期间对 surface registry 做节流(≥100ms)。

### B5 · 视频单击 260ms 死延迟(手机上白等)〔C 类〕

**证据**:`video_player_layout.dart:341-347` 单击用 `Timer(260ms)` 延后 `togglePlay`;`:349-353` 手机上双击直接 `return`。

**修法**:手机端去掉双击语义 → 单击立即生效(0ms);桌面保留双击全屏时,把"单击延迟"降到 180ms 并在等待期给出按下视觉反馈。

### B6 · 播放键视觉滞后 + dock 图标硬跳 〔C 类 + D 类〕

**证据**:`player_controller.dart:343-346` 纯 `await engine.playOrPause()`,图标由引擎 stream 回推(`player_state_providers.dart:13-17`);dock 播放键硬换图标(`player_dock_primitives.dart:287-291`),而全屏播放环是淡变(`transport_play_ring_button.dart:63-77`)——**同一动作两种手感**。

**修法**:点击时乐观翻转本地状态(引擎确认失败再回滚);两处播放控件统一为 90ms 图标 crossfade。

### B7 · dock 模式切换:旧行仍可点击 + 播放键上下跳 6px 〔D 类〕

**证据**:`player_dock.dart:134-201`,`AnimatedSwitcher` 未配 `layoutBuilder`,出场行在 220ms 内仍可命中;Listen 行 52px 与 Echo 行 64px 同槽居中 → 播放键跳 6px。

**修法**:配置 `layoutBuilder` 让出场层 `IgnorePointer`;两行统一高度基线。

### B8 · AI Providers 巨型表单:172px 裁切 + 全量重建 〔A 类 + C 类〕

**证据**:`ai_providers_screen.dart:521-529` 固定 `height:172` 内嵌滚动且无 Scrollbar;`:630-633` 整页 `ListView(children:[...])` 一次性全建;`asr_local_components.dart:257` watch 整个进度映射,任何下载 tick 重建全部行;该组件**挂了两份**(`:181`、`:217`)。

**修法**:去掉 172px 固定高度(自适应或独立滚动区 + Scrollbar);行级 `select` 订阅;消除重复挂载。

### B9 · 切 tab 时还有一次多余淡入 〔D 类〕

切 Tab 既有"销毁重建"又有 180ms 淡入 → 观感是"每次换页都闪一下"。与 A1 一起修:状态保留后,过渡应改为**无过渡**(instant)或极短 crossfade(≤90ms)。

---

## 4. P2 — 一致性问题,可批量做

| # | 问题 | 证据 | 修法 |
|---|---|---|---|
| D1 | **三套页面过渡语言**:shell 交叉淡入 180/140ms、二级页横滑 300/220ms、dialog 220ms、sheet 未配置(默认) | `app_router.dart:50-86`、`:160-167`、`page_transitions.dart:12-19`、`enjoy_modal.dart:19-23` | 收敛为 2 套:同级切换=fade-through 160ms;层级进入=slide 220ms;sheet 显式配 token |
| D2 | **shell 路由缺减少动效守卫**(二级页有) | `app_router.dart:57-82` vs `page_transitions.dart:29` | 补 `disableAnimations` 判断,开启时零时长 |
| D3 | **底部导航选中无动画**,侧栏 NavItemPill 有 160ms | `enjoy_bottom_nav.dart:119-126` vs `nav_item_pill.dart:119-124` | 统一为 160ms `AnimatedContainer` |
| D4 | **骨架与裸 spinner 混用** | `playlist_tab_view.dart:73`、`:258`、`local_library_tab_view.dart:61`、`vocabulary_screen.dart:57-63` | 全部替换为形状匹配的 skeleton |
| D5 | **设置开关用 spinner 顶替 Switch**,行尾位移 | `analytics_capture_toggle_row.dart:30-47` | 开关保持原位,内部显示进度或禁用态 |
| D6 | **两栏设置切分区不重置滚动** | `settings_layout_two_pane.dart:86-123` | 切换时 `jumpTo(0)` 或给每分区独立 ScrollController |
| D7 | **本地缩略图首帧硬切** | `media_card/badges.dart:96-115` | `frameBuilder` 加 120ms 淡入(网络图已有) |
| D8 | **折叠无高度动画**(箭头有) | `ai_providers_screen.dart:366-374` vs `:414-430` | 加 `AnimatedSize` 160ms |
| D9 | **hover 弹层晚一帧 + 收起延时不一致**(200 vs 260ms) | `transport_volume_button.dart:72`、`transport_playback_rate_sheet.dart:95` | 统一为"出 0 帧(直接 show)、收 200ms" |
| D10 | **频道筛选头像选中瞬时改色** | `discover_channel_filter_strip.dart:201-208` | 加 160ms 颜色/描边过渡 |
| D11 | **侧边栏折叠宽度硬跳** | `app_sidebar.dart:135-136` | 宽度 220ms(与 token `margin` 同档);内容用 FadeTransition 错峰 |
| D12 | **dock 重建连带 ruler 全量重画** | `player_dock.dart:78-89` + `sentence_ruler.dart:199-205`、`:452-453` | `shouldRepaint` 比较几何值而非新实例;dock 状态用 `select` 拆分 |
| D13 | **每 tile 订阅 3 个全局设置**,切换即重建所有可见行 | `transcript_line_tile.dart:178`、`:186`、`:199` | 设置项下移到样式聚合 provider,用 `select` 取本行需要的那一项 |
| D14 | **弹窗绕过统一 chrome**(裸 AlertDialog、写死 420×420) | `playlist_tab_view.dart:204-230`、`:452-551` | 改用 `enjoy_modal` 统一原语 |
| D15 | **错误态两套 + 原始异常进 UI** | `home_screen.dart:125`、`playlist_tab_view.dart:74/259`、`channel_feed_screen.dart:60-63`(无 retry) | 统一 `ErrorState`(必带 retry),UI 只显示友好文案,详情进日志 |
| D16 | **复习流无 Swipe 手势**(移动端只能点按钮) | `vocabulary_review_session_screen.dart:113-160`(仅键盘) | 加水平滑动手势,与评分条联动 |
| D17 | **硬编码中文/手写颜色/emoji 与 token 脱节** | `live_captions_screen.dart:637`、`:754-766`、`:987-1051`;`ai_providers_screen.dart:212-213`、`:229` | 走 l10n + `EnjoyThemeTokens`;头像用图标而非 emoji |
| D18 | **死 API / 假按钮** | `settings_collapsible_section.dart:16-34`(`collapsed/onToggle` 失效)、`library_screen.dart:133-137`(`onPressed: () {}`) | 删除或接上实现 |

---

## 5. P3 — 打磨

- 卡片翻转实为**交叉淡入**且换卡时 key 是常量(`vocabulary_flashcard.dart:53-95`、`:67-94`)→ 换卡无过渡,文字原地替换;背面 `GestureDetector(translucent)` 把点正文也当"翻回"(`:261-268`)。
- 设置项折叠箭头/内容不同步(见 D8)。
- `_ListeningPlaceholder` 循环动画忽略减少动效(见 A6)。
- 列表项 hover 缩放 1.035 与按压 0.95 在触屏上有轻微冲突(`tile.dart:161-210`)。

---

## 6. 动效语言收敛建议(设计层)

**现状**:token 已经定义了 4 档(`docs/design/duet/tokens.json → motion`):

| token | 时长 | 曲线 | 设计意图 |
|---|---|---|---|
| `fast` | 160ms | — | 内容替换、图标、开关 |
| `margin` | 220ms | ease-out | 侧边栏滑入 |
| `lens` | 280ms | ease | 模式切换(Listen/Echo/Dictate) |
| `recordingPulse` | 1200ms | — | 录音脉冲 |

**问题不在 token,在于没人强制用它**:实测代码里只有 4 个 `AnimationController`,大量散落的隐式动画各自填时长/曲线(160/180/220/260/300ms 混用);`lens`(280ms)在 Listen/Echo 切换处**根本没有被使用**。

**建议收敛为三档语义 + 一条硬规则**:

| 语义 | 用哪个 token | 适用 | 禁止 |
|---|---|---|---|
| **即时反馈** | 90ms(`motionPress`) | 按压、hover、图标的按下态 | 不要用于布局变化 |
| **状态切换** | `fast` 160ms | 文字/图标/开关/颜色/进度替换 | 不要用于位置移动 |
| **空间移动** | `margin` 220ms / `lens` 280ms | 面板开合、模式切换、页面进入 | 不要用于循环或高频更新 |

**硬规则(建议写进 ADR / lint)**:
1. 任何改变**布局尺寸**的切换必须配尺寸动画(`AnimatedSize`/`AnimatedContainer`),否则视为缺陷。
2. **列表内容**的进出禁止用 Stack 型 switcher(会叠影),用 `FadeTransition` + 单 child。
3. **实时流**(字幕、进度、日志)只用 ≤160ms 或零动画;长缓动只用于用户主动触发的空间移动。
4. 所有循环动画**必须**检查 `disableAnimations`。
5. 同一语义在**所有入口**用同一时长——当前 `Listen/Echo` 硬切、`底部导航`无动画、`侧栏`有动画,必须统一。

---

## 7. "丝滑"怎么度量(不要凭感觉验收)

静态审查只能定位**结构性风险**,结论需运行验证:

1. **帧预算**:Release 模式 + DevTools Performance,在 Playwright/集成测试里跑固定场景(播放中滚动、拖分栏、切 Tab、Echo 切换、实时字幕连发 100 句),看 `FrameTiming` 的 **build+raster p90 < 16.7ms**(60Hz)或 < 8.3ms(120Hz)。项目已有 `docs/perf-measurement.md` 可复用。
2. **布局位移**:在关键页面前后用 `debugDumpRenderTree`/自定义 overlay 记录首帧前后元素位置,断言偏移为 0(对应 A2/B2)。
3. **状态保持**:integration test——切 Tab 后断言滚动 offset 不变、子 Tab 索引不变(A1)。
4. **反馈延迟**:点击到首帧的时间戳差,断言 < 200ms(A5/B6)。
5. **叠影**:golden test 抓换句中间帧,断言只有一条字幕可见(A3)。

**建议**:把上述 5 条做成 `test/` 下的集成测试,天然防止回退——这比在 PR 描述里写"感觉流畅了"可靠得多。

---

## 8. 不建议做的事(防止过度优化)

- **不要给切 Tab 加炫技过渡**。先把状态留住,过渡应该是"看不见的"(instant 或 ≤90ms crossfade)。当前 180ms 淡入是"闪一下"的来源之一。
- **不要给字幕换句加位移/缩放动效**。字幕是阅读对象,任何位移都在干扰阅读;只允许 ≤160ms 的透明度替换。
- **不要把 `lens`(280ms)用在内容更新上**。280ms 只属于用户主动触发的模式切换。
- **不要在实时字幕里加逐字打字机效果**。它会让"实时"变成"滞后",且高频重排。
- **不要为每个页面单独调时长**。这正是当前三套过渡语言的成因。

---

## 9. 附录:实时字幕 IA 的迭代教训(有据可查)

`mockups/` 下留了 v3→v9 的完整演进,是一次很有价值的设计复盘:

| 版本 | 方案 | 否决原因(用户原话) |
|---|---|---|
| v6 | 沉浸式单栏 | — |
| v7 | 会话切换收进顶部下拉菜单 | "入口藏得最深,新会话/删除等管理操作要在菜单里塞更多项" |
| v8 | 单一「专注模式」开关 = 侧边栏折叠 | 揭示旧逻辑:**"会话栏有自己的 ⌈、侧边栏有自己的 ⌈,两级折叠各管各的——要得到干净聊天区得点两次,恢复还得想半天点哪"** |
| v9 | **首页列表 + 会话聊天 + 返回**;删除弹窗/专注模式/折叠联动 | 最终采纳 |

**当前代码已经落地 v9 结构**(`live_captions_screen.dart:109-113` 的 `_HomeView` 与 `inSessionView` 分流)。这说明 IA 层面的结论已经收敛,剩下的问题是**这个 IA 之上的交互质感**(见 A6)。

**可复用的通用教训**:
1. **不要做两级嵌套折叠**。每个"把东西变干净"的开关都必须是**唯一**的、可逆的、一次点击完成的。
2. **管理操作(新建/删除/导出)与内容浏览要分层**——列表页管管理,会话页管阅读,不要混在一个视图里。
3. **"返回"比"折叠"好**:折叠改变的是布局,返回改变的是层级;后者有系统级预期(Alt+←、手势),前者需要重新学习。
4. **破坏性操作统一走确认对话框**(当前多选删除已是 `showDialog` 确认,`live_captions_screen.dart:151-165`,这点是对的,应保留并统一到 `enjoy_modal`)。

---

## 10. 建议的推进顺序

| 阶段 | 内容 | 风险 | 可验证性 |
|---|---|---|---|
| **第 1 批** | A1 状态保持、A2 骨架形状、A6 实时字幕跟随/AnimatedSize | 低 | integration test 直接断言 |
| **第 2 批** | A3 字幕叠影、A4 舒适带跟随、B1 Echo 过渡、B2 复习卡高度 | 低-中 | golden + 手动 |
| **第 3 批** | A5 乐观跳转、B3/B4 全屏与拖拽、B5/B6 点击反馈 | 中 | 首帧时间断言 |
| **第 4 批** | D 系列一致性(可批量 PR) | 低 | 视觉回归 |
| **第 5 批** | §6 动效规则落 lint/ADR | 低 | 规则即约束 |

> 第 1 批做完,"点一下回顶部"、"闪一下"、"整片塌陷"这三类最刺眼的体感问题就会消失,且几乎不涉及视觉设计决策——这是投入产出比最高的一段。

### 第 1 批实施记录(2026-12-01)

已完成并通过验证:

| 条目 | 落地 | 验证 |
|---|---|---|
| A1 状态保持 | `RootShell` 持有长生命周期 `PageStorageBucket`(`_pageBucket`);Home / Discover / Library(视频·音频·播放列表)/ Vocabulary 的滚动容器加 `PageStorageKey`;Library 子 Tab 索引移入 `libraryKindTabIndexProvider` | `flutter test` 全量 6248 通过 / 97 跳过;`dart format` 门禁 1773 文件 0 变更;`dart analyze` 无 error |
| A2 骨架形状 | `SkeletonMediaGrid` 支持 `crossAxisCount` / `mainAxisSpacing` / `crossAxisSpacing` / `childAspectRatio` / `itemCount` / `padding`(默认值保持 2 列 0.72,原调用方不受影响);Discover 主 feed 改用与真实网格同列数、同间距、同比例的骨架;播放器右栏占位由 `SkeletonAppBootstrap` 统一为 `SkeletonTranscript` | 新增 2 个 widget 测试固定默认 2 列与几何参数生效 |
| A6 实时字幕 | 跟随由 `jumpTo` 改为 `animateTo(tokens.motionFast, easeOut)`;译文替换包 `AnimatedSize`;监听占位脉冲改在 `didChangeDependencies` 中尊重 `disableAnimations` | live_captions 35 通过 |

未做(按原计划留在后续批次):A3 字幕叠影、A4 舒适带跟随、A5 乐观跳转、B/C 系列。

**已知验证缺口**:A1 的滚动恢复目前由 `PageStorage` 机制与代码审查保证,尚无 integration test 断言"切 Tab 后 offset 不变";补测需要挂载完整 `RootShell` + 多路由,建议在下一批一并加入。
