import 'package:flutter/material.dart';

Color dictationMissedColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFFF1C36D)
    : const Color(0xFF9A5B00);
