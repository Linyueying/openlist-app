import 'package:flutter/widgets.dart';
import 'package:prism_ui/l10n.dart';

/// prism_ui 组件自身的文案（返回、取消、复制等）。
///
/// 组件会在 `Localizations.of<UiLocalizations>` 里找它，
/// 所以必须通过 [localizationsDelegates] 注册。
class AppUiLocalizations implements UiLocalizations {
  const AppUiLocalizations();

  static const LocalizationsDelegate<UiLocalizations> delegate =
      _AppUiLocalizationsDelegate();

  @override
  String get back => '返回';

  @override
  String get cancel => '取消';

  @override
  String get clearSearch => '清除搜索';

  @override
  String get close => '关闭';

  @override
  String get copy => '复制';

  @override
  String get cut => '剪切';

  @override
  String get dialog => '对话框';

  @override
  String get hidePassword => '隐藏密码';

  @override
  String get more => '更多';

  @override
  String get noSearchResults => '没有搜索结果';

  @override
  String get paste => '粘贴';

  @override
  String get reset => '重置';

  @override
  String get search => '搜索';

  @override
  String get select => '选择';

  @override
  String get selectAll => '全选';

  @override
  String get showLess => '收起';

  @override
  String get showMore => '展开';

  @override
  String get showPassword => '显示密码';

  @override
  String get sort => '排序';

  @override
  String get submit => '确定';
}

class _AppUiLocalizationsDelegate
    extends LocalizationsDelegate<UiLocalizations> {
  const _AppUiLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'zh' || locale.languageCode == 'en';

  @override
  Future<UiLocalizations> load(Locale locale) async =>
      const AppUiLocalizations();

  @override
  bool shouldReload(_AppUiLocalizationsDelegate old) => false;
}

/// 应用的固定文案。单语言应用，集中在这里便于日后接入 ARB。
abstract final class AppStrings {
  static const appName = 'OpenList';
  static const signIn = '登录';
  static const signOut = '退出登录';
  static const serverAddress = '服务器地址';
  static const serverAddressHint = 'https://drive.example.com';
  static const username = '用户名';
  static const password = '密码';
  static const otpCode = '两步验证码';
  static const otpHint = '6 位数字';
  static const connectFailed = '无法连接';
  static const serverReachable = '服务器可用';
  static const files = '文件';
  static const transfers = '传输';
  static const tasks = '任务';
  static const search = '搜索';
  static const settings = '设置';
  static const root = '根目录';
  static const emptyFolder = '这里还是空的';
  static const emptyFolderHint = '上传一个文件，或新建一个文件夹';
  static const emptySearch = '没有找到匹配的文件';
  static const emptySearchHint = '换个关键词，或在设置里确认服务端已建立索引';
  static const searchHint = '搜索当前目录及子目录';
  static const newFolder = '新建文件夹';
  static const folderName = '文件夹名称';
  static const upload = '上传';
  static const download = '下载';
  static const rename = '重命名';
  static const newName = '新名称';
  static const delete = '删除';
  static const deleteConfirm = '删除后无法恢复，确定继续吗？';
  static const moveTo = '移动到';
  static const copyTo = '复制到';
  static const refresh = '刷新';
  static const sortBy = '排序方式';
  static const sortName = '名称';
  static const sortSize = '大小';
  static const sortModified = '修改时间';
  static const sortType = '类型';
  static const sortAscending = '升序';
  static const sortDescending = '降序';
  static const showHidden = '显示隐藏文件';
  static const viewMode = '显示方式';
  static const viewList = '列表';
  static const viewGrid = '网格';
  static const appearance = '外观';
  static const themeMode = '主题模式';
  static const themeColor = '主题色';
  static const paletteStyle = '配色风格';
  static const account = '账户';
  static const about = '关于';
  static const noPermission = '没有写入权限';
  static const storage = '存储';
  static const openWith = '打开方式';
  static const cannotPreview = '暂不支持预览此类型';
  static const retry = '重试';
  static const cancel = '取消';
  static const confirm = '确定';
  static const done = '完成';
  static const selectAll = '全选';
  static const selectedCount = '已选 {count} 项';
  static const items = '{count} 项';
  static const loading = '加载中…';
  static const modifiedAt = '修改于';
  static const size = '大小';
  static const path = '路径';
  static const copyPath = '复制路径';
  static const copied = '已复制';
  static const uploading = '上传中';
  static const downloading = '下载中';
  static const completed = '已完成';
  static const failed = '失败';
  static const canceled = '已取消';
  static const queued = '排队中';
  static const noTransfers = '没有传输任务';
  static const noTransfersHint = '上传或下载的文件会出现在这里';
  static const clearFinished = '清除已完成';
  static const paused = '已暂停';
  static const pause = '暂停';
  static const resume = '继续';
  static const pauseAll = '全部暂停';
  static const resumeAll = '全部继续';
  static const remove = '删除';
  static const loginSubtitle = '连接你的 OpenList 服务器';
  static const probing = '正在连接…';
  static const serverNotReachable = '服务器无响应，请检查地址与协议（http / https）';
  static const offlineDownload = '离线下载';
  static const moveToDir = '移动到';
  static const copyToDir = '复制到';
  static const extractArchive = '解压';
  static const lockedDirectory = '该目录已加密';
  static const unlock = '解锁';
  static const directoryPassword = '目录密码';
}
