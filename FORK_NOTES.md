# Fork 说明（自建更新源）

本仓库为 [TNT-Likely/BeeCount](https://github.com/TNT-Likely/BeeCount) 的非官方个人修改版，遵循根目录 `LICENSE`（BeeCount 软件许可协议 v1.0）。

## 相对上游的更新源改动

应用内「检查更新」不再访问官方仓库，全部指向本仓库 `mohanli1/beecount-fork`：

| 文件 | 说明 |
| --- | --- |
| `lib/services/update/update_checker.dart` | `latestReleaseApiUrl` → `https://api.github.com/repos/mohanli1/beecount-fork/releases/latest` |
| `lib/services/update/update_dialogs.dart` | 「前往 GitHub」跳转本仓库 Releases |
| `lib/services/update/update_downloader.dart` | 下载 Referer 改本仓库 Releases |
| `lib/cloud/cloud_version_policy.dart` | `kAppReleasesUrl` 改本仓库 Releases |
| `lib/l10n/app_*.arb` + 生成文件 | `updateManualVisit` 文案里的地址改本仓库 Releases |

其余指向官方仓库的链接（关于页源码地址、GitHub 社区/Star/捐赠、反馈 Issue、分享文案）保持不动，属于原作者署名与社区功能。

## 发版规范（不遵守则 App 内检查更新不生效）

1. `pubspec.yaml` 的 `version` 必须递增版本名，如 `0.9.30+40`（更新检查只比较版本名，不比 versionCode）。
2. 构建单 ABI APK：
   - `BEECOUNT_APK_ABI=arm64-v8a flutter build apk --release --flavor prod --no-pub --target-platform android-arm64`（主包）
   - 可选 universal：`flutter build apk --release --flavor prod --no-pub`
   - 禁止 `--split-per-abi`（会给 versionCode 加 1000/2000 偏移）
3. Release 资产必须按如下命名（`update_checker.dart` 的 `_pickApkUrl` 按名字匹配）：
   - `beecount-<版本>.apk` —— arm64 主包，优先命中
   - `beecount-<版本>-universal.apk` —— 兜底
4. 打 tag（纯版本号，如 `0.9.30`），在 GitHub Releases 发布并上传上述资产，Release 正文即更新弹窗里的更新说明。
5. 签名必须沿用 `android/key.properties` 指向的 release keystore；`applicationId` 保持 `com.svjiu.beecount`，否则无法覆盖安装。

## 本地历史版本

`0.9.29+39` 及更早版本的更新源仍指向官方仓库；手机端需手动安装首个本仓库构建的 `0.9.30` 版本，此后更新才会走本仓库。
