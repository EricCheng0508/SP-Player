# SP Player

**本地优先的外语精听播放器**（Windows）。无账号、无订阅、无云端依赖；
AI 只连你自己填的端点，语音识别和翻译都可以完全跑在本机，音频不出机器。

> 基于 [baizhiheizi/enjoy_player](https://github.com/baizhiheizi/enjoy_player)
> （AGPL-3.0）深度重构：移除账号 / 积分 / 云同步 / 云端 API 整条脊柱
> （见 [ADR-0107](docs/decisions/0107-local-only-no-account-spine.md)），
> 替换为全本地实现。沿用 AGPL-3.0 许可，见 [LICENSE](LICENSE)。

## 下载

到 [Releases](https://github.com/EricCheng0508/SP-Player/releases/latest) 下载：

| 文件 | 适合谁 |
|---|---|
| `SP-Player-x.y.z-portable-win64.zip` | **推荐**。解压即用，不写注册表 |
| `SPPlayer-Setup-x.y.z.exe` | 安装包，带开始菜单 / 卸载项 |

两个包都不含本地组件（识别 / 翻译运行时与模型，单资产超 2GiB）——
首次使用时在应用内一键安装，或手动放到 `components\` 目录。

## 它能做什么

- **精听播放**：本地视频 / YouTube，逐句循环、跟读、听写、生词本
- **字幕**：faster-whisper large-v3-turbo 本地生成，或导入 SRT / 抓取 YouTube 自带字幕；
  词级卡拉OK高亮
- **实时字幕**：Qwen3-ASR 1.7B 原生流式会话，边播边出字；本地跟读评估另用 Qwen 强制对齐
- **AI 翻译**：全片句子手动一键批翻为 LLM 调用（省 token、上下文更准），
  支持任何 OpenAI 兼容端点（云端 API 或 Ollama / LM Studio 等本地模型）
- **本地翻译**：llama.cpp + TranslateGemma 4B，完全离线
- **发音**：有道在线发音音频，单词即点即读；文本合成默认使用 Windows 系统语音
- **本地跟读评估**：按识别文字匹配度、漏词及停顿反馈，不等同于音素级发音诊断；不提供 Azure 评分配置入口

数据全部落在一台机器的一个本地库（`enjoy_player_local.sqlite`）里，
没有登录，也没有多用户。

## 架构一览

| | 是什么 | 干什么 |
|---|---|---|
| 播放器 | 本仓库，Flutter + libmpv | 播放、字幕、逐句练 |
| 本地组件 | 离线 Whisper、实时/评估 Qwen + llama.cpp | 语音识别、离线翻译 |

播放器自带识别服务的托管：静默拉起、端口探测、退出即回收，
监听 `http://127.0.0.1:8000/v1`，不需要外挂任何脚本。

## 构建与运行

```powershell
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter build windows --release
```

产物在 `build\windows\x64\runner\Release\`，整个目录一起拷走即可运行
（首次使用需在应用内安装本地组件，或预置到 `components\` 目录）。

识别模型与运行时通过 GitHub 的 `components-v1` release 分发
（单资产超 2GiB，不随安装包走；Qwen3-ASR 权重另有 ModelScope 镜像）。

### 发版

打 tag 即自动出包并发布 Release（GitHub Actions，Windows 托管运行器）：

```bash
git tag v0.10.5
git push origin main v0.10.5
```

产出便携版 zip 与 Inno Setup 安装包，见
[.github/workflows/release_windows.yml](.github/workflows/release_windows.yml)。

## 环境要求

- Flutter 3.x（桌面 stable，CI 固定 3.47.6）
- Visual Studio 2022，含「使用 C++ 的桌面开发」负载
- FFmpeg（essentials 构建）

## 与上游的差别

删掉账号、积分、云同步、云端 API 整条脊柱（登录 / PKCE 深链 / 按用户
多库切换 / `sync_queue` 出站同步 / worker 业务 API / 积分与订阅 UI），
替换为本地实现：Whisper 离线识别、Qwen 实时识别/朗读匹配评估、llama.cpp 翻译、BYOK 端点直连。
唯一保留的服务端依赖是 Discover 的 YouTube 频道订阅 feed（RSSHub 代理，
无鉴权）。详见 [ADR-0107](docs/decisions/0107-local-only-no-account-spine.md)。
不建议与上游合并——改动面太大，冲突必然大面积出现。

## 许可

AGPL-3.0。第三方组件（`packages/ffmpeg_kit_flutter_new` 等）版权声明一并保留。
