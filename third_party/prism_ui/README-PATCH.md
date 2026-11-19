# 本地补丁说明

本目录是 [chen08209/prism_ui](https://github.com/chen08209/prism_ui) 的本地副本，
用于锁定依赖并打一处兼容补丁。

## 补丁

**文件**：`lib/liquid_glass.dart:1445`

上游 `main` 分支（提交 `63450c0`）调用：

```dart
builder.pushClipRSuperellipse(corners.toRSuperellipse(rect));
```

在 Flutter 3.47.9 中，`dart:ui` 的 `SceneBuilder.pushClipRSuperellipse`
把 `clipBehavior` 声明为**必填命名参数**：

```dart
ClipRSuperellipseEngineLayer pushClipRSuperellipse(
  RSuperellipse rsuperellipse, {
  required Clip clipBehavior,
  ClipRSuperellipseEngineLayer? oldLayer,
});
```

因此编译报 `Required named parameter 'clipBehavior' must be provided`。
本副本补齐该参数为 `Clip.antiAlias`（与上游意图一致，液态玻璃面板需要抗锯齿裁切）。

## 补丁 2：导航栏图标与选中态（`lib/navigation_dock.dart`）

上游的 Dock 把每个页签图标都以 `fill: 1` 绘制。`GlyphPainter` 对
`GlyphRole.body` 的形状在 `fill = 1` 时整块填色，于是：

- 时钟 `GlyphCircle` 变成**纯黑实心圆**，指针被覆盖 —— 只剩一个没有语义的圆球；
- 线性轮廓路径也被填实，与其他图标视觉重量严重失衡。

本项目是线性图标语境，改为 `fill: 0`，四个页签统一线性绘制。

同一文件另有两处观感修正：

| 位置 | 上游 | 本副本 | 原因 |
| --- | --- | --- | --- |
| `_labelGap` | `2` | `4` | 28dp 图标下文字压迫感强 |
| `_Lens` 底板色相 | `secondary` | `primary` | 种子色派生的 `secondary` 彩度仅 28.9，tone 90 上合成偏灰紫的 `#D6E3FF`，与浅蓝主色不协调 |
| 未选中态颜色 | `onSurfaceVariant` | 浅色模式 `alpha 0.72` | 让浅色玻璃 Dock 更轻盈 |

## 补丁 3：`keepsOpen` 菜单的勾选态（`lib/popup.dart`）

上游 `_PopupMenuState`：

```dart
bool _isChecked(PopupMenuItem item) =>
    (item.checked ?? false) != _toggled.contains(item);

void _toggle(...) { setState(() { flip(_toggled, item); }); onPressed(); }
```

`_toggled` 是 `Set<PopupMenuItem>`，而 `PopupMenuItem` 没重写 `==`。
`keepsOpen: true` 的菜单点完必须重建才能让外层状态生效，重建出来的是**新对象**，
集合里旧的那条永远匹配不上：

- 单选项（`checked: 当前项 == 该项`）→ 勾选 = `新值 ⊕ false ⊆ 新值`，
  表现是「点一次勾不动、点第二次才对」；
- 开关项（`checked: bool`）→ 点一次把外面翻好的值又翻回去，等于点了没反应。

本副本改为：**给了 `checked` 就完全以它为准**，`_toggled` 只服务
`checked == null`（菜单自己托管）的项，并按 `label` 记录。
这是上游语义的收紧，不改变公开 API。

> 配套约定：调用方在 `popupBuilder` 里可以放心订阅状态、让菜单随勾选重建
> —— 只要 `label` 不变，本地翻转和单选清理都能跨重建生效。
> 反过来，如果菜单只读一次快照且不重建，就要靠本补丁之前的对象级翻转，
> 那条路是坏的。

## 上游修复后的处理

等 prism_ui 发布兼容版本，把 `pubspec.yaml` 改回：

```yaml
prism_ui:
  git:
    url: https://github.com/chen08209/prism_ui.git
    ref: <兼容提交>
```

随后删除本目录。
