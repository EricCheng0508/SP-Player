/// Managed local components (local ASR runtime/model, local MT runtime/model).
///
/// Mirrors Transub Player's component model: the app can install, probe and
/// remove each piece itself — no BAT files, no manual Python setup. URLs use
/// GitHub Releases for app-owned runtime packs and Hugging Face for models,
/// with automatic hf-mirror.com switching for mainland China.
library;

/// Managed downloadable and bundled components.
enum ComponentKind {
  /// OpenAI-compatible local transcription service (faster-whisper, frozen exe).
  asrRuntime,

  /// faster-whisper `large-v3-turbo` CTranslate2 model files.
  asrModel,

  /// llama.cpp `llama-server` (Vulkan) runtime for local translation.
  mtRuntime,

  /// TranslateGemma 4B Q4 GGUF — translation-specialized local model.
  mtModel,

  /// Bundled qwen3-asr-wgpu native sidecar.
  qwenAsrRuntime,

  /// Qwen3-ASR-0.6B original safetensors checkpoint.
  qwenAsrModel,

  /// Qwen3-ForcedAligner-Ultra checkpoint and local head.
  qwenAlignerModel,

  /// HTDemucs v4 vocal separation (optional pre-ASR BGM/noise removal).
  vocalSeparation,

  /// CTC forced aligner engine — transcript matching (ADR-0106 §4, P1).
  ctcAlignerRuntime,

  /// omniASR-CTC-300M-v2 weights for transcript matching (P1).
  ctcAlignerModel,

  /// NVIDIA Nemotron-3.5 streaming transducer (int8) for the live captions
  /// real-time engine — sub-second latency, CPU-only decode, no server.
  liveAsr,
}

/// One downloadable file of a [ComponentSpec].
final class ComponentFile {
  const ComponentFile({
    required this.remotePath,
    required this.relativePath,
    required this.minBytes,
    this.expectedBytes,
    this.sha256,
  });

  /// Path on the remote host (Hugging Face repo path or release asset name).
  final String remotePath;

  /// Destination relative to the component's install dir.
  final String relativePath;

  /// Lower bound for "download looks complete" validation.
  final int minBytes;
  final int? expectedBytes;
  final String? sha256;
}

final class ComponentSpec {
  const ComponentSpec({
    required this.kind,
    required this.displayName,
    required this.installDirName,
    required this.host,
    required this.files,
    this.archiveEntry,
    this.bundledEntry,
    this.extract = false,
    required this.sizeHint,
    this.optional = false,
    this.uiGroupId,
    this.uiGroupLabel,
    this.uiGroupSizeHint,
    this.uiGroupNote,
  });

  final ComponentKind kind;

  /// Display name, e.g. `识别运行时`.
  final String displayName;

  /// Directory under the components root.
  final String installDirName;

  /// Download host, e.g. `https://huggingface.co` (mirror-swappable) or a
  /// fixed GitHub Releases base.
  final String host;

  final List<ComponentFile> files;

  /// For archives: the entry to verify after extraction (exe name).
  final String? archiveEntry;
  final String? bundledEntry;

  bool get isBundled => bundledEntry != null;

  final bool extract;

  /// Human size hint for the wizard, e.g. `约 3.2 GB`.
  final String sizeHint;

  /// Optional components can be skipped at install time (download later in
  /// Settings) — e.g. the local translation model.
  final bool optional;

  /// Settings-UI grouping key: specs sharing a group render as ONE row
  /// (e.g. the qwen runtime+model pair shows as a single "识别引擎" row).
  /// Null renders the spec as its own row.
  final String? uiGroupId;

  /// Row title for the merged group row (first spec's value wins).
  final String? uiGroupLabel;

  /// Combined size hint for the merged group row, e.g. `约 1.7 GB`.
  final String? uiGroupSizeHint;

  /// One-line capability note shown under the merged group row title.
  final String? uiGroupNote;
}

/// GitHub Release that hosts SP Player's own runtime packs (the frozen ASR
/// service). Update the tag when publishing a new pack build.
const kComponentsReleaseBase =
    'https://github.com/EricCheng0508/SP-Player/releases/download/components-v1';

/// Release tag for downloadable native component packs.
const kComponentsReleaseBaseV2 =
    'https://github.com/EricCheng0508/SP-Player/releases/download/components-v2';

/// llama.cpp release pinned at implement time (Vulkan x64 build).
const _kLlamaCppTag = 'b10679';

const kHfOfficial = 'https://huggingface.co';
const kHfChinaMirror = 'https://hf-mirror.com';

/// ModelScope host for the Qwen3-ASR weights (mainland-friendly, resumable).
const kModelScope = 'https://modelscope.cn/models';

const _qwenAsrFiles = <ComponentFile>[
  ComponentFile(
    remotePath:
        'Qwen/Qwen3-ASR-0.6B-hf/resolve/c4650525d0d40f32f1517abe624a89be04386bef/config.json',
    relativePath: 'config.json',
    minBytes: 2398,
    expectedBytes: 2398,
    sha256: '9eecf6f1b383e343889c2e6010e632590fa57d4bc678e151c7d6a160a0dfb04a',
  ),
  ComponentFile(
    remotePath:
        'Qwen/Qwen3-ASR-0.6B-hf/resolve/c4650525d0d40f32f1517abe624a89be04386bef/model.safetensors',
    relativePath: 'model.safetensors',
    minBytes: 1564928088,
    expectedBytes: 1564928088,
    sha256: 'd3f212dd20abecd315d830bc54ae3865e56ebfc3276484e57b771288ba27fd35',
  ),
  ComponentFile(
    remotePath:
        'Qwen/Qwen3-ASR-0.6B-hf/resolve/c4650525d0d40f32f1517abe624a89be04386bef/tokenizer.json',
    relativePath: 'tokenizer.json',
    minBytes: 11429653,
    expectedBytes: 11429653,
    sha256: 'fe1fad59be22a41ee293363fcf95fdedbc7c93f3b49270b1d2e18bd1399a7a05',
  ),
];

const _qwenAlignerFiles = <ComponentFile>[
  ComponentFile(
    remotePath:
        'eclipse005/Qwen3-ForcedAligner-Ultra/resolve/2088fd62a25efd6d0949ed1ffe08356596742f18/config.json',
    relativePath: 'config.json',
    minBytes: 5632,
    expectedBytes: 5632,
    sha256: 'a2521a05badbd1ab064dbc1645579b99e3ed5e31a317650753ded6a0bd4d1298',
  ),
  ComponentFile(
    remotePath:
        'eclipse005/Qwen3-ForcedAligner-Ultra/resolve/2088fd62a25efd6d0949ed1ffe08356596742f18/model.safetensors',
    relativePath: 'model.safetensors',
    minBytes: 1835544544,
    expectedBytes: 1835544544,
    sha256: 'e6fcf5be2c11b265f7217ba6102917a7fe64438506357be6999f6ad5a707cb5f',
  ),
  ComponentFile(
    remotePath:
        'eclipse005/Qwen3-ForcedAligner-Ultra/resolve/2088fd62a25efd6d0949ed1ffe08356596742f18/tokenizer.json',
    relativePath: 'tokenizer.json',
    minBytes: 11429688,
    expectedBytes: 11429688,
    sha256: '90934377d8ceace196d3c8f872df96c8b48c6206f019b65e4ac631c04ee18f59',
  ),
  ComponentFile(
    remotePath:
        'eclipse005/Qwen3-ForcedAligner-Ultra/resolve/2088fd62a25efd6d0949ed1ffe08356596742f18/tokenizer_config.json',
    relativePath: 'tokenizer_config.json',
    minBytes: 12696,
    expectedBytes: 12696,
    sha256: 'bee4786e25db33d3e8acb4c7a37c4ccf8d5a3d843b9cafb75a91d4ba774ad38f',
  ),
  ComponentFile(
    remotePath:
        'eclipse005/Qwen3-ForcedAligner-Ultra/resolve/2088fd62a25efd6d0949ed1ffe08356596742f18/local_head/config.json',
    relativePath: 'local_head/config.json',
    minBytes: 1150,
    expectedBytes: 1150,
    sha256: 'd3bb91b1c29742f4d5e71507d61e52754d8ee237dc3b2e92500e61c4aa0e3f8e',
  ),
  ComponentFile(
    remotePath:
        'eclipse005/Qwen3-ForcedAligner-Ultra/resolve/2088fd62a25efd6d0949ed1ffe08356596742f18/local_head/model.safetensors',
    relativePath: 'local_head/model.safetensors',
    minBytes: 1623376,
    expectedBytes: 1623376,
    sha256: '50a70d6ed969446770fb9dc1063f5f4e6e4c86eac05fd3efb637492407d0e2ac',
  ),
  ComponentFile(
    remotePath:
        'eclipse005/Qwen3-ForcedAligner-Ultra/resolve/2088fd62a25efd6d0949ed1ffe08356596742f18/local_head/normalizer.json',
    relativePath: 'local_head/normalizer.json',
    minBytes: 4370,
    expectedBytes: 4370,
    sha256: '24f6d4fa08dd78e12f7d15a75b0d8b0cd3172bbdfdaa7ae055ca2c64db660ae7',
  ),
];

/// All managed components, in wizard install order.
const kComponentSpecs = <ComponentSpec>[
  ComponentSpec(
    kind: ComponentKind.asrRuntime,
    displayName: '识别运行时',
    installDirName: 'asr-server',
    host: kComponentsReleaseBase,
    extract: true,
    archiveEntry: 'sp-asr-server.exe',
    files: [
      ComponentFile(
        remotePath: 'sp-asr-server-windows-x64.zip',
        relativePath: 'sp-asr-server-windows-x64.zip',
        // Actual release asset is ~1.98 GiB — keep the floor well below.
        minBytes: 1800 * 1024 * 1024 ~/ 1,
      ),
    ],
    sizeHint: '约 2.1 GB',
  ),
  ComponentSpec(
    kind: ComponentKind.asrModel,
    displayName: '识别模型 large-v3-turbo',
    installDirName: 'asr-models/large-v3-turbo',
    host: kHfOfficial,
    files: [
      ComponentFile(
        remotePath:
            'mobiuslabsgmbh/faster-whisper-large-v3-turbo/resolve/main/model.bin',
        relativePath: 'model.bin',
        minBytes: 1500 * 1024 * 1024 ~/ 1,
      ),
      ComponentFile(
        remotePath:
            'mobiuslabsgmbh/faster-whisper-large-v3-turbo/resolve/main/config.json',
        relativePath: 'config.json',
        minBytes: 1024,
      ),
      ComponentFile(
        remotePath:
            'mobiuslabsgmbh/faster-whisper-large-v3-turbo/resolve/main/preprocessor_config.json',
        relativePath: 'preprocessor_config.json',
        minBytes: 256,
      ),
      ComponentFile(
        remotePath:
            'mobiuslabsgmbh/faster-whisper-large-v3-turbo/resolve/main/tokenizer.json',
        relativePath: 'tokenizer.json',
        minBytes: 2 * 1024 * 1024,
      ),
      ComponentFile(
        remotePath:
            'mobiuslabsgmbh/faster-whisper-large-v3-turbo/resolve/main/vocabulary.json',
        relativePath: 'vocabulary.json',
        minBytes: 1024 * 1024,
      ),
    ],
    // model.bin X-Linked-Size = 1,617,884,929 bytes.
    sizeHint: '约 1.7 GB',
  ),
  ComponentSpec(
    kind: ComponentKind.qwenAsrRuntime,
    displayName: '千问识别运行时',
    installDirName: 'qwen-asr-server',
    host: '',
    bundledEntry: 'sp-qwen-asr-server.exe',
    files: [],
    sizeHint: '',
  ),
  ComponentSpec(
    kind: ComponentKind.qwenAsrModel,
    displayName: '千问识别模型 Qwen3-ASR-0.6B',
    installDirName: 'asr-models/qwen3-asr-0.6b',
    host: kModelScope,
    uiGroupId: 'qwenAsr',
    uiGroupLabel: '千问识别引擎 Qwen3-ASR',
    uiGroupSizeHint: '约 3.43 GB',
    files: _qwenAsrFiles,
    sizeHint: '约 1.58 GB',
  ),
  ComponentSpec(
    kind: ComponentKind.qwenAlignerModel,
    displayName: 'Qwen3-ForcedAligner-Ultra',
    installDirName: 'asr-models/qwen3-forced-aligner-ultra',
    host: kModelScope,
    uiGroupId: 'qwenAsr',
    uiGroupLabel: '千问识别引擎 Qwen3-ASR',
    uiGroupSizeHint: '约 3.43 GB',
    files: _qwenAlignerFiles,
    sizeHint: '约 1.85 GB',
  ),
  ComponentSpec(
    kind: ComponentKind.vocalSeparation,
    displayName: '人声分离 HTDemucs',
    installDirName: 'vocal-separation',
    host: kComponentsReleaseBaseV2,
    extract: true,
    archiveEntry: 'sp-demucs-server.exe',
    optional: true,
    files: [
      // TODO(components-v2): engine pack (demucs-wgpu + weights, ~84 MB).
      ComponentFile(
        remotePath: 'sp-demucs-windows-x64.zip',
        relativePath: 'sp-demucs-windows-x64.zip',
        minBytes: 60 * 1024 * 1024,
      ),
    ],
    sizeHint: '约 0.1 GB',
  ),
  // --- Transcript matching (P1): CTC aligner engine + omniASR weights.
  ComponentSpec(
    kind: ComponentKind.ctcAlignerRuntime,
    displayName: '台本对齐引擎',
    installDirName: 'ctc-aligner',
    host: kComponentsReleaseBaseV2,
    extract: true,
    archiveEntry: 'sp-ctc-aligner.exe',
    optional: true,
    uiGroupId: 'ctcAligner',
    uiGroupLabel: '台本对齐',
    uiGroupSizeHint: '约 1.4 GB',
    uiGroupNote: '已有校对稿的 SRT/TXT 直接对齐出词级时间轴，文字 100% 准确',
    files: [
      // TODO(components-v2): ctc-forced-aligner-wgpu engine pack.
      ComponentFile(
        remotePath: 'sp-ctc-aligner-windows-x64.zip',
        relativePath: 'sp-ctc-aligner-windows-x64.zip',
        minBytes: 15 * 1024 * 1024,
      ),
    ],
    sizeHint: '约 0.1 GB',
  ),
  ComponentSpec(
    kind: ComponentKind.ctcAlignerModel,
    displayName: '台本对齐模型 omniASR-CTC-300M',
    installDirName: 'asr-models/omniasr-ctc-300m',
    host: kModelScope,
    optional: true,
    uiGroupId: 'ctcAligner',
    uiGroupLabel: '台本对齐',
    uiGroupSizeHint: '约 1.4 GB',
    uiGroupNote: '已有校对稿的 SRT/TXT 直接对齐出词级时间轴，文字 100% 准确',
    files: [
      // TODO(components-v2): pin the exact ModelScope repo path at build time.
      ComponentFile(
        remotePath: 'OneAsr/omniASR-CTC-300M-v2-hf/resolve/main/model.onnx',
        relativePath: 'model.onnx',
        minBytes: 1200 * 1024 * 1024 ~/ 1,
      ),
      ComponentFile(
        remotePath: 'OneAsr/omniASR-CTC-300M-v2-hf/resolve/main/tokenizer.json',
        relativePath: 'tokenizer.json',
        minBytes: 256 * 1024,
      ),
    ],
    sizeHint: '约 1.3 GB',
  ),
  ComponentSpec(
    kind: ComponentKind.mtRuntime,
    displayName: '翻译运行时 llama-server',
    installDirName: 'llama-server',
    host:
        'https://github.com/ggml-org/llama.cpp/releases/download/$_kLlamaCppTag',
    extract: true,
    archiveEntry: 'llama-server.exe',
    uiGroupId: 'localTranslation',
    files: [
      ComponentFile(
        remotePath: 'llama-$_kLlamaCppTag-bin-win-vulkan-x64.zip',
        relativePath: 'llama-$_kLlamaCppTag-bin-win-vulkan-x64.zip',
        minBytes: 20 * 1024 * 1024,
      ),
    ],
    sizeHint: '约 0.1 GB',
  ),
  ComponentSpec(
    kind: ComponentKind.mtModel,
    displayName: '翻译模型 TranslateGemma 4B',
    installDirName: 'mt-models',
    host: kHfOfficial,
    optional: true,
    uiGroupId: 'localTranslation',
    files: [
      ComponentFile(
        remotePath:
            'bullerwins/translategemma-4b-it-GGUF/resolve/main/translategemma-4b-it-Q4_K_M.gguf',
        relativePath: 'translategemma-4b-it-Q4_K_M.gguf',
        minBytes: 2489909312,
        expectedBytes: 2489909312,
      ),
    ],
    sizeHint: '约 2.5 GB',
  ),
  ComponentSpec(
    kind: ComponentKind.liveAsr,
    displayName: '流式识别引擎 Nemotron-3.5 0.6B',
    installDirName: 'live-asr',
    host: kHfOfficial,
    files: [
      ComponentFile(
        remotePath:
            'csukuangfj2/sherpa-onnx-nemotron-3.5-asr-streaming-0.6b-560ms-int8-2026-06-11/resolve/main/encoder.int8.onnx',
        relativePath: 'encoder.int8.onnx',
        minBytes: 657601403,
        expectedBytes: 657601403,
      ),
      ComponentFile(
        remotePath:
            'csukuangfj2/sherpa-onnx-nemotron-3.5-asr-streaming-0.6b-560ms-int8-2026-06-11/resolve/main/decoder.int8.onnx',
        relativePath: 'decoder.int8.onnx',
        minBytes: 14978075,
        expectedBytes: 14978075,
      ),
      ComponentFile(
        remotePath:
            'csukuangfj2/sherpa-onnx-nemotron-3.5-asr-streaming-0.6b-560ms-int8-2026-06-11/resolve/main/joiner.int8.onnx',
        relativePath: 'joiner.int8.onnx',
        minBytes: 9504438,
        expectedBytes: 9504438,
      ),
      ComponentFile(
        remotePath:
            'csukuangfj2/sherpa-onnx-nemotron-3.5-asr-streaming-0.6b-560ms-int8-2026-06-11/resolve/main/tokens.txt',
        relativePath: 'tokens.txt',
        minBytes: 131440,
        expectedBytes: 131440,
      ),
    ],
    sizeHint: '约 0.7 GB',
    optional: true,
  ),
];

ComponentSpec specOf(ComponentKind kind) =>
    kComponentSpecs.firstWhere((s) => s.kind == kind);

/// Swaps huggingface.co for a mirror endpoint when [endpoint] is provided.
String applyHfMirror(String url, String? endpoint) {
  final ep = endpoint?.trim();
  if (ep == null || ep.isEmpty) return url;
  final normalized = ep.endsWith('/') ? ep.substring(0, ep.length - 1) : ep;
  return url
      .replaceFirst('$kHfOfficial/', '$normalized/')
      .replaceFirst('http://huggingface.co/', '$normalized/');
}

/// Full download URL for [file] of [spec], honoring the HF mirror endpoint.
String componentFileUrl(
  ComponentSpec spec,
  ComponentFile file,
  String? hfEndpoint,
) => applyHfMirror('${spec.host}/${file.remotePath}', hfEndpoint);
