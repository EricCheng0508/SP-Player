import 'package:flutter_riverpod/flutter_riverpod.dart';

final dictateHintVisibleProvider =
    NotifierProvider<DictateHintVisibility, bool>(DictateHintVisibility.new);

class DictateHintVisibility extends Notifier<bool> {
  @override
  bool build() => true;

  void dismiss() => state = false;
  void restore() => state = true;
}
