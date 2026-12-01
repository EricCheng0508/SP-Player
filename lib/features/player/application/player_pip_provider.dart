import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import 'player_controller.dart';

final playerPipActiveProvider = StateProvider.autoDispose<bool>((ref) {
  ref.watch(playerControllerProvider.select((session) => session?.mediaId));
  return false;
});

final playerPipShownProvider = StateProvider.autoDispose<bool>((ref) {
  ref.watch(playerPipActiveProvider);
  return false;
});
