library;

import 'dart:async';

import 'package:enjoy_player/core/logging/log.dart';
import 'package:enjoy_player/data/api/api_exception.dart';
import 'package:enjoy_player/features/ai/data/byok/byok_whisper_client.dart';
import 'package:enjoy_player/features/ai/data/local_qwen_asr_service.dart';
import 'package:enjoy_player/features/ai/domain/capabilities/asr_capability.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_request.dart';
import 'package:enjoy_player/features/ai/domain/models/asr_result.dart';
import 'package:enjoy_player/features/local_components/data/component_store.dart';
import 'package:http/http.dart' as http;

({String stage, int percent})? parseQwenAsrProgressEvent(
  Map<String, dynamic> json,
) {
  final stage = json['stage'];
  final percent = json['percent'];
  if (stage is! String ||
      !{'asr', 'align', 'segment'}.contains(stage) ||
      percent is! num ||
      !percent.isFinite) {
    return null;
  }
  return (stage: stage, percent: percent.toInt().clamp(0, 100));
}

/// Normalizes a BCP-47 tag (`zh-CN`, `en-US`) to the base code the native
/// sidecar accepts (`zh`, `en`). Full names pass through untouched.
String? normalizeQwenLanguage(String? language) {
  final raw = language?.trim();
  if (raw == null || raw.isEmpty) return null;
  final base = raw.split(RegExp('[-_]')).first.trim().toLowerCase();
  return base.isEmpty ? raw : base;
}

final class LocalQwenAsrCapability implements AsrCapability {
  LocalQwenAsrCapability({
    http.Client? httpClient,
    Future<QwenAsrService> Function()? resolveService,
  }) : _httpClient = httpClient,
       _resolveService = resolveService;

  static const baseUrl = 'http://127.0.0.1:$kQwenAsrPort/v1';
  static const model = 'qwen3-asr-1.7b';
  final http.Client? _httpClient;
  final Future<QwenAsrService> Function()? _resolveService;

  @override
  Future<AsrResult> transcribe(AsrRequest request) async {
    if (request.shouldCancel?.call() == true) {
      throw const QwenAsrFailure('asrStatusCancelled');
    }
    final service = _resolveService != null
        ? await _resolveService()
        : QwenAsrService.forStore(ComponentStore(rootOverride: null));
    if (_resolveService == null) service.activate();
    await service.ensure();
    if (request.shouldCancel?.call() == true) {
      throw const QwenAsrFailure('asrStatusCancelled');
    }
    final jobId = QwenAsrService.newRequestId();
    final client = _QwenRequestClient(_httpClient ?? service.client, jobId);
    final cancelled = Completer<Map<String, dynamic>>();
    var polling = false;
    var finished = false;
    void cancelRequest(QwenAsrFailure error) {
      if (!cancelled.isCompleted) cancelled.completeError(error);
      unawaited(
        service.cancel(jobId).catchError((Object error) {
          logNamed('local.qwen').fine('native cancel unavailable: $error');
        }),
      );
    }

    // Hard ceiling for one transcription call. A wedged native job (decoder
    // stuck, GPU driver reset, port hijacked by another process) must surface
    // as an explicit timeout with the server-side job cancelled instead of
    // spinning "generating…" forever.
    final deadline = Timer(const Duration(minutes: 5), () {
      if (finished || cancelled.isCompleted) return;
      cancelRequest(const QwenAsrFailure('asrErrorQwenTimeout'));
    });

    final ticker = Timer.periodic(const Duration(milliseconds: 250), (_) async {
      if (polling || finished) return;
      polling = true;
      try {
        service.requireCurrent();
        if (request.shouldCancel?.call() == true) {
          cancelRequest(const QwenAsrFailure('asrStatusCancelled'));
          return;
        }
        final json = await service.progress(jobId);
        if (finished || json == null) return;
        final progress = parseQwenAsrProgressEvent(json);
        if (progress != null) {
          request.onLocalProgress?.call(progress.stage, progress.percent);
        }
      } on QwenAsrFailure catch (error) {
        if (!finished) cancelRequest(error);
      } on Object catch (error) {
        logNamed('local.qwen').fine('native progress unavailable: $error');
      } finally {
        polling = false;
      }
    });
    try {
      final map = await Future.any([
        postWhisperTranscription(
          baseUrl: service.baseUrl,
          apiKey: service.token,
          audioBytes: request.audioBytes,
          audioPath: request.audioPath,
          filename: request.filename,
          model: model,
          language: normalizeQwenLanguage(request.language),
          prompt: request.prompt,
          responseFormat: 'verbose_json',
          client: client,
        ),
        cancelled.future,
      ]);
      service.requireCurrent();
      if (map['engine'] != kQwenAsrEngine ||
          map['alignment'] != kQwenAlignmentEngine) {
        throw const QwenAsrFailure('asrErrorQwenAlignment');
      }
      final warnings = map['warnings'];
      if (warnings is List && warnings.isNotEmpty) {
        logNamed('local.qwen').warning('native degradation: $warnings');
      }
      final result = AsrResult.fromJson(map).withRepairedWordTimings();
      result.validateRequiredWordTimings();
      logNamed('local.qwen').info(
        'native transcription and alignment completed: segments=${result.segments?.length ?? 0}',
      );
      return result;
    } on FormatException catch (error) {
      throw QwenAsrFailure('asrErrorQwenAlignment', '$error');
    } on TypeError catch (error) {
      throw QwenAsrFailure('asrErrorQwenAlignment', '$error');
    } on ApiException catch (error) {
      final details = (error.body ?? error.message).toString().toLowerCase();
      final key = error.statusCode == 409
          ? 'asrErrorQwenBusy'
          : details.contains('token_limit') || details.contains('window')
          ? 'asrErrorQwenIncomplete'
          : ['align', 'word_time', 'word_duration'].any(details.contains)
          ? 'asrErrorQwenAlignment'
          : 'asrErrorQwenConnection';
      throw QwenAsrFailure(key, error.message);
    } on http.ClientException catch (error) {
      throw QwenAsrFailure('asrErrorQwenConnection', '$error');
    } finally {
      finished = true;
      deadline.cancel();
      ticker.cancel();
    }
  }
}

final class _QwenRequestClient extends http.BaseClient {
  _QwenRequestClient(this.inner, this.jobId);
  final http.Client inner;
  final String jobId;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers['X-SP-Request-Id'] = jobId;
    return inner.send(request);
  }
}
