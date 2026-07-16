import 'dart:async';
import 'dart:developer';
import 'package:agora_rtc_engine/agora_rtc_engine.dart';
import 'package:flutter_deepar/flutter_deepar.dart';

/// Bridge that pipes DeepAR AR-processed frames directly into Agora RTC
/// as an external video source.
///
/// Usage:
/// ```dart
/// final deepar = DeepARController();
/// final agoraEngine = createAgoraRtcEngine();
///
/// // Initialize both engines...
/// await deepar.initialize(licenseKey: '...');
/// await agoraEngine.initialize(...);
/// await agoraEngine.getMediaEngine().setExternalVideoSource(
///   enabled: true, useTexture: false,
/// );
///
/// // Create the bridge and start forwarding
/// final bridge = DeepARAgoraBridge(deepAR: deepar, agoraEngine: agoraEngine);
/// await bridge.startForwarding();
///
/// // AR-processed frames now flow into Agora automatically.
/// await bridge.loadEffect('effects/filter.deepar');
/// ```
class DeepARAgoraBridge {
  /// The DeepAR controller providing AR-processed frames.
  final DeepARController deepAR;

  /// The Agora RTC engine to push frames to.
  final RtcEngine agoraEngine;

  StreamSubscription? _frameSub;
  int _frameCount = 0;
  int _droppedCount = 0;
  bool _isForwarding = false;
  bool _pushInFlight = false;

  /// Creates a bridge between DeepAR and Agora.
  ///
  /// Both [deepAR] and [agoraEngine] must be initialized before calling
  /// [startForwarding]. Agora's external video source must also be enabled:
  /// ```dart
  /// await agoraEngine.getMediaEngine().setExternalVideoSource(
  ///   enabled: true, useTexture: false,
  /// );
  /// ```
  DeepARAgoraBridge({
    required this.deepAR,
    required this.agoraEngine,
  });

  /// Whether frames are currently being forwarded.
  bool get isForwarding => _isForwarding;

  /// Number of frames forwarded in the current session.
  int get frameCount => _frameCount;

  /// Number of frames dropped in the current session because the previous
  /// push had not completed yet (backpressure).
  int get droppedCount => _droppedCount;

  /// Start forwarding DeepAR frames to Agora.
  ///
  /// Call this AFTER:
  /// 1. DeepAR is initialized and capturing
  /// 2. Agora engine is initialized
  /// 3. Agora external video source is enabled
  /// 4. Agora startPreview with videoSourceCustom is called
  Future<void> startForwarding() async {
    _frameCount = 0;
    _droppedCount = 0;
    _isForwarding = true;
    _pushInFlight = false;
    _frameSub?.cancel();
    final mediaEngine = agoraEngine.getMediaEngine();
    _frameSub = deepAR.frameStream.listen((frame) {
      if (!_isForwarding) return;
      // Backpressure: if the previous push is still crossing into the Agora
      // engine, drop this frame. Stacking pushes behind a slow consumer only
      // grows latency — dropping keeps the stream real-time.
      if (_pushInFlight) {
        _droppedCount++;
        return;
      }
      _frameCount++;

      try {
        _pushInFlight = true;
        mediaEngine
            .pushVideoFrame(
              frame: ExternalVideoFrame(
                type: VideoBufferType.videoBufferRawData,
                format: frame.format == 'bgra'
                    ? VideoPixelFormat.videoPixelBgra
                    : VideoPixelFormat.videoPixelRgba,
                buffer: frame.data,
                stride: frame.width,
                height: frame.height,
                timestamp: frame.timestamp,
              ),
              videoTrackId: 0,
            )
            .catchError((Object e) {
              // Frame push failures are non-fatal; log sparingly
              if (_frameCount <= 3 || _frameCount % 500 == 0) {
                log('⚠️ [DeepARAgoraBridge] Frame push error #$_frameCount: $e');
              }
            })
            .whenComplete(() => _pushInFlight = false);
      } catch (e) {
        _pushInFlight = false;
        // Frame push failures are non-fatal; log sparingly
        if (_frameCount <= 3 || _frameCount % 500 == 0) {
          log('⚠️ [DeepARAgoraBridge] Frame push error #$_frameCount: $e');
        }
      }
    });
    log('🔗 [DeepARAgoraBridge] Started forwarding frames');
  }

  /// Stop forwarding frames to Agora.
  void stopForwarding() {
    _isForwarding = false;
    _frameSub?.cancel();
    _frameSub = null;
    log('🔗 [DeepARAgoraBridge] Stopped forwarding '
        '(sent $_frameCount frames, dropped $_droppedCount)');
  }

  /// Load a DeepAR effect (convenience passthrough to [DeepARController]).
  Future<void> loadEffect(String? effectPath) => deepAR.loadEffect(effectPath);

  /// Clear the current effect (convenience passthrough).
  Future<void> clearEffect() => deepAR.clearEffect();

  /// Switch camera (convenience passthrough).
  Future<void> switchCamera() => deepAR.switchCamera();

  /// Full cleanup — stops forwarding.
  void dispose() {
    stopForwarding();
  }
}
