import 'package:flutter/material.dart';

/// Makes [screen] the only screen on the stack (back exits the app).
void goToRoot(BuildContext context, Widget screen) {
  Navigator.of(context).pushAndRemoveUntil(
    MaterialPageRoute<void>(builder: (_) => screen),
    (_) => false,
  );
}
