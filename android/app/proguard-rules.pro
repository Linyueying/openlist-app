# Flutter 引擎
-keep class io.flutter.** { *; }
-dontwarn io.flutter.embedding.**

# 视频/音频播放器
-keep class com.google.android.exoplayer2.** { *; }
-dontwarn com.google.android.exoplayer2.**

# 保持注解与泛型签名（dio / riverpod 依赖反射较少，但仍建议保留）
-keepattributes Signature
-keepattributes *Annotation*
