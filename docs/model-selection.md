# 模型选型：字幕识别与翻译

> 状态：**提案，未实施**。本文只记录选型结论与证据，不代表已落地，也不改动当前代码。
> 优先级：准确率 > 速度；速度底线见"实时"一节。

## 1. 结论速览

| 任务 | 首选 | 备选 | 理由 |
|---|---|---|---|
| 视频字幕（中文 / 中英混说） | FunASR Paraformer-large | SenseVoiceSmall（快，无词级时间戳） | 中文识别领先，原生长时间戳，适合做字幕与卡拉OK高亮 |
| 视频字幕（英文） | Whisper large-v3 | FunASR Fun-ASR-Nano | 干净语音英文 WER 更低 |
| 视频字幕（其他语言） | Whisper large-v3 | Whisper large-v3-turbo | 多语种覆盖最广 |
| 实时字幕首过（中/英） | FunASR Paraformer-zh-streaming（600 ms 分块） | sherpa-onnx streaming zipformer | 流式专用权重，低延迟 |
| 实时字幕首过（其他语言） | Whisper 滑窗流式（whisper.cpp stream） | — | 其他语种缺少成熟流式权重 |
| 实时字幕二过（端点后重解码） | 该语种离线首选模型 | — | 用一次额外推理换准确率 |
| 英译中 | HY-MT 1.5 1.8B（GGUF / llama.cpp） | Hunyuan-MT-7B（更准更慢）、Index-Translate 2B（150 语种、术语指令） | 1.8B 体量小、专攻翻译，适合逐句低延迟 |

## 2. 三个参考仓库的真实定位

| 仓库 | 实际定位 | 可承担的任务 |
|---|---|---|
| `eclipse005/OneAsr` | 离线批量字幕：VAD → Qwen3-ASR（0.6B/1.7B）→ 词级对齐（Qwen / CTC）→ 智能分句；wgpu 跨 GPU；**无流式、无 FunASR** | 仅视频字幕 |
| `bilibili/Index-Translate` | 基于 Qwen3.5 的翻译模型家族（2B/9B/35B-A3B，150 语种，GGUF/FP8/FP4）；Omni 版附带中英 ASR 与中英语音翻译；Echo 为语音翻译系列 | 翻译（强项） |
| `modelscope/FunASR` | 识别工具箱：Paraformer 离线/流式、SenseVoiceSmall、Fun-ASR-Nano、FSMN-VAD、标点、时间戳、OpenAI 兼容服务 | 视频字幕 + 实时首过 |

### 关键反证（为什么不把 Omni 当识别用）

Index-Translate 官方基准（同为 30 条固定样本）：

| 模型 | 中文 ASR CER | 英文 ASR CER |
|---|---:|---:|
| Index-Translate-Omni 2B | 13.81 | 34.26 |
| Index-Translate-Omni 9B | 17.89 | 14.41 |
| Index-Translate-Omni 35BA3B | 13.01 | 15.50 |

字幕场景需要个位数 CER/WER，该量级不可用；Omni 的价值在"语音直接出译文"，不在字幕文本质量。

## 3. 管线设计

### 3.1 视频字幕（离线，两段式）

1. 语种判定（可用 VAD 段内的轻量 LID，或按用户设置的语言直接路由）。
2. 识别：中文/中英混说 → Paraformer-large；英文与其他 → Whisper large-v3。
3. 时间轴：Paraformer 自带 token 时间戳；Whisper 需强制对齐（复用现有 Qwen/CTC 对齐器）。
4. 翻译：HY-MT 1.8B 按句翻译，保留术语表提示。
5. 输出：字幕行（原+译）与词级时间轴。

### 3.2 实时字幕（两过）

1. 首过：流式权重按 600 ms 分块出部分结果，**静音端点 0.35 s** 判定句末。
2. 端点后二过：用该语种离线首选模型**重解码这一句**，替换首过文本。
3. 对齐 + 翻译：二过后再翻译，覆盖先前的临时译文。
4. 显示策略：首过文本先上屏（允许被替换），二过结果定稿。

该策略即 Whisper-Streaming 的 LocalAgreement 思路与 FunASR"流式首过 + 离线重打分"的组合；流式错误率偏高是公认代价，靠二过收敛。

### 3.3 翻译（英译中）

- 首选 HY-MT 1.5 1.8B，GGUF Q4_K_M（约 1.1 GB），走 llama.cpp 通道。
- 需要术语一致性或 150 语种时，改用 Index-Translate 2B（Qwen3.5 基座，支持术语与格式指令）。
- 7B（Hunyuan-MT-7B）作为"高质量离线"档，仅在可接受 4 倍成本时启用。

## 4. 延迟可行性（1.2 s 目标）

| 环节 | 估计 | 说明 |
|---|---|---|
| 流式首过出字 | 0.6～0.9 s | 取决于分块与解码速度 |
| 端点判定 | +0.35 s | 静音阈值 |
| 翻译（GPU，短句） | 0.3～0.8 s | 1.8B，输出约 15 token |
| 合计 | **1.0～2.0 s** | GPU 且只翻译当前句时可接近 1.2 s |

明确边界：

- **CPU 上无法稳定达到 1.2 s**，二过重解码会再加一次推理。
- 本仓库已实测的只有流式 Nemotron：首字 **782 ms**、17/17 词（合成英文样本，非真人录音）。
- 未实测：Paraformer 流式、Whisper 滑窗、HY-MT 1.8B 在本项目的真实延迟与质量。

## 5. 与当前实现的差距

| 现状 | 目标 | 改动 |
|---|---|---|
| 离线 Qwen3-ASR 0.6B + Ultra 对齐 | 中文走 Paraformer-large，英文/其他走 Whisper | 新增 FunASR（建议 sherpa-onnx Paraformer ONNX，无 Python 依赖）与 Whisper 路由 |
| 流式 Nemotron（英文验证）/ Qwen 流式试验 | 中文 Paraformer-streaming + 其他语言 Whisper 滑窗 | 新增流式权重与两过调度器 |
| 本地翻译 TranslateGemma 4B | HY-MT 1.5 1.8B | 替换 GGUF 模型与提示模板 |
| 无端点二过 | 端点触发重解码 + 重译 | 新增任务编排与结果覆盖 |

## 6. 待确认

1. 视频字幕是否采用"中文 Paraformer + 英文/其他 Whisper"双引擎路由，或先统一 Whisper large-v3（一套权重，中文略差）。
2. 实时是否只保证中文/英文，其他语言暂不提供实时字幕。
3. 模型分发方式：随包、首次下载，或复用现有组件下载框架。

## 7. 证据来源与可信度

| 结论 | 来源 | 可信度 |
|---|---|---|
| Omni ASR CER 13～34% | Index-Translate README 官方基准表 | 官方自报 |
| OneAsr 无流式、基于 Qwen3-ASR | OneAsr README（master） | 官方文档 |
| FunASR 提供流式 Paraformer / SenseVoice / VAD / 时间戳 | FunASR README | 官方文档 |
| HY-MT 1.5 1.8B 公开可下 | ModelScope 模型接口返回 200（HunYuanDenseV1ForCausalLM） | 已核实存在；**精度为厂商宣称，未本地评测** |
| Nemotron 首字 782 ms | 本项目实测（合成英文） | 已实测，样本非真人 |
| Paraformer / Whisper / HY-MT 在本项目的延迟 | — | **未实测**，接入后需重新标定 |