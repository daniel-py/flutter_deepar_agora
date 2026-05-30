/// Bridge plugin that pipes DeepAR AR-processed frames directly into
/// Agora RTC as an external video source.
///
/// ```dart
/// import 'package:flutter_deepar_agora/flutter_deepar_agora.dart';
///
/// final bridge = DeepARAgoraBridge(deepAR: deepar, agoraEngine: engine);
/// await bridge.startForwarding();
/// ```
library flutter_deepar_agora;

export 'src/deepar_agora_bridge.dart';
// Re-export core types so users don't need both imports
export 'package:flutter_deepar/flutter_deepar.dart';
