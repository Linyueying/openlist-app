import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/prism_ui.dart';

import '../api/admin_api.dart';
import '../api/alist_client.dart';
import '../icons/app_glyphs.dart';
import '../providers/app_providers.dart';
import '../settings/storage_catalog.dart';
import '../widgets/app_feedback.dart';
import '../widgets/app_text_field.dart';

/// 存储节点编辑页。
///
/// 字段不写死：驱动列表接口返回 `common` + `additional` 的字段描述，
/// 这里按类型动态生成开关 / 下拉 / 数字 / 单行 / 多行控件。
/// 服务端新增驱动或字段时，App 不需要跟着发版。
class StorageEditorPage extends ConsumerStatefulWidget {
  const StorageEditorPage({super.key, this.storageId});

  /// 为空表示新建。
  final int? storageId;

  @override
  ConsumerState<StorageEditorPage> createState() => _StorageEditorPageState();
}

class _StorageEditorPageState extends ConsumerState<StorageEditorPage> {
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, String> _values = {};
  final Set<String> _revealed = {};

  Map<String, DriverInfo> _drivers = const {};
  DriverInfo? _driver;
  AdminStorage? _original;
  var _loading = true;
  var _saving = false;
  var _dirty = false;
  String? _error;

  // 创建失败但已入库时 `_original` 会被补上，此时页面应切到编辑模式。
  bool get _isNew => widget.storageId == null && _original == null;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      setState(() {
        _loading = false;
        _error = '尚未登录';
      });
      return;
    }
    try {
      final drivers = await client.listDriverInfo();
      AdminStorage? storage;
      if (!_isNew) {
        storage = await client.getStorage(widget.storageId!);
      }
      DriverInfo? info;
      if (storage != null) {
        info =
            drivers[storage.driver] ??
            await client.getDriverInfo(storage.driver);
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _drivers = drivers;
        _original = storage;
        _loading = false;
        _error = null;
      });
      if (storage != null && info != null) {
        _applyDriver(info, existing: storage);
        setState(() {});
      } else if (storage != null) {
        final driverName = storage.driver;
        setState(() => _error = '服务端没有返回驱动 $driverName 的配置信息');
      }
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    }
  }

  /// 切换/初始化驱动字段。
  ///
  /// [existing] 为空表示新建：所有字段取服务端默认值；
  /// 编辑时以数据库里的值为准，只有缺失的字段才落回默认值。
  void _applyDriver(DriverInfo info, {AdminStorage? existing}) {
    final oldMount = _controllers['mount_path']?.text;
    final oldOrder = _controllers['order']?.text;
    final oldRemark = _controllers['remark']?.text;

    // 旧 TextField 还在树上引用这些 controller，立即 dispose 会在
    // 本帧重建前触发 “used after disposed”。推迟到下一帧再释放。
    final retired = _controllers.values.toList();
    _controllers.clear();
    _values.clear();
    _revealed.clear();
    _driver = info;

    for (final field in info.common) {
      var value = existing == null
          ? field.defaultValue
          : _commonValue(existing, field.name);
      if (existing == null && value.isEmpty) {
        value = _defaultValueOf(field);
      }
      _putValue(field, value);
    }

    // 切驱动时保留用户已经填好的挂载路径 / 排序 / 备注，减少重复输入。
    if (existing == null) {
      if (oldMount != null && oldMount.isNotEmpty) {
        _controllers['mount_path']?.text = oldMount;
      }
      if (oldOrder != null && oldOrder.isNotEmpty) {
        _controllers['order']?.text = oldOrder;
      }
      if (oldRemark != null && oldRemark.isNotEmpty) {
        _controllers['remark']?.text = oldRemark;
      }
    }

    for (final field in info.additional) {
      final raw = existing?.addition[field.name];
      final value = raw == null
          ? _defaultValueOf(field)
          : _stringifyAddition(raw);
      _putValue(field, value);
    }

    if (retired.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final controller in retired) {
          controller.dispose();
        }
      });
    }
    _dirty = false;
  }

  void _putValue(DriverField field, String value) {
    _values[field.name] = value;
    // 没有 options 的 select 只能退化成文本框，否则用户无从下手。
    final editable =
        !field.isBool && (!field.isSelect || field.optionList.isEmpty);
    if (editable) {
      _controllers[field.name] = TextEditingController(text: value);
    }
  }

  String _defaultValueOf(DriverField field) {
    if (field.defaultValue.isNotEmpty) {
      return field.defaultValue;
    }
    if (field.isBool) {
      return 'false';
    }
    return '';
  }

  String _stringifyAddition(Object? raw) {
    if (raw == null) {
      return '';
    }
    if (raw is bool) {
      return raw ? 'true' : 'false';
    }
    if (raw is num || raw is String) {
      return '$raw';
    }
    return jsonEncode(raw);
  }

  String _commonValue(AdminStorage storage, String name) {
    return switch (name) {
      'mount_path' => storage.mountPath,
      'order' => '${storage.order}',
      'remark' => storage.remark,
      'cache_expiration' => '${storage.cacheExpiration}',
      'custom_cache_policies' => storage.customCachePolicies,
      'web_proxy' => '${storage.webProxy}',
      'webdav_policy' => storage.webdavPolicy,
      'proxy_range' => '${storage.proxyRange}',
      'down_proxy_url' => storage.downProxyUrl,
      'disable_proxy_sign' => '${storage.disableProxySign}',
      'order_by' => storage.orderBy,
      'order_direction' => storage.orderDirection,
      'extract_folder' => storage.extractFolder,
      'disable_index' => '${storage.disableIndex}',
      'enable_sign' => '${storage.enableSign}',
      'seed_policy' => storage.seedPolicy,
      _ => '',
    };
  }

  String _valueOf(String name) =>
      _controllers[name]?.text ?? _values[name] ?? '';

  bool _boolOf(String name, {bool fallback = false}) {
    final value = _valueOf(name).trim().toLowerCase();
    if (value.isEmpty) {
      return fallback;
    }
    return value == 'true' || value == '1' || value == 'on';
  }

  int _intOf(String name, {int fallback = 0}) =>
      int.tryParse(_valueOf(name).trim()) ?? fallback;

  void _markDirty() {
    if (!_dirty) {
      setState(() => _dirty = true);
    }
  }

  Future<void> _pickDriver() async {
    if (!_isNew) {
      return;
    }
    if (_driver != null && _dirty) {
      final confirmed = await showFloatingDialog<bool>(
        context: context,
        child: AlertDialog(
          title: '更换驱动会清空当前参数',
          destructive: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('更换'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) {
        return;
      }
    }
    final list = _drivers.values.toList()
      ..sort((a, b) => driverLabel(a.name).compareTo(driverLabel(b.name)));
    final picked = await showFloatingDialog<DriverInfo>(
      context: context,
      child: AlertDialog(
        title: '选择存储驱动',
        hasFields: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
        child: SizedBox(height: 420, child: _DriverPicker(drivers: list)),
      ),
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      _applyDriver(picked);
    });
  }

  Future<void> _pickOption(DriverField field) async {
    final options = field.optionList;
    if (options.isEmpty) {
      return;
    }
    final current = _valueOf(field.name);
    final picked = await showFloatingDialog<String>(
      context: context,
      child: AlertDialog(
        title: driverFieldLabel(field.name),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final option in options)
              PressRegion(
                onTap: () => Navigator.of(context).pop(option),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          driverOptionLabel(option),
                          style: AppTextStyle.body
                              .of(context)
                              .copyWith(
                                color: option == current
                                    ? context.colorScheme.primary
                                    : context.colorScheme.onSurface,
                              ),
                        ),
                      ),
                      if (option == current)
                        GlyphIcon(
                          AppGlyphs.check,
                          size: 15,
                          color: context.colorScheme.primary,
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) {
      return;
    }
    setState(() {
      _values[field.name] = picked;
      _dirty = true;
    });
  }

  Future<void> _save() async {
    final driver = _driver;
    if (driver == null) {
      banner('请先选择存储驱动', level: BannerLevel.error);
      return;
    }
    final mountPath = normalizeStorageMountPath(_valueOf('mount_path'));
    if (mountPath.isEmpty) {
      banner('挂载路径不能为空', level: BannerLevel.error);
      return;
    }
    for (final field in driver.allFields) {
      if (!field.required) {
        continue;
      }
      if (_valueOf(field.name).trim().isEmpty) {
        banner('请填写 ${driverFieldLabel(field.name)}', level: BannerLevel.error);
        return;
      }
    }

    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    setState(() => _saving = true);
    try {
      final storage = _buildStorage(driver, mountPath);
      if (_isNew) {
        await client.createStorage(storage);
      } else {
        await client.updateStorage(storage);
      }
      if (!mounted) {
        return;
      }
      banner(_isNew ? '存储已创建' : '存储已保存', level: BannerLevel.success);
      _close(true);
    } on StorageCreateException catch (error) {
      await _recoverCreated(error);
    } on AlistException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _saving = false);
      banner(error.message, level: BannerLevel.error);
    }
  }

  /// 服务端已经入库但初始化失败：切到编辑模式，用户改完参数再保存。
  Future<void> _recoverCreated(StorageCreateException error) async {
    final client = ref.read(alistClientProvider);
    if (client == null) {
      return;
    }
    try {
      final created = await client.getStorage(error.storageId);
      if (!mounted) {
        return;
      }
      setState(() {
        _original = created;
        _saving = false;
        _dirty = true;
      });
      banner(
        '存储已创建，但驱动初始化失败：${error.message}。修正参数后再次保存即可。',
        level: BannerLevel.error,
      );
    } on AlistException {
      if (!mounted) {
        return;
      }
      setState(() => _saving = false);
      banner(
        '存储已创建（ID ${error.storageId}），但初始化失败：${error.message}。'
        '请返回列表检查配置。',
        level: BannerLevel.error,
      );
    }
  }

  AdminStorage _buildStorage(DriverInfo driver, String mountPath) {
    final addition = Map<String, dynamic>.from(_original?.addition ?? const {});
    for (final field in driver.additional) {
      addition[field.name] = _encodeField(field, _valueOf(field.name));
    }
    final base = _original ?? AdminStorage.empty();
    return base.copyWith(
      mountPath: mountPath,
      driver: driver.name,
      order: _intOf('order'),
      cacheExpiration: _intOf('cache_expiration', fallback: 30),
      customCachePolicies: _valueOf('custom_cache_policies'),
      addition: addition,
      rawAddition: '',
      additionParsed: true,
      remark: _valueOf('remark'),
      disableIndex: _boolOf('disable_index'),
      enableSign: _boolOf('enable_sign'),
      seedPolicy: _valueOf('seed_policy').isEmpty
          ? 'inherit'
          : _valueOf('seed_policy'),
      orderBy: _valueOf('order_by'),
      orderDirection: _valueOf('order_direction'),
      extractFolder: _valueOf('extract_folder'),
      webProxy: _boolOf('web_proxy'),
      webdavPolicy: _valueOf('webdav_policy').isEmpty
          ? 'native_proxy'
          : _valueOf('webdav_policy'),
      proxyRange: _boolOf('proxy_range'),
      downProxyUrl: _valueOf('down_proxy_url'),
      disableProxySign: _boolOf('disable_proxy_sign'),
    );
  }

  Object? _encodeField(DriverField field, String value) {
    final text = value.trim();
    if (field.isBool) {
      return text == 'true' || text == '1' || text == 'on';
    }
    if (field.isNumber) {
      if (text.isEmpty) {
        return 0;
      }
      if (field.isInteger) {
        return int.tryParse(text) ?? text;
      }
      final number = num.tryParse(text);
      if (number == null) {
        return text;
      }
      return number;
    }
    return value;
  }

  Future<void> _onBack() async {
    if (!_dirty) {
      Navigator.of(context).pop();
      return;
    }
    final discard = await showFloatingDialog<bool>(
      context: context,
      child: AlertDialog(
        title: '放弃未保存的修改？',
        destructive: true,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('放弃'),
          ),
        ],
      ),
    );
    if (discard == true && mounted) {
      _close(null);
    }
  }

  /// 先让 PopScope 重建出 `canPop: true`，再真正关闭页面。
  /// 直接 pop 会被仍处于 canPop=false 的旧帧拦住。
  void _close(bool? result) {
    setState(() => _dirty = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        Navigator.of(context).pop(result);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PopScope<Object?>(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_onBack());
        }
      },
      child: Surface(
        color: SurfaceLevel.page.colorOf(colorScheme),
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              _buildHeader(context),
              Expanded(child: _buildBody(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 16, 8),
      child: Row(
        children: [
          _CircleAction(
            glyph: AppGlyphs.arrowBack,
            onPressed: () => unawaited(_onBack()),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _isNew ? '新建存储' : '编辑存储',
                  style: AppTextStyle.headline
                      .of(context)
                      .copyWith(color: colorScheme.onSurface),
                ),
                if (_original != null)
                  Text(
                    _original!.mountPath,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          PressRegion(
            onTap: _saving ? null : () => unawaited(_save()),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
              decoration: ShapeDecoration(
                color: _saving
                    ? colorScheme.primary.withValues(alpha: 0.45)
                    : colorScheme.primary,
                shape: AppShape.full,
              ),
              child: _saving
                  ? SizedBox.square(
                      dimension: 16,
                      child: ActivityIndicator(
                        size: 16,
                        color: colorScheme.onPrimary,
                      ),
                    )
                  : Text(
                      '保存',
                      style: AppTextStyle.caption1
                          .of(context)
                          .copyWith(
                            color: colorScheme.onPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: ActivityIndicator.page());
    }
    final error = _error;
    if (error != null) {
      return _EditorError(message: error, onRetry: _load);
    }
    final driver = _driver;
    if (driver == null) {
      return _NoDriver(onPick: _pickDriver);
    }
    final commonExtras = [
      for (final field in driver.common)
        if (field.name != 'mount_path' &&
            field.name != 'order' &&
            field.name != 'remark')
          field,
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 48),
      children: [
        _DriverCard(driver: driver, editable: _isNew, onTap: _pickDriver),
        if (driver.config.alert.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          _Notice(text: driver.config.alert.trim()),
        ],
        const SizedBox(height: 18),
        _SectionTitle(title: '基础信息'),
        const SizedBox(height: 8),
        _fieldCard(
          driver.field('mount_path') ??
              const DriverField(
                name: 'mount_path',
                type: 'string',
                defaultValue: '',
                options: '',
                required: true,
                help: '',
              ),
        ),
        _fieldCard(
          driver.field('order') ??
              const DriverField(
                name: 'order',
                type: 'number',
                defaultValue: '0',
                options: '',
                required: false,
                help: '',
              ),
        ),
        _fieldCard(
          driver.field('remark') ??
              const DriverField(
                name: 'remark',
                type: 'text',
                defaultValue: '',
                options: '',
                required: false,
                help: '',
              ),
        ),
        if (commonExtras.isNotEmpty) ...[
          const SizedBox(height: 18),
          _SectionTitle(title: '节点选项', subtitle: '代理、缓存、排序等由服务端统一定义的配置'),
          const SizedBox(height: 8),
          for (final field in commonExtras) _fieldCard(field),
        ],
        if (driver.additional.isNotEmpty) ...[
          const SizedBox(height: 18),
          _SectionTitle(
            title: '驱动参数',
            subtitle: '${driverLabel(driver.name)} 专有配置',
          ),
          const SizedBox(height: 8),
          for (final field in driver.additional) _fieldCard(field),
        ],
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(13),
          decoration: ShapeDecoration(
            color: SurfaceLevel.card.colorOf(context.colorScheme),
            shape: AppShape.md,
          ),
          child: Text(
            '保存后服务端会立即重新初始化该存储。若驱动参数有误，'
            '存储会出现在列表里但状态显示为错误，修改后再次保存即可。',
            style: AppTextStyle.caption2
                .of(context)
                .copyWith(
                  color: context.colorScheme.onSurfaceVariant,
                  height: 1.55,
                ),
          ),
        ),
      ],
    );
  }

  Widget _fieldCard(DriverField field) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: _StorageField(
        field: field,
        controller: _controllers[field.name],
        value: _valueOf(field.name),
        revealed: _revealed.contains(field.name),
        onReveal: () => setState(() {
          if (!_revealed.add(field.name)) {
            _revealed.remove(field.name);
          }
        }),
        onChanged: (value) {
          _values[field.name] = value;
          _markDirty();
        },
        onBoolChanged: (value) {
          setState(() {
            _values[field.name] = value ? 'true' : 'false';
            _dirty = true;
          });
        },
        onPick: () => unawaited(_pickOption(field)),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 表单控件
// -----------------------------------------------------------------------------

class _StorageField extends StatelessWidget {
  const _StorageField({
    required this.field,
    required this.controller,
    required this.value,
    required this.revealed,
    required this.onReveal,
    required this.onChanged,
    required this.onBoolChanged,
    required this.onPick,
  });

  final DriverField field;
  final TextEditingController? controller;
  final String value;
  final bool revealed;
  final VoidCallback onReveal;
  final ValueChanged<String> onChanged;
  final ValueChanged<bool> onBoolChanged;
  final VoidCallback onPick;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final label = driverFieldLabel(field.name);
    final help = driverFieldHelp(field.name).isNotEmpty
        ? driverFieldHelp(field.name)
        : field.help;
    final secret = isSecretStorageField(field.name);

    if (field.isBool) {
      return Container(
        padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
        decoration: ShapeDecoration(
          color: SurfaceLevel.card.colorOf(colorScheme),
          shape: AppShape.md,
        ),
        child: Row(
          children: [
            Expanded(
              child: _FieldLabel(
                label: label,
                help: help,
                required: field.required,
              ),
            ),
            const SizedBox(width: 10),
            Switch(
              value: value == 'true' || value == '1' || value == 'on',
              onChanged: onBoolChanged,
            ),
          ],
        ),
      );
    }

    final select = field.isSelect && field.optionList.isNotEmpty;
    if (select) {
      return PressRegion(
        onTap: onPick,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: ShapeDecoration(
            color: SurfaceLevel.card.colorOf(colorScheme),
            shape: AppShape.md,
          ),
          child: Row(
            children: [
              Expanded(
                child: _FieldLabel(
                  label: label,
                  help: help,
                  required: field.required,
                ),
              ),
              const SizedBox(width: 12),
              Container(
                constraints: const BoxConstraints(maxWidth: 150),
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                decoration: ShapeDecoration(
                  color: SurfaceLevel.block.colorOf(colorScheme),
                  shape: AppShape.full,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        value.isEmpty ? '未设置' : driverOptionLabel(value),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    ),
                    const SizedBox(width: 4),
                    GlyphIcon(
                      AppGlyphs.caretDown,
                      size: 12,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    final multiline = field.isMultiline;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
      decoration: ShapeDecoration(
        color: SurfaceLevel.card.colorOf(colorScheme),
        shape: AppShape.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _FieldLabel(label: label, help: help, required: field.required),
          const SizedBox(height: 8),
          Container(
            constraints: BoxConstraints(
              minHeight: multiline ? 92 : 44,
              maxHeight: multiline ? 220 : 44,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: ShapeDecoration(
              color: SurfaceLevel.block.colorOf(colorScheme),
              shape: AppShape.sm,
            ),
            child: Row(
              crossAxisAlignment: multiline
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: AppTextField(
                    // 只读展示型字段没有控制器，给一个空的重建的即可
                    controller: controller ?? TextEditingController(),
                    hint: field.isNumber ? '0' : '未设置',
                    minLines: multiline ? 4 : 1,
                    maxLines: multiline ? 6 : 1,
                    obscure: secret && !revealed && !multiline,
                    keyboardType: field.isNumber
                        ? TextInputType.numberWithOptions(
                            decimal: !field.isInteger,
                            signed: true,
                          )
                        : TextInputType.text,
                    onChanged: onChanged,
                  ),
                ),
                if (secret)
                  PressRegion(
                    onTap: onReveal,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: GlyphIcon(
                        revealed ? AppGlyphs.eyeOff : AppGlyphs.eye,
                        size: 17,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel({
    required this.label,
    required this.help,
    required this.required,
  });

  final String label;
  final String help;
  final bool required;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                label,
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: colorScheme.onSurface),
              ),
            ),
            if (required)
              Text(
                ' *',
                style: AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: colorScheme.error),
              ),
          ],
        ),
        if (help.trim().isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            help.trim(),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption2
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant, height: 1.45),
          ),
        ],
      ],
    );
  }
}

class _DriverCard extends StatelessWidget {
  const _DriverCard({
    required this.driver,
    required this.editable,
    required this.onTap,
  });

  final DriverInfo driver;
  final bool editable;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: editable ? onTap : null,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: ShapeDecoration(
          color: colorScheme.primary.withValues(alpha: 0.09),
          shape: AppShape.lg,
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: colorScheme.primary.withValues(alpha: 0.14),
                shape: AppShape.all(12),
              ),
              child: GlyphIcon(
                AppGlyphs.storage,
                size: 19,
                color: colorScheme.primary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    driverLabel(driver.name),
                    style: AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: colorScheme.onSurface),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      driver.name,
                      if (driver.config.onlyProxy) '仅代理',
                      if (driver.config.noUpload) '只读',
                      if (driver.config.noCache) '无缓存',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            if (editable)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '更换',
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: colorScheme.primary),
                  ),
                  const SizedBox(width: 2),
                  GlyphIcon(
                    AppGlyphs.chevronForward,
                    size: 14,
                    color: colorScheme.primary,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _DriverPicker extends StatefulWidget {
  const _DriverPicker({required this.drivers});

  final List<DriverInfo> drivers;

  @override
  State<_DriverPicker> createState() => _DriverPickerState();
}

class _DriverPickerState extends State<_DriverPicker> {
  final _search = TextEditingController();
  var _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final keyword = _query.trim().toLowerCase();
    final list = [
      for (final driver in widget.drivers)
        if (keyword.isEmpty ||
            driver.name.toLowerCase().contains(keyword) ||
            driverLabel(driver.name).toLowerCase().contains(keyword))
          driver,
    ];
    return Column(
      children: [
        SearchField(
          controller: _search,
          hintText: '搜索驱动',
          glyph: AppGlyphs.search,
          onChanged: (value) => setState(() => _query = value),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: list.isEmpty
              ? Center(
                  child: Text(
                    '没有匹配的驱动',
                    style: AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                )
              : ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (context, index) {
                    final driver = list[index];
                    return PressRegion(
                      onTap: () => Navigator.of(context).pop(driver),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    driverLabel(driver.name),
                                    style: AppTextStyle.body
                                        .of(context)
                                        .copyWith(color: colorScheme.onSurface),
                                  ),
                                  if (driverLabel(driver.name) != driver.name)
                                    Text(
                                      driver.name,
                                      style: AppTextStyle.caption2
                                          .of(context)
                                          .copyWith(
                                            color: colorScheme.onSurfaceVariant,
                                          ),
                                    ),
                                ],
                              ),
                            ),
                            GlyphIcon(
                              AppGlyphs.chevronForward,
                              size: 14,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _NoDriver extends StatelessWidget {
  const _NoDriver({required this.onPick});

  final Future<void> Function() onPick;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(AppGlyphs.storage, size: 38, color: colorScheme.primary),
            const SizedBox(height: 14),
            Text(
              '先选择存储驱动',
              style: AppTextStyle.subheadline
                  .of(context)
                  .copyWith(color: colorScheme.onSurface),
            ),
            const SizedBox(height: 6),
            Text(
              '驱动决定需要填写哪些参数。选好后表单会按服务端返回的字段自动生成。',
              textAlign: TextAlign.center,
              style: AppTextStyle.caption1
                  .of(context)
                  .copyWith(color: colorScheme.onSurfaceVariant, height: 1.5),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: 150,
              child: FilledButton(
                onPressed: () => unawaited(onPick()),
                child: const Text('选择驱动'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: ShapeDecoration(
        color: colorScheme.error.withValues(alpha: 0.08),
        shape: AppShape.md,
      ),
      child: Text(
        text,
        style: AppTextStyle.caption1
            .of(context)
            .copyWith(color: colorScheme.error, height: 1.5),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: AppTextStyle.subheadline
              .of(context)
              .copyWith(color: colorScheme.onSurface),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 2),
          Text(
            subtitle!,
            style: AppTextStyle.caption2
                .of(context)
                .copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ],
    );
  }
}

class _EditorError extends StatelessWidget {
  const _EditorError({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(
              AppGlyphs.close,
              size: 34,
              color: context.colorScheme.error,
            ),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: context.listSubtitleStyle,
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: 120,
              child: FilledButton(
                onPressed: () => unawaited(onRetry()),
                child: const Text('重试'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CircleAction extends StatelessWidget {
  const _CircleAction({required this.glyph, required this.onPressed});

  final Glyph glyph;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return PressRegion(
      onTap: onPressed,
      child: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: SurfaceLevel.block.colorOf(colorScheme),
          shape: AppShape.full,
        ),
        child: GlyphIcon(glyph, size: 16, color: colorScheme.onSurface),
      ),
    );
  }
}

String normalizeStorageMountPath(String input) {
  var path = input.trim();
  if (path.isEmpty) {
    return '';
  }
  if (!path.startsWith('/')) {
    path = '/$path';
  }
  path = path.replaceAll(RegExp(r'/+'), '/');
  if (path.length > 1) {
    path = path.replaceFirst(RegExp(r'/+$'), '');
  }
  return path;
}
