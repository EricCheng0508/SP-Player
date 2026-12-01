import 'package:flutter_riverpod/flutter_riverpod.dart';

final playerSeekRevisionProvider = NotifierProvider<PlayerSeekRevision, int>(
  PlayerSeekRevision.new,
);

class PlayerSeekRevision extends Notifier<int> {
  @override
  int build() => 0;

  void didSeek() => state++;
}
