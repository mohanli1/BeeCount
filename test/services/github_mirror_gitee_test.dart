import 'package:beecount/services/update/github_mirror_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('GitHubMirrorService Gitee 镜像', () {
    test('gitee 镜像把本仓库 Releases 下载地址改写到 gitee', () {
      final gitee = GitHubMirrorService.getMirrorById('gitee')!;
      const gh = 'https://github.com/mohanli1/beecount-fork/releases/download/'
          '0.9.31/beecount-0.9.31.apk';
      expect(
        GitHubMirrorService.convertToMirrorUrl(gh, gitee),
        'https://gitee.com/mohanli1/beecount-fork/releases/download/'
        '0.9.31/beecount-0.9.31.apk',
      );
    });

    test('gitee 镜像不碰非本仓库地址（本地测试服务器 / 官方仓库）', () {
      final gitee = GitHubMirrorService.getMirrorById('gitee')!;
      const local = 'http://127.0.0.1:8080/qa-synthetic-update';
      expect(GitHubMirrorService.convertToMirrorUrl(local, gitee), local);
      const upstream =
          'https://github.com/TNT-Likely/BeeCount/releases/download/v1/a.apk';
      expect(GitHubMirrorService.convertToMirrorUrl(upstream, gitee), upstream);
    });

    test('direct 不改写，前缀镜像仍按前缀拼接', () {
      const u = 'https://github.com/mohanli1/beecount-fork/releases/download/'
          '0.9.31/beecount-0.9.31.apk';
      final direct = GitHubMirrorService.getMirrorById('direct')!;
      expect(GitHubMirrorService.convertToMirrorUrl(u, direct), u);
      final ghproxy = GitHubMirrorService.getMirrorById('ghproxy')!;
      expect(
        GitHubMirrorService.convertToMirrorUrl(
            'https://github.com/a/b', ghproxy),
        'https://ghproxy.com/https://github.com/a/b',
      );
    });

    test('mirrors 列表包含 gitee 且 id 唯一', () {
      final ids = GitHubMirrorService.mirrors.map((m) => m.id).toList();
      expect(ids.contains('gitee'), isTrue);
      expect(ids.toSet().length, ids.length);
      expect(GitHubMirrorService.getMirrorById('gitee')!.testUrl,
          GitHubMirrorService.giteeMirrorRepoUrl);
    });
  });
}
