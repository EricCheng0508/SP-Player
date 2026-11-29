import 'package:enjoy_player/features/local_components/domain/component_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Qwen runtime is bundled and excluded from downloadable model group',
    () {
      final runtime = specOf(ComponentKind.qwenAsrRuntime);
      expect(runtime.isBundled, isTrue);
      expect(runtime.bundledEntry, 'sp-qwen-asr-server.exe');
      expect(runtime.host, isEmpty);
      expect(runtime.files, isEmpty);
      expect(runtime.extract, isFalse);
      expect(runtime.archiveEntry, isNull);
      expect(runtime.uiGroupId, isNull);
      expect(
        kComponentSpecs
            .where((spec) => spec.uiGroupId == 'qwenAsr')
            .map((spec) => spec.kind),
        [ComponentKind.qwenAsrModel, ComponentKind.qwenAlignerModel],
      );
    },
  );

  test(
    'Qwen original checkpoint pins official owner, revision, size and hash',
    () {
      final spec = specOf(ComponentKind.qwenAsrModel);
      expect(spec.installDirName, 'asr-models/qwen3-asr-0.6b');
      expect(spec.host, kModelScope);
      expect(spec.isBundled, isFalse);
      expect(spec.optional, isFalse);
      expect(spec.files.map((file) => file.relativePath), [
        'config.json',
        'model.safetensors',
        'tokenizer.json',
      ]);
      final expected = <String, (int, String)>{
        'config.json': (
          2398,
          '9eecf6f1b383e343889c2e6010e632590fa57d4bc678e151c7d6a160a0dfb04a',
        ),
        'model.safetensors': (
          1564928088,
          'd3f212dd20abecd315d830bc54ae3865e56ebfc3276484e57b771288ba27fd35',
        ),
        'tokenizer.json': (
          11429653,
          'fe1fad59be22a41ee293363fcf95fdedbc7c93f3b49270b1d2e18bd1399a7a05',
        ),
      };
      for (final file in spec.files) {
        expect(file.expectedBytes, expected[file.relativePath]!.$1);
        expect(file.sha256, expected[file.relativePath]!.$2);
        expect(
          file.remotePath,
          'Qwen/Qwen3-ASR-0.6B-hf/resolve/c4650525d0d40f32f1517abe624a89be04386bef/${file.relativePath}',
        );
        expect(
          componentFileUrl(spec, file, kHfChinaMirror),
          '$kModelScope/${file.remotePath}',
        );
      }
    },
  );

  test('Ultra aligner pins all seven files including local head', () {
    final spec = specOf(ComponentKind.qwenAlignerModel);
    expect(spec.installDirName, 'asr-models/qwen3-forced-aligner-ultra');
    expect(spec.host, kModelScope);
    expect(spec.optional, isFalse);
    final expected = <String, (int, String)>{
      'config.json': (
        5632,
        'a2521a05badbd1ab064dbc1645579b99e3ed5e31a317650753ded6a0bd4d1298',
      ),
      'model.safetensors': (
        1835544544,
        'e6fcf5be2c11b265f7217ba6102917a7fe64438506357be6999f6ad5a707cb5f',
      ),
      'tokenizer.json': (
        11429688,
        '90934377d8ceace196d3c8f872df96c8b48c6206f019b65e4ac631c04ee18f59',
      ),
      'tokenizer_config.json': (
        12696,
        'bee4786e25db33d3e8acb4c7a37c4ccf8d5a3d843b9cafb75a91d4ba774ad38f',
      ),
      'local_head/config.json': (
        1150,
        'd3bb91b1c29742f4d5e71507d61e52754d8ee237dc3b2e92500e61c4aa0e3f8e',
      ),
      'local_head/model.safetensors': (
        1623376,
        '50a70d6ed969446770fb9dc1063f5f4e6e4c86eac05fd3efb637492407d0e2ac',
      ),
      'local_head/normalizer.json': (
        4370,
        '24f6d4fa08dd78e12f7d15a75b0d8b0cd3172bbdfdaa7ae055ca2c64db660ae7',
      ),
    };
    expect(spec.files.map((file) => file.relativePath), expected.keys);
    for (final file in spec.files) {
      expect(file.expectedBytes, expected[file.relativePath]!.$1);
      expect(file.sha256, expected[file.relativePath]!.$2);
      expect(
        file.remotePath,
        'eclipse005/Qwen3-ForcedAligner-Ultra/resolve/2088fd62a25efd6d0949ed1ffe08356596742f18/${file.relativePath}',
      );
      expect(
        componentFileUrl(spec, file, kHfChinaMirror),
        '$kModelScope/${file.remotePath}',
      );
    }
    expect(spec.uiGroupId, 'qwenAsr');
    expect(spec.uiGroupSizeHint, '约 3.43 GB');
    expect(
      specOf(ComponentKind.qwenAsrModel).uiGroupSizeHint,
      spec.uiGroupSizeHint,
    );
    expect(
      spec.files.fold<int>(0, (total, file) => total + file.expectedBytes!) +
          specOf(
            ComponentKind.qwenAsrModel,
          ).files.fold<int>(0, (total, file) => total + file.expectedBytes!),
      3424981595,
    );
  });

  test('local translation is one group with the exact GGUF byte length', () {
    final runtime = specOf(ComponentKind.mtRuntime);
    final model = specOf(ComponentKind.mtModel);
    expect(runtime.uiGroupId, 'localTranslation');
    expect(model.uiGroupId, runtime.uiGroupId);
    expect(
      kComponentSpecs
          .where((spec) => spec.uiGroupId == runtime.uiGroupId)
          .map((spec) => spec.kind),
      [ComponentKind.mtRuntime, ComponentKind.mtModel],
    );
    expect(model.files.single.relativePath, 'translategemma-4b-it-Q4_K_M.gguf');
    expect(model.files.single.minBytes, 2489909312);
    expect(model.files.single.expectedBytes, 2489909312);
  });

  test('legacy specs retain their file and archive contracts', () {
    for (final spec in kComponentSpecs.where(
      (spec) => !{
        ComponentKind.qwenAsrRuntime,
        ComponentKind.qwenAsrModel,
        ComponentKind.qwenAlignerModel,
        ComponentKind.mtModel,
        ComponentKind.liveAsr,
      }.contains(spec.kind),
    )) {
      expect(spec.isBundled, isFalse);
      expect(spec.files, isNotEmpty);
      for (final file in spec.files) {
        expect(file.expectedBytes, isNull);
        expect(file.sha256, isNull);
      }
    }
    expect(specOf(ComponentKind.asrRuntime).archiveEntry, 'sp-asr-server.exe');
    expect(
      specOf(ComponentKind.asrModel).installDirName,
      'asr-models/large-v3-turbo',
    );
    expect(
      specOf(ComponentKind.ctcAlignerModel).installDirName,
      'asr-models/omniasr-ctc-300m',
    );
  });
}
