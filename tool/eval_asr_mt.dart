// 阶段 0 评测骨架（ADR-0108）：翻译首 token 延迟、端到端耗时、ASR CER/WER 基线。
//
// 运行（需先起 llama-server 与可选 ASR 端点）：
//   dart run tool/eval_asr_mt.dart \
//     --manifest test_assets/eval/manifest.json \
//     --mt-endpoint http://127.0.0.1:8760/v1 \
//     --mt-model hy-mt-1.5-1.8b \
//     --asr-endpoint http://127.0.0.1:8000/v1 \
//     --out build/eval/report.md
//
// manifest 结构见 --help。本脚本只读本地文件与本地回环端点，不访问网络服务。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const String _usage = '''
用法：
  dart run tool/eval_asr_mt.dart --manifest <json> --mt-endpoint <url> [选项]

必填：
  --manifest <path>  评测清单
  --mt-endpoint <u>  OpenAI 兼容翻译端点，如 http://127.0.0.1:8760/v1

可选：
  --mt-model <id>      翻译模型标识（写入报告，默认 local-mt）
  --mt-language-name   语言名用全称发送，如 English（HY-MT 1.5 要求）
  --asr-endpoint <u>   OpenAI 兼容转写端点，给出才计算 CER/WER
  --asr-model <id>     转写模型标识（默认 local-asr）
  --out <path>         报告输出路径（默认 build/eval/report.md）
  --label <text>       本次运行标签，如 hy-mt-1.8b / translate-gemma-4b
  --help               本帮助

manifest：
  {
    "cases": [
      {
        "id": "zh-001",
        "sourceLang": "zh",
        "targetLang": "en",
        "source": "待翻译原文",
        "reference": "参考译文",
        "audio": "clips/zh-001.wav",
        "referenceTranscript": "音频对应的参考转写"
      }
    ]
  }
  audio 相对 manifest 所在目录；audio 与 referenceTranscript 同时存在才统计 CER/WER。
''';

Future<void> main(List<String> argv) async {
  final options = _Options.parse(argv);
  if (options == null) {
    stdout.writeln(_usage);
    exitCode = 64;
    return;
  }

  final cases = await _loadManifest(options.manifestPath);
  final manifestDir = File(options.manifestPath).absolute.parent;

  final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  final translation = _TranslationClient(
    http,
    options.mtEndpoint,
    options.mtModel,
    useLanguageNames: options.useLanguageNames,
  );
  final asrEndpoint = options.asrEndpoint;
  final transcription = asrEndpoint == null
      ? null
      : _TranscriptionClient(http, asrEndpoint, options.asrModel);

  final results = <_CaseResult>[];
  var failures = 0;
  try {
    for (final item in cases) {
      try {
        final probe = await translation.translate(item.source, item.targetLang);
        double? transcriptError;
        String? hypothesis;
        if (transcription != null &&
            item.audioPath != null &&
            item.referenceTranscript != null) {
          final audio = File(_resolve(manifestDir.path, item.audioPath!));
          if (!audio.existsSync()) {
            stderr.writeln('缺少音频：${audio.path}（跳过 CER）');
          } else {
            hypothesis = await transcription.transcribe(audio);
            transcriptError = _errorRate(
              item.referenceTranscript!,
              hypothesis,
              item.isCjk,
            );
          }
        }
        results.add(
          _CaseResult(
            id: item.id,
            sourceLang: item.sourceLang,
            targetLang: item.targetLang,
            output: probe.text,
            reference: item.reference,
            firstTokenMs: probe.firstTokenMs,
            totalMs: probe.totalMs,
            referenceTranscript: item.referenceTranscript,
            transcriptHypothesis: hypothesis,
            transcriptError: transcriptError,
          ),
        );
        stdout.writeln(
          '${item.id.padRight(12)} ttft=${probe.firstTokenMs.round().toString().padLeft(5)}ms '
          'total=${probe.totalMs.round().toString().padLeft(6)}ms'
          '${transcriptError == null ? '' : ' cer=${(transcriptError * 100).toStringAsFixed(2)}%'}',
        );
      } on Object catch (error) {
        failures += 1;
        stderr.writeln('${item.id} 失败：$error');
      }
    }
  } finally {
    http.close(force: true);
  }

  if (results.isEmpty) {
    stderr.writeln('所有 case 均失败，未生成报告');
    exitCode = 65;
    return;
  }

  final report = _renderReport(
    label: options.label,
    mtModel: options.mtModel,
    asrModel: options.asrEndpoint == null ? null : options.asrModel,
    results: results,
  );
  final outFile = File(options.outPath);
  await outFile.parent.create(recursive: true);
  await outFile.writeAsString(report.markdown);
  await File('${options.outPath}.json').writeAsString(report.json);

  stdout
    ..writeln()
    ..writeln(
      '首 token 延迟 P50/P95: ${_fmtMs(report.p50FirstToken)} / ${_fmtMs(report.p95FirstToken)}',
    )
    ..writeln(
      '端到端耗时 P50/P95:   ${_fmtMs(report.p50Total)} / ${_fmtMs(report.p95Total)}',
    );
  if (report.meanTranscriptError != null) {
    stdout.writeln(
      '平均 CER/WER: ${(report.meanTranscriptError! * 100).toStringAsFixed(2)}%',
    );
  }
  if (failures > 0) {
    stderr.writeln('失败 $failures 个 case，详见上方日志');
  }
  stdout.writeln('报告：${outFile.path}');
}

String _resolve(String dir, String relative) {
  if (File(relative).isAbsolute) {
    return relative;
  }
  return '$dir${Platform.pathSeparator}$relative';
}

String _fmtMs(double value) => value.isNaN ? '-' : '${value.round()}ms';

double _percentile(List<double> values, double ratio) {
  if (values.isEmpty) {
    return double.nan;
  }
  final sorted = [...values]..sort();
  if (sorted.length == 1) {
    return sorted.first;
  }
  final position = (sorted.length - 1) * ratio;
  final lower = position.floor();
  final upper = position.ceil();
  if (lower == upper) {
    return sorted[lower];
  }
  return sorted[lower] + (sorted[upper] - sorted[lower]) * (position - lower);
}

final RegExp _cjkPunctuation = RegExp(
  "[\\s，。！？、；：“”‘’（）《》【】…—·,.!?;:\"'()\\[\\]{}<>-]",
);
final RegExp _latinPunctuation = RegExp(r'[^\p{L}\p{N}\s]', unicode: true);
final RegExp _whitespace = RegExp(r'\s+');

String _normalizeCjk(String text) =>
    text.replaceAll(_cjkPunctuation, '').toLowerCase();

String _normalizeLatin(String text) => text
    .replaceAll(_latinPunctuation, ' ')
    .toLowerCase()
    .replaceAll(_whitespace, ' ')
    .trim();

int _editDistance(List<String> reference, List<String> hypothesis) {
  if (reference.isEmpty) {
    return hypothesis.length;
  }
  if (hypothesis.isEmpty) {
    return reference.length;
  }
  var previous = List<int>.generate(hypothesis.length + 1, (i) => i);
  for (var i = 1; i <= reference.length; i += 1) {
    final current = List<int>.filled(hypothesis.length + 1, 0);
    current[0] = i;
    for (var j = 1; j <= hypothesis.length; j += 1) {
      final cost = reference[i - 1] == hypothesis[j - 1] ? 0 : 1;
      final deletion = previous[j] + 1;
      final insertion = current[j - 1] + 1;
      final substitution = previous[j - 1] + cost;
      var best = deletion < insertion ? deletion : insertion;
      if (substitution < best) {
        best = substitution;
      }
      current[j] = best;
    }
    previous = current;
  }
  return previous[hypothesis.length];
}

double _errorRate(String reference, String hypothesis, bool cjk) {
  final refUnits = cjk
      ? _normalizeCjk(reference).split('')
      : _normalizeLatin(
          reference,
        ).split(' ').where((w) => w.isNotEmpty).toList();
  final hypUnits = cjk
      ? _normalizeCjk(hypothesis).split('')
      : _normalizeLatin(
          hypothesis,
        ).split(' ').where((w) => w.isNotEmpty).toList();
  if (refUnits.isEmpty) {
    return hypUnits.isEmpty ? 0 : 1;
  }
  return _editDistance(refUnits, hypUnits) / refUnits.length;
}

bool _isCjkLanguage(String code) =>
    code.toLowerCase().startsWith('zh') ||
    code.toLowerCase().startsWith('ja') ||
    code.toLowerCase().startsWith('ko');

const Map<String, String> _languageNames = {
  'zh': 'Chinese',
  'zh-cn': 'Chinese',
  'zh-tw': 'Traditional Chinese',
  'en': 'English',
  'ja': 'Japanese',
  'ko': 'Korean',
  'fr': 'French',
  'de': 'German',
  'es': 'Spanish',
  'ru': 'Russian',
  'pt': 'Portuguese',
  'it': 'Italian',
  'ar': 'Arabic',
  'th': 'Thai',
  'vi': 'Vietnamese',
};

String _languageName(String code) => _languageNames[code.toLowerCase()] ?? code;

Future<List<_EvalCase>> _loadManifest(String path) async {
  final file = File(path);
  if (!file.existsSync()) {
    stderr.writeln('manifest 不存在：$path');
    exit(66);
  }
  final decoded = jsonDecode(await file.readAsString());
  if (decoded is! Map<String, Object?>) {
    stderr.writeln('manifest 顶层必须是对象');
    exit(65);
  }
  final rawCases = decoded['cases'];
  if (rawCases is! List<Object?>) {
    stderr.writeln('manifest 缺少 cases 数组');
    exit(65);
  }
  final cases = <_EvalCase>[];
  for (final raw in rawCases) {
    if (raw is! Map<String, Object?>) {
      continue;
    }
    final id = raw['id'];
    final source = raw['source'];
    if (id is! String || source is! String) {
      continue;
    }
    cases.add(
      _EvalCase(
        id: id,
        sourceLang: raw['sourceLang'] is String
            ? raw['sourceLang']! as String
            : 'auto',
        targetLang: raw['targetLang'] is String
            ? raw['targetLang']! as String
            : 'zh',
        source: source,
        reference: raw['reference'] is String
            ? raw['reference']! as String
            : null,
        audioPath: raw['audio'] is String ? raw['audio']! as String : null,
        referenceTranscript: raw['referenceTranscript'] is String
            ? raw['referenceTranscript']! as String
            : null,
      ),
    );
  }
  if (cases.isEmpty) {
    stderr.writeln('manifest 没有可用 case');
    exit(65);
  }
  return cases;
}

final class _EvalCase {
  const _EvalCase({
    required this.id,
    required this.sourceLang,
    required this.targetLang,
    required this.source,
    this.reference,
    this.audioPath,
    this.referenceTranscript,
  });

  final String id;
  final String sourceLang;
  final String targetLang;
  final String source;
  final String? reference;
  final String? audioPath;
  final String? referenceTranscript;

  bool get isCjk => _isCjkLanguage(sourceLang);
}

final class _TranslationProbe {
  const _TranslationProbe({
    required this.text,
    required this.firstTokenMs,
    required this.totalMs,
  });

  final String text;
  final double firstTokenMs;
  final double totalMs;
}

final class _Options {
  const _Options({
    required this.manifestPath,
    required this.mtEndpoint,
    required this.mtModel,
    required this.asrEndpoint,
    required this.asrModel,
    required this.outPath,
    required this.label,
    required this.useLanguageNames,
  });

  final String manifestPath;
  final String mtEndpoint;
  final String mtModel;
  final String? asrEndpoint;
  final String asrModel;
  final String outPath;
  final String label;
  final bool useLanguageNames;

  static _Options? parse(List<String> argv) {
    final values = <String, String>{};
    var useLanguageNames = false;
    for (var i = 0; i < argv.length; i += 1) {
      final arg = argv[i];
      if (arg == '--help' || arg == '-h') {
        return null;
      }
      if (!arg.startsWith('--')) {
        continue;
      }
      final key = arg.substring(2);
      if (key == 'mt-language-name') {
        useLanguageNames = true;
        continue;
      }
      if (i + 1 >= argv.length) {
        return null;
      }
      values[key] = argv[i + 1];
      i += 1;
    }
    final manifest = values['manifest'];
    final endpoint = values['mt-endpoint'];
    if (manifest == null || endpoint == null) {
      return null;
    }
    return _Options(
      manifestPath: manifest,
      mtEndpoint: endpoint,
      mtModel: values['mt-model'] ?? 'local-mt',
      asrEndpoint: values['asr-endpoint'],
      asrModel: values['asr-model'] ?? 'local-asr',
      outPath: values['out'] ?? 'build/eval/report.md',
      label: values['label'] ?? 'baseline',
      useLanguageNames: useLanguageNames,
    );
  }
}

final class _TranslationClient {
  const _TranslationClient(
    this._http,
    this._endpoint,
    this._model, {
    required this.useLanguageNames,
  });

  final HttpClient _http;
  final String _endpoint;
  final String _model;
  final bool useLanguageNames;

  Uri get _uri => Uri.parse('$_endpoint/chat/completions');

  String _prompt(String source, String targetLang) {
    final target = useLanguageNames ? _languageName(targetLang) : targetLang;
    if (useLanguageNames) {
      return '将以下文本翻译为$target，注意只需要输出翻译后的结果，不要额外解释：\n\n$source';
    }
    return 'Translate the following segment into $target, without additional '
        'explanation:\n\n$source';
  }

  Future<_TranslationProbe> translate(String source, String targetLang) async {
    final stopwatch = Stopwatch()..start();
    final request = await _http.postUrl(_uri);
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode({
        'model': _model,
        'stream': true,
        'temperature': 0,
        'messages': [
          {'role': 'user', 'content': _prompt(source, targetLang)},
        ],
      }),
    );
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      final body = await response.transform(utf8.decoder).join();
      throw HttpException('翻译端点返回 ${response.statusCode}: $body', uri: _uri);
    }
    final buffer = StringBuffer();
    double? firstTokenMs;
    await for (final line
        in response.transform(utf8.decoder).transform(const LineSplitter())) {
      if (!line.startsWith('data:')) {
        continue;
      }
      final payload = line.substring(5).trim();
      if (payload.isEmpty || payload == '[DONE]') {
        continue;
      }
      final chunk = jsonDecode(payload);
      if (chunk is! Map<String, Object?>) {
        continue;
      }
      final choices = chunk['choices'];
      if (choices is! List<Object?> || choices.isEmpty) {
        continue;
      }
      final first = choices.first;
      if (first is! Map<String, Object?>) {
        continue;
      }
      final delta = first['delta'];
      if (delta is! Map<String, Object?>) {
        continue;
      }
      final content = delta['content'];
      if (content is! String || content.isEmpty) {
        continue;
      }
      firstTokenMs ??= stopwatch.elapsedMicroseconds / 1000;
      buffer.write(content);
    }
    stopwatch.stop();
    final totalMs = stopwatch.elapsedMicroseconds / 1000;
    return _TranslationProbe(
      text: buffer.toString().trim(),
      firstTokenMs: firstTokenMs ?? totalMs,
      totalMs: totalMs,
    );
  }
}

final class _TranscriptionClient {
  const _TranscriptionClient(this._http, this._endpoint, this._model);

  final HttpClient _http;
  final String _endpoint;
  final String _model;

  Future<String> transcribe(File audio) async {
    final boundary = '----sp-eval-${DateTime.now().microsecondsSinceEpoch}';
    final payload = BytesBuilder();
    void field(String name, String value) {
      payload.add(utf8.encode('--$boundary\r\n'));
      payload.add(
        utf8.encode('Content-Disposition: form-data; name="$name"\r\n\r\n'),
      );
      payload.add(utf8.encode('$value\r\n'));
    }

    field('model', _model);
    field('response_format', 'json');
    payload.add(utf8.encode('--$boundary\r\n'));
    payload.add(
      utf8.encode(
        'Content-Disposition: form-data; name="file"; filename="${audio.uri.pathSegments.last}"\r\n',
      ),
    );
    payload.add(utf8.encode('Content-Type: application/octet-stream\r\n\r\n'));
    payload.add(await audio.readAsBytes());
    payload.add(utf8.encode('\r\n--$boundary--\r\n'));

    final request = await _http.postUrl(
      Uri.parse('$_endpoint/audio/transcriptions'),
    );
    request.headers.contentType = ContentType(
      'multipart',
      'form-data',
      parameters: {'boundary': boundary},
    );
    request.add(payload.takeBytes());
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('转写端点返回 ${response.statusCode}: $body');
    }
    final decoded = jsonDecode(body);
    if (decoded is Map<String, Object?> && decoded['text'] is String) {
      return decoded['text']! as String;
    }
    return body.trim();
  }
}

final class _CaseResult {
  const _CaseResult({
    required this.id,
    required this.sourceLang,
    required this.targetLang,
    required this.output,
    required this.reference,
    required this.firstTokenMs,
    required this.totalMs,
    required this.referenceTranscript,
    required this.transcriptHypothesis,
    required this.transcriptError,
  });

  final String id;
  final String sourceLang;
  final String targetLang;
  final String output;
  final String? reference;
  final double firstTokenMs;
  final double totalMs;
  final String? transcriptHypothesis;
  final String? referenceTranscript;
  final double? transcriptError;
}

final class _Report {
  const _Report({
    required this.markdown,
    required this.json,
    required this.p50FirstToken,
    required this.p95FirstToken,
    required this.p50Total,
    required this.p95Total,
    required this.meanTranscriptError,
  });

  final String markdown;
  final String json;
  final double p50FirstToken;
  final double p95FirstToken;
  final double p50Total;
  final double p95Total;
  final double? meanTranscriptError;
}

_Report _renderReport({
  required String label,
  required String mtModel,
  required String? asrModel,
  required List<_CaseResult> results,
}) {
  final firstToken = results.map((r) => r.firstTokenMs).toList();
  final total = results.map((r) => r.totalMs).toList();
  final errors = results
      .map((r) => r.transcriptError)
      .whereType<double>()
      .toList();
  final p50FirstToken = _percentile(firstToken, 0.5);
  final p95FirstToken = _percentile(firstToken, 0.95);
  final p50Total = _percentile(total, 0.5);
  final p95Total = _percentile(total, 0.95);
  final meanError = errors.isEmpty
      ? null
      : errors.reduce((a, b) => a + b) / errors.length;

  final buffer = StringBuffer()
    ..writeln('# ASR / MT 基线报告 · $label')
    ..writeln()
    ..writeln('- 生成时间：${DateTime.now().toIso8601String()}')
    ..writeln('- 翻译模型：$mtModel')
    ..writeln('- 识别模型：${asrModel ?? '（未启用）'}')
    ..writeln('- 样本数：${results.length}')
    ..writeln()
    ..writeln('## 汇总')
    ..writeln()
    ..writeln('| 指标 | 值 |')
    ..writeln('|---|---|')
    ..writeln('| 首 token 延迟 P50 | ${_fmtMs(p50FirstToken)} |')
    ..writeln('| 首 token 延迟 P95 | ${_fmtMs(p95FirstToken)} |')
    ..writeln('| 端到端 P50 | ${_fmtMs(p50Total)} |')
    ..writeln('| 端到端 P95 | ${_fmtMs(p95Total)} |')
    ..writeln(
      '| 平均 CER/WER | ${meanError == null ? '（未启用）' : '${(meanError * 100).toStringAsFixed(2)}%'} |',
    )
    ..writeln()
    ..writeln('## 明细')
    ..writeln()
    ..writeln('| case | 方向 | 首 token | 端到端 | CER/WER | 输出 |')
    ..writeln('|---|---|---|---|---|---|');
  for (final result in results) {
    final error = result.transcriptError;
    buffer.writeln(
      '| ${result.id} | ${result.sourceLang}→${result.targetLang} | '
      '${_fmtMs(result.firstTokenMs)} | ${_fmtMs(result.totalMs)} | '
      '${error == null ? '-' : '${(error * 100).toStringAsFixed(2)}%'} | '
      '${result.output.replaceAll('|', r'\|')} |',
    );
  }
  if (meanError != null) {
    buffer
      ..writeln()
      ..writeln('## 转写明细')
      ..writeln()
      ..writeln('| case | 参考 | 假设 |')
      ..writeln('|---|---|---|');
    for (final result in results.where((r) => r.transcriptHypothesis != null)) {
      buffer.writeln(
        '| ${result.id} | ${result.referenceTranscript ?? '-'} | '
        '${result.transcriptHypothesis!.replaceAll('|', r'\|')} |',
      );
    }
  }

  return _Report(
    markdown: buffer.toString(),
    json: const JsonEncoder.withIndent('  ').convert({
      'label': label,
      'generatedAt': DateTime.now().toIso8601String(),
      'mtModel': mtModel,
      'asrModel': asrModel,
      'cases': [
        for (final result in results)
          {
            'id': result.id,
            'sourceLang': result.sourceLang,
            'targetLang': result.targetLang,
            'firstTokenMs': result.firstTokenMs,
            'totalMs': result.totalMs,
            'transcriptError': result.transcriptError,
            'output': result.output,
          },
      ],
      'summary': {
        'p50FirstTokenMs': p50FirstToken,
        'p95FirstTokenMs': p95FirstToken,
        'p50TotalMs': p50Total,
        'p95TotalMs': p95Total,
        'meanTranscriptError': meanError,
      },
    }),
    p50FirstToken: p50FirstToken,
    p95FirstToken: p95FirstToken,
    p50Total: p50Total,
    p95Total: p95Total,
    meanTranscriptError: meanError,
  );
}
