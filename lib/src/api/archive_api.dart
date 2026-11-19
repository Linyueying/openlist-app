import 'alist_client.dart';

/// 压缩包元信息：`/api/fs/archive/meta` 的返回。
///
/// 只取客户端用得到的字段：`raw_url` 是内层文件下载入口（`/ad` 或 `/ae`），
/// `sign` 是归档签名（加密包或开了 SignAll 时才有），`encrypted` 表示包本身是否加密。
class ArchiveMeta {
  const ArchiveMeta({
    required this.rawUrl,
    required this.sign,
    required this.encrypted,
    required this.comment,
  });

  factory ArchiveMeta.fromJson(Map<String, dynamic> json) => ArchiveMeta(
    rawUrl: '${json['raw_url'] ?? ''}',
    sign: '${json['sign'] ?? ''}',
    encrypted: json['encrypted'] as bool? ?? false,
    comment: '${json['comment'] ?? ''}',
  );

  final String rawUrl;
  final String sign;
  final bool encrypted;
  final String comment;
}

/// 压缩包内浏览：`/api/fs/archive/meta` 与 `/api/fs/archive/list`。
///
/// 两者都是 POST + JSON。`meta` 用来拿下载入口（raw_url+sign）与是否加密；
/// `list` 按 `inner_path` 分页列目录，返回结构与普通 `fs/list` 的 ObjResp 一致。
extension ArchiveApi on AlistClient {
  Future<ArchiveMeta> archiveMeta({
    required String path,
    String archivePass = '',
    bool refresh = false,
  }) async {
    final data = await request(
      'POST',
      '/api/fs/archive/meta',
      body: {
        'path': path,
        if (archivePass.isNotEmpty) 'archive_pass': archivePass,
        'refresh': refresh,
      },
    );
    return ArchiveMeta.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
    );
  }

  Future<PagedResult<FsFile>> archiveList({
    required String path,
    String innerPath = '/',
    String archivePass = '',
    int page = 1,
    int perPage = 0,
    bool refresh = false,
  }) async {
    final data = await request(
      'POST',
      '/api/fs/archive/list',
      body: {
        'path': path,
        'inner_path': innerPath,
        if (archivePass.isNotEmpty) 'archive_pass': archivePass,
        'page': page,
        'per_page': perPage,
        'refresh': refresh,
      },
    );
    return PagedResult.fromJson(
      data is Map ? data.cast<String, dynamic>() : <String, dynamic>{},
      (json) => FsFile.fromJson(json),
    );
  }
}
