package app.openlist.client

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    // 传输通知通道：Dart 侧用它拉起前台服务、刷进度、收「全部取消」回调
    TransferChannel.attach(
      this,
      flutterEngine.dartExecutor.binaryMessenger,
    )
    // 「用其它应用打开」：把缓存文件包成 content:// 交给系统选择器
    OpenFileChannel.attach(
      this,
      flutterEngine.dartExecutor.binaryMessenger,
    )
    // 网络信息：免流提示判断「当前是不是移动蜂窝」
    NetworkChannel.attach(
      this,
      flutterEngine.dartExecutor.binaryMessenger,
    )
    // 视频封面：用系统 MediaMetadataRetriever 生成缩略图（详情页封面）
    ThumbnailChannel.attach(
      this,
      flutterEngine.dartExecutor.binaryMessenger,
    )
  }

  override fun onDestroy() {
    // 不要把 Activity 泄漏到静态字段里
    TransferChannel.detachActivity()
    super.onDestroy()
  }
}
