import 'package:flutter/widgets.dart';

import 'src/services/controller.dart';
import 'src/services/settings.dart';
import 'src/services/ui_bridge.dart';

/// Quick Drop's engine. The interface is native SwiftUI
/// (macos/Runner/QuickDropUI.swift); this isolate runs headless and handles
/// discovery, the Quick Share protocol and file transfers.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await Settings.load();
  final controller = QuickDropController(settings);
  await controller.start();
  UiBridge(controller).start();
}
