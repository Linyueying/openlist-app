import 'dart:convert';

import 'generated/gbk_table.dart';

/// 一条字幕：起止时间 + 纯文本。
class SubtitleCue {
  const SubtitleCue({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;
}

/// 一份字幕轨（SRT / WebVTT / ASS / SSA）。
///
/// 为什么自己解析：`video_player` 的 `closedCaptionFile` 只支持
/// Android 上少数内嵌字幕格式，外挂 `.srt` 根本进不去播放器。
/// 这里把字幕读成纯数据，播放时按当前时间取一条，用 Text 覆盖在画面上，
/// 既跨平台又能自由调字号 / 延迟。
class SubtitleTrack {
  const SubtitleTrack({required this.name, required this.cues});

  final String name;
  final List<SubtitleCue> cues;

  bool get isEmpty => cues.isEmpty;

  /// 取 [position] 对应的字幕文本，支持两级校准：
  ///
  /// - [offset]：整体平移（正数=字幕提前）。只能修「从头就差固定几秒」。
  /// - [scale]：时间轴缩放（字幕时间戳乘以该系数）。修「越往后差得越多」的
  ///   帧率错位——这是最经典的场景：源片 23.976fps、字幕按 25fps 排，
  ///   10 分钟后就差出十几秒，光靠 [offset] 永远对不齐。
  ///
  /// 这套模型与 mpv 的 `--sub-delay` / `--sub-speed` 一致：mpv 的
  /// `--sub-speed=25/23.976` 就是把「按 23.976 排的帧字幕放到 25fps 视频」上。
  /// 这里用等价写法：把当前位置换算回字幕原始时间轴再二分查找。
  ///
  /// 用二分查找：一集字幕动辄上千条，每帧线性扫会明显掉帧。
  String textAt(
    Duration position, {
    Duration offset = Duration.zero,
    double scale = 1.0,
  }) {
    if (cues.isEmpty) {
      return '';
    }
    final shifted = position + offset;
    // scale 合法范围与 mpv 的 sub-speed 一致（0.1–10）；越界直接忽略，防止除零。
    final safeScale = (scale.isFinite && scale >= 0.1 && scale <= 10.0)
        ? scale
        : 1.0;
    final target = safeScale == 1.0
        ? shifted
        : Duration(
            microseconds: (shifted.inMicroseconds / safeScale).round(),
          );
    var low = 0;
    var high = cues.length - 1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      final cue = cues[mid];
      if (target < cue.start) {
        high = mid - 1;
      } else if (target > cue.end) {
        low = mid + 1;
      } else {
        return cue.text;
      }
    }
    return '';
  }

  /// 解析 SRT / VTT / ASS / SSA 文本。
  ///
  /// 先看有没有 `[Script Info]` 头判断是不是 ASS：两者的时间轴写法、
  /// 文本字段完全不同，靠逐块试解析容易把 ASS 误判成空轨。
  static SubtitleTrack parse(String raw, {String name = '字幕'}) {
    final text = raw
        .replaceFirst('\uFEFF', '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    final cues = text.contains('[Script Info]') || text.contains('[Events]')
        ? _parseAss(text)
        : _parseSrtVtt(text);
    cues.sort((a, b) => a.start.compareTo(b.start));
    return SubtitleTrack(name: name, cues: cues);
  }

  static List<SubtitleCue> _parseSrtVtt(String text) {
    final blocks = text.split(RegExp(r'\n{2,}'));
    final cues = <SubtitleCue>[];
    for (final block in blocks) {
      final lines = block
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty)
          .toList();
      if (lines.isEmpty) {
        continue;
      }
      // 第一条可能是序号（SRT）或 WEBVTT 头，跳过不含时间轴的行
      var timingIndex = -1;
      for (var i = 0; i < lines.length && i < 2; i++) {
        if (lines[i].contains('-->')) {
          timingIndex = i;
          break;
        }
      }
      if (timingIndex < 0) {
        continue;
      }
      final timing = _parseTiming(lines[timingIndex]);
      if (timing == null) {
        continue;
      }
      final body = lines.sublist(timingIndex + 1).join('\n');
      final plain = _stripTags(body).trim();
      if (plain.isEmpty) {
        continue;
      }
      cues.add(SubtitleCue(start: timing.$1, end: timing.$2, text: plain));
    }
    return cues;
  }

  /// ASS / SSA：`Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,文本`。
  ///
  /// 用 `Format:` 行给出的字段顺序定位起止时间与文本，不按固定下标——
  /// 不同字幕组导出的字段数量经常不一样，个别还会多塞两列。
  static List<SubtitleCue> _parseAss(String text) {
    final cues = <SubtitleCue>[];
    var startIndex = 1;
    var endIndex = 2;
    var textIndex = 9;
    var inEvents = false;
    for (final rawLine in text.split('\n')) {
      final line = rawLine.trim();
      if (line.startsWith('[')) {
        inEvents = line.toLowerCase().startsWith('[events]');
        continue;
      }
      if (!inEvents) {
        continue;
      }
      if (line.toLowerCase().startsWith('format:')) {
        final fields = line
            .substring(line.indexOf(':') + 1)
            .split(',')
            .map((field) => field.trim().toLowerCase())
            .toList();
        final s = fields.indexOf('start');
        final e = fields.indexOf('end');
        final t = fields.indexOf('text');
        if (s >= 0 && e >= 0 && t >= 0) {
          startIndex = s;
          endIndex = e;
          textIndex = t;
        }
        continue;
      }
      if (!line.toLowerCase().startsWith('dialogue:')) {
        continue;
      }
      // Text 字段本身可能含逗号，split 时限制次数，把尾巴整段留给文本
      final body = line.substring(line.indexOf(':') + 1).trim();
      final parts = body.split(',');
      if (parts.length <= startIndex || parts.length <= endIndex) {
        continue;
      }
      final start = _parseAssTime(parts[startIndex]);
      final end = _parseAssTime(parts[endIndex]);
      if (start == null || end == null) {
        continue;
      }
      final tail = parts.length > textIndex
          ? parts.sublist(textIndex).join(',')
          : (parts.length > 2 ? parts.last : '');
      final plain = _stripTags(tail).trim();
      if (plain.isEmpty) {
        continue;
      }
      cues.add(SubtitleCue(start: start, end: end, text: plain));
    }
    return cues;
  }

  /// `0:00:01.00` / `0:00:01.5`（小时位可以只有一份，厘秒两位）。
  static Duration? _parseAssTime(String value) {
    final match = RegExp(
      r'^\s*(\d+):(\d{1,2}):(\d{1,2})(?:[.,](\d{1,3}))?\s*$',
    ).firstMatch(value);
    if (match == null) {
      return null;
    }
    return Duration(
      hours: int.parse(match.group(1)!),
      minutes: int.parse(match.group(2)!),
      seconds: int.parse(match.group(3)!),
      milliseconds: int.parse((match.group(4) ?? '0').padRight(3, '0')),
    );
  }

  /// 从字节解析，自动识别 BOM、UTF-16 与西文编码（GBK / GB18030）。
  ///
  /// 国内字幕组的老资源大量是 GBK 编码，直接按 UTF-8 宽容解码会得到
  /// 满屏「?」——这里先严格试 UTF-8，失败再按 GB18030 解一次。
  static SubtitleTrack parseBytes(List<int> bytes, {String name = '字幕'}) {
    return parse(decodeBytes(bytes), name: name);
  }

  /// 把字幕字节解成字符串，规则与 [parseBytes] 一致。
  static String decodeBytes(List<int> bytes) {
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      return String.fromCharCodes(
        _decodeUtf16(bytes.sublist(2), littleEndian: true),
      );
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      return String.fromCharCodes(
        _decodeUtf16(bytes.sublist(2), littleEndian: false),
      );
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      // 不是合法 UTF-8：按中文环境最常见的 GB18030 再解一次，
      // 最坏情况是少量乱码，比整篇问号可读。
      return _gbkDecode(bytes);
    }
  }

  /// GBK 双字节解码。
  ///
  /// 表按「连续段」压缩（见 `generated/gbk_table.dart`），查找靠二分定位段：
  /// 段首键 = (首字节-0x81, 尾字节-0x40)，段内码位线性递增。
  static String _gbkDecode(List<int> bytes) {
    final buffer = StringBuffer();
    var i = 0;
    while (i < bytes.length) {
      final lead = bytes[i];
      if (lead < 0x80) {
        buffer.writeCharCode(lead);
        i++;
        continue;
      }
      if (i + 1 >= bytes.length) {
        break;
      }
      final code = _gbkChar(lead, bytes[i + 1]);
      buffer.write(code ?? '\uFFFD');
      i += 2;
    }
    return buffer.toString();
  }

  static String? _gbkChar(int leadByte, int trailByte) {
    final lead = leadByte - 0x81;
    final trail = trailByte - 0x40;
    var low = 0;
    var high = gbkRows.length ~/ 4 - 1;
    var found = -1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      final rowLead = gbkRows[mid * 4];
      final rowTrail = gbkRows[mid * 4 + 1];
      if (rowLead < lead || (rowLead == lead && rowTrail <= trail)) {
        found = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    if (found < 0) {
      return null;
    }
    final base = found * 4;
    if (gbkRows[base] != lead) {
      return null;
    }
    final start = gbkRows[base + 1];
    if (trail < start || trail >= start + gbkRows[base + 3]) {
      return null;
    }
    return String.fromCharCode(gbkRows[base + 2] + (trail - start));
  }

  static List<int> _decodeUtf16(List<int> bytes, {required bool littleEndian}) {
    final units = <int>[];
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      units.add(
        littleEndian
            ? bytes[i] | (bytes[i + 1] << 8)
            : (bytes[i] << 8) | bytes[i + 1],
      );
    }
    return units;
  }

  static (Duration, Duration)? _parseTiming(String line) {
    // 00:00:01,000 --> 00:00:04,000  （VTT 用 . 分隔毫秒，可能带位置参数）
    final match = RegExp(
      r'(\d{1,2}):(\d{2}):(\d{2})[.,](\d{1,3})\s*-->\s*'
      r'(\d{1,2}):(\d{2}):(\d{2})[.,](\d{1,3})',
    ).firstMatch(line);
    if (match == null) {
      return null;
    }
    Duration at(int h, int m, int s, int ms) =>
        Duration(hours: h, minutes: m, seconds: s, milliseconds: ms);
    final start = at(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.parse(match.group(4)!.padRight(3, '0')),
    );
    final end = at(
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
      int.parse(match.group(7)!),
      int.parse(match.group(8)!.padRight(3, '0')),
    );
    return (start, end);
  }

  /// 去掉 `<i>`、`{\an8}`、`{\pos(..)}` 之类的样式标记。
  static String _stripTags(String text) {
    var value = text;
    value = value.replaceAll(RegExp(r'<[^>]*>'), '');
    value = value.replaceAll(RegExp(r'\{[^}]*\}'), '');
    // SRT 的 \N 与 ASS 的 \N 都是硬换行（转义来源可能叠成多个反斜杠）
    value = value.replaceAll(RegExp(r'\\+[Nn]'), '\n');
    return value.trim();
  }
}
