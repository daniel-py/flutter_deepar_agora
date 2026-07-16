# Design: fully-native DeepAR → Agora frame push

## Status

Proposed (not implemented). As of flutter_deepar 0.1.5/0.1.6 + flutter_deepar_agora 0.1.1
the Dart-transit pipeline is gated (frame dropping), allocation-free per frame, and runs at
540×960 when the app requests it — this removes the pathological Android lag. The remaining
structural cost is that every frame still crosses native → Dart → native:

1. Kotlin/Swift copies the DeepAR RGBA frame into the EventChannel message (1 copy + codec encode)
2. The engine copies it into the Dart heap (1 copy)
3. `pushVideoFrame` copies it back into Agora's native memory (1 copy)

At 540×960 RGBA (~2.1 MB) and ~24fps that is ~150 MB/s of memcpy that a native push would
eliminate entirely.

## Why this cannot be done in Java/Swift alone

`RtcEngine.getNativeHandle()` (Dart) returns the C++ `agora::rtc::IRtcEngine*` used by the
iris layer inside agora_rtc_engine. The Agora *Java* SDK offers no way to wrap an existing
native engine pointer, and creating a second Java `RtcEngine` would be a separate engine.
Pushing into the app's engine from the platform side therefore requires a small **C++ (NDK /
iOS static lib) shim** compiled against Agora's native headers:

```cpp
// push_shim.cpp — compiled into flutter_deepar_agora's android/ (and ios/) target
#include <AgoraBase.h>
#include <IAgoraRtcEngine.h>
#include <IAgoraMediaEngine.h>

extern "C" JNIEXPORT jint JNICALL
Java_..._pushFrame(JNIEnv* env, jclass, jlong engineHandle,
                   jobject directBuffer, jint width, jint height, jlong timestampMs) {
  auto* engine = reinterpret_cast<agora::rtc::IRtcEngine*>(engineHandle);
  agora::util::AutoPtr<agora::media::IMediaEngine> media;
  media.queryInterface(engine, agora::rtc::AGORA_IID_MEDIA_ENGINE);
  agora::media::base::ExternalVideoFrame f{};
  f.type   = agora::media::base::ExternalVideoFrame::VIDEO_BUFFER_RAW_DATA;
  f.format = agora::media::base::VIDEO_PIXEL_RGBA;
  f.buffer = env->GetDirectBufferAddress(directBuffer);
  f.stride = width; f.height = height; f.timestamp = timestampMs;
  return media->pushVideoFrame(&f);
}
```

Header/lib sourcing: add `io.agora.rtc:full-sdk` (same version agora_rtc_engine pins) as a
`compileOnly` dependency for headers, and link against the `libagora-rtc-sdk.so` that
agora_rtc_engine already ships in the APK (no duplicate SDK in the app).

## Frame handoff between the two plugins

`flutter_deepar` exposes a static native consumer registry so no frame touches a channel:

```kotlin
// flutter_deepar (Android)
object DeepARFrameBus {
  @Volatile var consumer: ((ByteBuffer, Int, Int, Long) -> Unit)? = null
}
// FlutterDeeparPlugin.sendFrameToFlutter() first offers the frame to
// DeepARFrameBus.consumer; only if null (or a debug flag is set) does it
// fall back to the EventChannel path.
```

`flutter_deepar_agora`'s Android plugin registers itself as the consumer when the Dart side
calls `bridge.startNativeForwarding(engine.getNativeHandle())`, and pushes via the C++ shim.
iOS mirrors this with a Swift singleton + the same shim built as a pod (`CVPixelBuffer` can be
pushed zero-copy via `VIDEO_BUFFER_CVPIXELBUFFER` — iOS gets a true zero-copy path).

## Dart API surface (bridge 0.2.0)

```dart
final bridge = DeepARAgoraBridge(deepAR: deepar, agoraEngine: engine);
await bridge.startForwarding(native: true);   // falls back to Dart transit if shim unavailable
```

Keep the Dart `frameStream` alive for control uses (first-frame handshake, thumbnails):
in native mode, `flutter_deepar` still emits **1 frame per second** on the EventChannel (or an
on-demand `captureFrame()` method) so `LiveStreamingNotifier.captureAndUploadThumbnail` and
the first-frame completer keep working without the 24fps transit cost.

## Risks / effort

- NDK toolchain + Agora native header version pinning against agora_rtc_engine upgrades.
- The consumer registry couples the two plugins' Android/iOS artifacts (keep it reflection-free
  by having flutter_deepar_agora `implementation project`-depend on flutter_deepar's AAR API).
- Estimated effort: 2–4 days including device testing on both platforms.

## Payoff

Removes ~150 MB/s of memcpy + codec work per stream on both platforms; on iOS additionally
zero-copy. After the 0.1.5 gating fixes this is an optimization, not a lag fix — ship it when
frame throughput (e.g. 1080p or 60fps effects) becomes a requirement.
