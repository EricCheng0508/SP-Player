# ADR-0108: 多语种识别路由与翻译引擎双候选（中英优先 · 流式字幕 · 句末复评）

## Status

Proposed（2026-12 方向已与用户定稿，实施未开始）

阶段 0 骨架已就位：`tool/eval_asr_mt.dart`（翻译首 token / 端到端耗时 / ASR CER 的 CLI 评测，已用本地假端点冒烟通过）与 `test_assets/eval/manifest.example.json`（5 条 en↔zh 用例模板）。

本 ADR **部分取代 [ADR-0106](0106-multi-engine-asr.md)** 的产品范围条款：0106 声明「产品固定英语 → 中文，不做语言路由，Whisper 验证后整体移除」；本 ADR 把范围扩到「中英优先 + 其他语种兜底」，并保留 Whisper 作为多语种分支。0106 的引擎内部决策（Qwen3-ASR wgpu sidecar、Ultra 词级对齐、60s 分块切静音、进程契约、供应链钉源）**继续有效，不被取代**。

## Context

### 当前三条链路（已实施，ADR-0106 实施修订）

| 链路 | 现状 | 关键事实 |
|---|---|---|
| 视频整片字幕 | Qwen3-ASR-0.6B + Qwen3-ForcedAligner-Ultra（Rust/wgpu 原生 sidecar，无 Python），60s 分块优先切静音，真词级时间戳 → `asr_timeline_builder` 断句 | 中文 AISHELL-2 CER 3.15%、方言 KeSpeech 7.08%、粤语 9.50%；英文 GigaSpeech 8.88（Whisper large-v3：5.06 / 28.79 / 16.23 / 9.76） |
| 实时字幕 | `sherpa_onnx ^2.0.3` + Nemotron-3.5-0.6B 流式（657,601,403 B），16 kHz PCM 100 ms 块，端点 rule `0.6 / 1.2` | 实测首 partial 782 ms，端点延迟 166 / 739 / 1221 ms |
| 翻译 | TranslateGemma 4B GGUF（2,489,909,312 B）经 llama-server `127.0.0.1:8760/v1`（OpenAI 兼容），或 BYOK 云端；批 ~20 句 + 并发 6 + 断点续翻 | 见 [asr.md](../features/asr.md) |

可复用资产：HTDemucs 人声分离（可选）、omniASR-CTC-300M 台本对齐（catalog 内 TODO 项，引擎包未发布）、`AsrEngine` 六边形端口抽象、`live_engine.dart` 的组件就绪探针。

### 用户目标（2026-12）

1. 中英文优先 FunASR，其他语言优先 Whisper。
2. 实时链路：VAD 空档 0.35 s，**说话过程中约 1.2 s 出中文译文**（不是说完话之后），流式先出快速结果，说完后再整句重处理并刷新字幕。
3. 准确率优先级最高，其次速度。
4. 三类场景分别对待：视频整片字幕、实时声音字幕、英译中。

### 上游调研结论（2026-12 核实）

- **FunASR**（ModelScope / FunAudioLLM）：2026 版主力为 `Fun-ASR-Nano-2512`（800 M，zh/en/ja + 中文方言）与 `Fun-ASR-MLT-Nano`（31 语种，800 M），附 `SenseVoiceSmall`（234 M，zh/en/ja/ko/yue，含情感/事件标签）、`Paraformer-zh`（220 M，带 token 时间戳）、`paraformer-zh-streaming`（220 M，流式）、`fsmn-vad`、`ct-punc`。Nano 系列官方路径是 `AutoModel` / vLLM，即 **Python 栈**；GGUF 边缘版存在但转换与运行时支持口径未与本项目对齐。
- **HY-MT1.5-1.8B**（腾讯，2025-12-30）：33 语种 + 5 民族/方言，官方称质量接近自家 7B，定位端侧实时；官方 GGUF 仓库含 `Q4_K_M` / `Q6_K` / `Q8_0`（Q4_K_M 约 1.1 GB），架构 `hunyuan-dense`，llama.cpp 可跑，ctx 262 144。**许可为 `Tencent HY Community License`，明文排除 EU / 英国 / 韩国，含 Acceptable Use Policy**——不是 Apache-2.0。
- **Index-Translate**（bilibili，Apache-2.0）：文本翻译 2B / 9B / 35B-A3B（Qwen3.5 架构，150 语种，FLORES COMET22 0.8655 / WMT24++ 0.8489 / WMT26 Judge 60.26），有官方 GGUF 全量化档，支持 `glossary` 与翻译指令；`Omni` 系列附带中英 ASR 与中英双向语音翻译，但语音指标（中文 CER 13.81、英文 CER 34.26，30 样本固定集）远落后于专用 ASR，且无词级时间戳；`Index-Echo S2TT 2B` 需 ~10 GB 显存（bf16）、A100 上仅 1.4–1.7× 实时、方向限定 zh → en/ja/es。
- **OneAsr**（本项目已参考，v1.5.2）：`VAD → Qwen3-ASR → 词级对齐 → 智能断句`，可选 HTDemucs 前置；与本项目整片链路同构，不需要新增借鉴点。
- **sherpa-onnx**：原生支持 `online-paraformer`（中英、中英粤）、`SenseVoice`、`Whisper`、bilingual zh-en zipformer 与 Nemotron transducer。**这是本项目「引入 FunASR 能力但不引入 Python」的唯一现实入口。**

### 结论性判断

1. FunASR 的整体价值（尤其中文/方言 CER）不能以引入 Python sidecar 为代价换取——那正是 ADR-0106 刚甩掉的 2 GiB+ 依赖。
2. 视频整片字幕的护城河是 **Ultra 的词级时间戳**（卡拉OK、断句、逐词高亮），不是 CER 的第三位小数；换识别模型必须以保住时间轴为前提。
3. 实时链路的真正瓶颈不是 ASR 模型选择，而是 **partial → 翻译的抖动抑制**：直接翻半句会产废译文并闪烁。
4. 翻译是本轮性价比最高的替换点：同一 `llama-server`，换一个 GGUF 文件，体积降 ~55%、首 token 延迟降约 2/3。

## Decision

### 1. 识别不外扩：只增一个「中文流式」零件

- 整片字幕**默认引擎不变**（Qwen3-ASR-0.6B + Ultra）。
- 实时字幕扩为两个流式实现，**按语种路由**（用户 2026-12 选择：自动路由）：
  - `zhParaformer`：sherpa-onnx `online-paraformer`（中英 / 中英粤包），中文优先；
  - `enNemotron`：现网 Nemotron-3.5-0.6B，英文优先。
- **一次只加载一个流式模型**（内存红线见 Consequences），路由依据「本会话最近识别语种 + 用户手选」。
- 设置页保持单行展示，不新增引擎单选控件；仅在「可选增强组件」展开组里提供手动覆盖。

### 2. 翻译走 `MtEngine` 端口，双候选不锁死

在 `lib/features/mt/domain` 定义 `MtEngine` 端口（能力：语种覆盖、术语干预、上下文窗口、体积、首 token 预算），`lib/features/mt/data` 放实现，Riverpod 注入——与 `AsrEngine` 同构。

| 实现 | 权重 | 体积 | 许可 | 定位 |
|---|---|---|---|---|
| `HyMtEngine` | HY-MT1.5-1.8B-GGUF `Q4_K_M` | ~1.1 GB | Tencent HY Community License（排除 EU/UK/KR） | **默认**（用户 2026-12 选择） |
| `IndexTranslateEngine` | Index-Translate-2B-GGUF `Q4_K_M` | ~1.2 GB | Apache-2.0 | 备选，法务/GDPR 区域与对许可敏感的分发渠道 |
| `TranslateGemmaEngine` | TranslateGemma 4B GGUF | 2,489,909,312 B | 现状 | 保留一个版本作回滚路径，随后移除 |

运行时不变：两者都是 llama.cpp GGUF，复用现有 `mtRuntime`（llama-server）启动参数、健康检查、`127.0.0.1:8760/v1` 端口与 OpenAI 兼容契约。

**Prompt 适配层**：HY-MT 1.5 要求语言用**全称**（`Chinese` / `English`），中英方向用中文模板、其他方向用英文模板，输出到此为止不解释；必须替换现有通用英文批量指令，改用模型自带 chat template。Index-Translate 使用其 `glossary` / `--instruction` 契约。批翻沿用现有「批 ~20 句 + 并发 6 + 批级落库 + 断点续翻」，批次内术语一致性由术语表注入保证。

### 3. 许可隔离（区域门控 + 权重不由仓库分发）

沿用以 [ADR-0106](0106-multi-engine-asr.md) 建立的「权重不进安装包、首次运行下载向导 + 尺寸与 SHA-256 校验」路径：

- 仓库**不托管** HY-MT 权重；由用户在下载向导中自行获取（ModelScope 优先，GitHub 次之，手动导入兜底）。
- 下载前展示 `Tencent HY Community License` 全文与 `Acceptable Use Policy`，需显式确认；区域判定命中 **EU / 英国 / 韩国** 时该条目隐藏，默认落到 `IndexTranslateEngine`。
- 组件元数据记录许可标识，随包保留许可文本，满足现有第三方声明体系。

### 4. 实时链路：端点 0.35 s + 只翻已定稿单元 + 句末复评

```
采集(100ms 块) → 流式 ASR partial → 单元边界判定 → 翻译(已冻结单元) → 上屏
                                      ↓ 句末 0.35s 静音
                              Qwen sidecar 整句重识别 → 重翻 → 整句覆盖
```

- **端点参数**：`rule1MinTrailingSilence 0.6 → 0.35`、`rule2 1.2 → 0.7`（`sherpa_streaming_asr.dart`）。0.35 s 比现状激进约 1.7 倍，误切率上升由第 4 条复评兜底，**不得单独上线**。
- **单元边界判定**（纯函数，可单测）：partial 末尾出现标点；或内部静音 ≥ 120 ms；或累计 ≥ 6 字且 300 ms 未变。
- **已冻结单元永不重翻**，译文追加进当前字幕行；未完成尾巴显示原文占位（灰），不送翻译。
- **句末复评**：Qwen sidecar 从「懒启动只服务整片生成」扩为「实时模式常驻 + 优先级队列」，整片任务降为 P1 避免抢占；句末取该句 PCM（前后各 200 ms padding）重识别 + 重翻，**整句覆盖**先前分段译文（行数不增，只改内容）。
- 延迟预算（GPU，RTX 3060 级）：单元说完 → ASR 出字 0.3–0.6 s → 翻译首 token 0.15–0.25 s ≈ **0.5–0.9 s**；整句场景含端点消歧落在 1.0–1.3 s。CPU 上整链 ×5–10，不在承诺范围。

### 5. 整片字幕：主力不变，中文可选档列入规划

- 默认路径不变（Qwen + Ultra），英文字幕尤其不动。
- **阶段 3（可选，纳入规划）**：中文素材可选 `Paraformer-zh`（自带 token 时间戳）或 `SenseVoiceSmall` 作为文本源；`SenseVoiceSmall` 无时间戳，必须接 `omniASR-CTC-300M` 出时间轴，引擎包发布前该档不落地。
- 触发条件：阶段 0 基线显示中文 CER 明显落后 FunASR（门槛见路线表）。

### 6. 多语种：Whisper 保留，不再「验证后移除」

- `asrModel`（large-v3-turbo）组件保留，定位改为「其他语种（非中英）默认引擎」，强制 `vad_filter=true` 抑制静音/音乐段幻觉。
- 语言路由：`zh` / `en` → 第 1 条；其他语种 → Whisper；未知语种先做语种识别（Whisper 自带，或 sherpa LID）再路由。
- ADR-0106 中「Whisper 过渡期后整体移除、UI 目录不再展示双选」的条款由本条取代；「不新增模型选择 UI」的原则保持——路由自动，用户只看到实际生效的引擎与可下载组件行。

### 7. 不吸收的上游能力

| 候选 | 不采用理由 |
|---|---|
| FunASR `AutoModel` / vLLM（`Fun-ASR-Nano` / `MLT-Nano`） | 引入 Python + 模型分发链，与 ADR-0106 体积/启动约束冲突；仅作观察项 |
| FunASR 2pass 流式（online + offline 融合） | 需 Python SDK；本项目以「Qwen sidecar 句末复评」实现同等效果 |
| Index-Translate-`Omni` 作识别器 | 中文 CER 13.81%、英文 34.26%，比专用 ASR 差一个数量级，且无词级时间戳 |
| Index-Echo S2TT 实时化 | ~10 GB 显存、A100 上 1.4–1.7× 实时、方向仅 zh → en/ja/es，不适合消费级实时字幕 |
| 说话人分离 / 字幕工厂队列 | 与播放器定位无关（沿用 ADR-0106 结论） |

## 演进路线

| 阶段 | 内容 | 验收门槛 | 估算 |
|---|---|---|---|
| **0 基线** | 3 组固定样本（中文含方言 30 句 / 英文 / 中英混说各 10 min）+ `tool/eval_asr_mt.dart`（清单模板 `test_assets/eval/manifest.example.json`）；指标入库 | 基线数字落到 `test_assets/fixtures/asr`，任一项后续退步即阻断合并 | 2–3 人日 |
| **1 翻译换血** | `MtEngine` 端口 + 两个 GGUF 适配器 + prompt 适配 + 术语表 + 设置页单行 | 体积 ↓≥45%；344 句整片耗时不超过 TranslateGemma 4B；20 句人工盲评不劣化；批内术语一致率 ≥95% | 4–6 人日 |
| **2 实时字幕** | 0.35 s 端点 + 双语流式路由 + 单元门控 + 句末复评（sidecar 常驻） | 首译延迟 P50 ≤1.2 s / P95 ≤1.8 s；回改率 ≤1.3；中文实时 CER 不劣于 Nemotron 基线；复评后 CER ↓≥20%；50 句误切 ≤5% | 8–12 人日 |
| **3 中文可选档** | `Paraformer-zh` / `SenseVoiceSmall` + CTC 对齐（引擎包就绪后） | 中文 CER 相对 Qwen 提升 ≥10% 才引入该链路 | 5–8 人日 |
| **4 多语种** | Whisper 路由 + VAD filter + LID | 非中英素材可用，幻觉字符率不高于英文基线 | 4–6 人日 |

发布节奏：阶段 0+1 合并一版（纯收益、无新交互概念）；阶段 2 单独一版（有行为变化，需 UI 提示流式结果会被复评覆盖）。

## Consequences

- **体积**：翻译权重 2.49 GB → ~1.1 GB（HY-MT）或 ~1.2 GB（Index-Translate）；实时侧新增 220 M 流式模型，但与 Nemotron 互斥加载，净增约 0。
- **内存**：理想全量常驻 ≈ Nemotron 657 MB + paraformer 220 MB + 翻译 1.1 GB + Qwen 复评 1.6 GB ≈ 3.6 GB，12 GB 参考机可全开；低端机与核显不可行。因此对外分发仍固定两条约束：流式模型**互斥单载**；复评器可关闭（关闭后退化为「流式单遍 + 单次翻译」）。
- **性能 SLO 参考机**：所有延迟/吞吐门槛以 **RTX 4070 Ti 12 GB + Windows** 为唯一参考机（用户个人机）。公司机、核显、CI runner 的数字不作为验收依据；下限保护目标（RTX 3060 级与核显）只保证功能可用，不承诺 1.2 s。基线报告落 `test_assets/eval/baseline/<label>.md` 并随仓库提交——`build/` 被 gitignore，不能作为证据。
- **延迟收益**：翻译侧首 token 从 TranslateGemma 4B 的数百毫秒量级降到 1.8B 的百毫秒量级；实时侧新增段式上屏，用户不再等整句。
- **合规**：HY-MT 权重受腾讯社区许可约束（EU/UK/KR 排除），仓库不分发权重、安装向导强制确认、区域隐藏；`IndexTranslateEngine` 为 Apache-2.0 兜底。
- **测试与文档**：单元边界判定、CER/WER、路由决策全部为纯函数并进 `test/features/`；实施时须同步更新 [asr.md](../features/asr.md)（实时链路、复评、端点参数、翻译安装行）、[ai.md](../features/ai.md)（翻译模型行）与 ADR-0106 的「已被部分取代」标注。
- **回滚**：`MtEngine` 与流式路由均为端口级开关；关闭门控与复评即退回「现状 Nemotron + 单次翻译」，用户无感。
- **风险**：① `sherpa_onnx ^2.0.3` 的 Flutter 绑定对 `online-paraformer` 分支尚无本项目实测，需先做加载烟测；② 0.35 s 端点在嘈杂环境可能抬高误切率，需真机长时段验证；③ HY-MT prompt 模板与现有批翻 prompt 不兼容，适配层做错会显著掉质量（阶段 1 必须先过盲评）。
