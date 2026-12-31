> **非官方修改版（Fork）声明**
>
> 本仓库是 [TNT-Likely/BeeCount](https://github.com/TNT-Likely/BeeCount) 的个人修改版，非官方发布。
> 基于原版 v4.2.0（`0adafd9b`）迭代：增加报销单模块，修复同步/数据一致性问题与明文 API Key 上云问题。
> 应用内「检查更新」与 Release 下载指向本仓库；源代码遵循 [LICENSE](LICENSE)（BeeCount 软件许可协议 v1.0），
> 原始版权归 sunxiao（TNT-Likely）所有。官方仓库：https://github.com/TNT-Likely/BeeCount
>
> 下方项目介绍、功能介绍与截图沿用上游 README（文案与图片来自上游项目）；下载、更新与反馈均以本仓库为准：**修改版 APK 请到[本仓库 Releases](https://github.com/mohanli1/beecount-fork/releases/latest) 下载**；本修改版相对上游的改动见下方「本修改版相对上游的改动」一节。

# 蜜蜂记账(BeeCount) &nbsp; [English](README_EN.md)

<div align="center">

![GitHub stars](https://img.shields.io/github/stars/mohanli1/beecount-fork?style=social)
![License](https://img.shields.io/badge/license-Business%20Source%20License-orange.svg)
![Release](https://img.shields.io/github/v/release/mohanli1/beecount-fork?label=release&color=green)
![Downloads](https://img.shields.io/github/downloads/mohanli1/beecount-fork/total?color=blue)
![Last commit](https://img.shields.io/github/last-commit/mohanli1/beecount-fork)
![Flutter](https://img.shields.io/badge/Flutter-3.27%2B-02569B?logo=flutter)

**你的数据,你做主的开源记账应用**

支持 BeeCount Cloud 自建云端 / iCloud / Supabase / WebDAV / S3 五种同步方案

<br/>

<a href="https://github.com/mohanli1/beecount-fork/releases/latest">
  <img src="https://img.shields.io/badge/Download%20APK-Releases-2E8B57?style=for-the-badge&logo=android&logoColor=white" alt="Download modified APK" height="64"/>
</a>

<br/>
<br/>

[📦 APK](https://github.com/mohanli1/beecount-fork/releases/latest) · [🐛 Issues](https://github.com/mohanli1/beecount-fork/issues) · [📝 更新日志](https://github.com/mohanli1/beecount-fork/releases)

</div>

## 本修改版相对上游的改动

> 详细说明见 [FORK_NOTES.md](FORK_NOTES.md)。相对上游 v4.2.0（`0adafd9b`）的主要改动：

- **报销单模块**：交易可关联报销单（早期自用改动）
- **同步与数据修复**：修复同步 / 数据一致性问题；明文 API Key 不再上云
- **自托管更新源**：应用内「检查更新」、更新弹窗、下载 Referer、云同步版本提示全部指向本仓库；新增 Gitee 国内下载镜像（失败自动回落 GitHub 直连）
- **关于页**：标注「非官方修改版」；「问题反馈」指向本 fork 的 Issues
- **支付渠道（0.9.35 ~ 0.9.38）**：交易新增「付款渠道」维度（微信支付 / 支付宝 / 云闪付 / 美团支付 / 京东支付），与资金账户分离；AI 识别渠道与付款方式，本地无对应账户时保留渠道、账户留空待补选；统计页新增「支付渠道分布」；列表 / 详情显示付款链路
- **记账页（0.9.39）**：支付渠道 / 账户图标链，「已优惠」标签与优惠输入，标签 / 附件 / 币种合并横向滚动
- **AI 识别（0.9.40）**：自动识别优惠金额（保守方案：仅当原文明确出现「优惠 / 立减 / 补贴」金额），默认提示词模板瘦身（5203 → 2741 字），45 个统一账户图标，AI 卡片与保存回执保留优惠金额，日志页新增「复制最近一次记账」

---

## 💡 为什么选择蜜蜂记账

一款轻量、开源、隐私可控的**个人财务管理**和**支出追踪** App。

| 传统记账应用 | 蜜蜂记账 |
|---|---|
| ❌ 数据存第三方,无法审计 | ✅ **完全开源**,代码可审计 |
| ❌ 隐私可能被分析利用 | ✅ **离线优先** + 自建云端,开发者无法访问 |
| ❌ 服务商倒闭数据丢失 | ✅ **数据主权**,5 种同步方案任选 |
| ❌ 高级功能付费墙 | ✅ **完全免费**(包括 AI / OCR / 语音记账) |
| ❌ 广告 / 理财推荐 | ✅ **零广告 / 零追踪 / 零数据收集** |

> **平台支持**:🤖 Android 6.0+（本仓库 APK）

---

## 🌟 核心功能

<details>
<summary><b>🤖 AI 智能记账</b> — AI 对话 / OCR / 语音 / 截图自动识别</summary>

- **AI 小助手** — 自然语言对话记账,智能理解意图,基于智谱 GLM-4
- **OCR 拍照记账** — 双引擎(本地 TFLite + GLM 云端),识别支付宝/微信/云闪付截图
- **语音记账** — 按住说话,GLM 模型理解口语化表达("今天买菜花了 50 块")
- **截图自动记账** — Android 无障碍服务监听 / iOS 快捷指令双击背部触发

</details>

<details>
<summary><b>📝 基础记账</b> — 多账本 / 多账户 / 二级分类 / 预算 / 周期记账 / 标签 / 图表 / 导入导出</summary>

- **多账本** — 生活/工作/投资分开管理,每本独立币种
- **多账户** — 现金/银行卡/信用卡等独立账户,转账自动更新双方余额
- **二级分类** — 父子分类层级
- **预算管理** — 月度总预算 + 分类预算 + 超支提醒
- **周期记账** — 每日/每周/每月/每年自动记账,适合固定收支
- **标签系统** — 多标签 + 颜色标记,灵活筛选
- **图表分析** — 月度报表 / 分类排行 / 趋势分析 / 年度报告
- **数据导入导出** — CSV(支付宝/微信账单)+ YAML 配置导出

</details>

<details>
<summary><b>🎨 体验</b> — 暗黑模式 / 多语言 / 桌面小组件 / 主题装扮</summary>

- **暗黑模式** — 纯黑 + 主题色边框,OLED 友好
- **多语言** — 官方简中 / 繁中 / English,社区贡献韩语和俄语,本地化日期/数字格式
- **桌面小组件** — 8 类内容、14 种规格(收支速览/净资产/快速记账/预算/最近交易/仪表盘/消费节奏/记账连续蜂迹),暗黑/多语言/主题色全跟随,[全家福预览](#桌面小组件)
- **主题装扮** — 多主题色

</details>

---

## 📸 截图预览

v4 真实 App 界面与操作演示，使用独立模拟器和合成示例数据。这里维护一套通用素材，不按平台重复展示。

### 操作演示

手动记账、图片识别与 AI 对话，选择顺手的记录方式。以下为真实 App 操作录屏，图片识别与 AI 对话调用实际模型。

<div align="center">
  <img src="demo/videos/v4/zh/light/01-add-transaction.gif" alt="随手记一笔" width="200" />
  <img src="demo/videos/v4/zh/light/03-ai-photo-recognition.gif" alt="图片识别记账" width="200" />
  <img src="demo/videos/v4/zh/light/02-ai-chat.gif" alt="和 AI 聊聊账本" width="200" />
</div>

<details>
<summary>更多操作与暗黑模式</summary>

<div align="center">
  <img src="demo/videos/v4/zh/light/04-data-analysis.gif" alt="看懂收支变化" width="200" />
  <img src="demo/videos/v4/zh/light/05-copy-transaction.gif" alt="复制交易" width="200" />
  <img src="demo/videos/v4/zh/light/06-import-ledger.gif" alt="导入账单" width="200" />
</div>

<div align="center">
  <img src="demo/videos/v4/zh/dark/01-add-transaction.gif" alt="随手记一笔" width="200" />
  <img src="demo/videos/v4/zh/dark/03-ai-photo-recognition.gif" alt="图片识别记账" width="200" />
  <img src="demo/videos/v4/zh/dark/02-ai-chat.gif" alt="和 AI 聊聊账本" width="200" />
</div>

<div align="center">
  <img src="demo/videos/v4/zh/dark/04-data-analysis.gif" alt="看懂收支变化" width="200" />
  <img src="demo/videos/v4/zh/dark/05-copy-transaction.gif" alt="复制交易" width="200" />
  <img src="demo/videos/v4/zh/dark/06-import-ledger.gif" alt="导入账单" width="200" />
</div>


**iOS 快捷指令**：手动运行快捷指令，截屏后在后台识别并入账。

<div align="center">
  <img src="demo/videos/v4/zh/light/07-ios-shortcut.gif" alt="iOS 快捷指令自动记账，手动触发演示" width="240" />
</div>

</details>

### 界面预览

收支、记账、洞察、预算、资产与多账本，串起日常记账的完整路径。

<div align="center">
  <img src="preview/v4/zh/light/01-home.png" alt="明细" width="200" />
  <img src="preview/v4/zh/light/05-transaction.png" alt="记一笔" width="200" />
  <img src="preview/v4/zh/light/02-analytics.png" alt="洞察" width="200" />
</div>

<div align="center">
  <img src="preview/v4/zh/light/06-budgets.png" alt="预算" width="200" />
  <img src="preview/v4/zh/light/03-accounts.png" alt="资产" width="200" />
  <img src="preview/v4/zh/light/04-ledgers.png" alt="多账本" width="200" />
</div>

<details>
<summary>更多页面与暗黑模式</summary>

<div align="center">
  <img src="preview/v4/zh/light/08-tags.png" alt="彩色标签" width="200" />
  <img src="preview/v4/zh/light/10-categories.png" alt="分类管理" width="200" />
  <img src="preview/v4/zh/light/11-personalization.png" alt="主题配色" width="200" />
</div>

<div align="center">
  <img src="preview/v4/zh/light/12-search.png" alt="搜索" width="200" />
  <img src="preview/v4/zh/light/09-cloud.png" alt="云服务" width="200" />
  <img src="preview/v4/zh/light/07-mine.png" alt="我的" width="200" />
</div>

<div align="center">
  <img src="preview/v4/zh/dark/01-home.png" alt="明细" width="200" />
  <img src="preview/v4/zh/dark/05-transaction.png" alt="记一笔" width="200" />
  <img src="preview/v4/zh/dark/02-analytics.png" alt="洞察" width="200" />
</div>

<div align="center">
  <img src="preview/v4/zh/dark/06-budgets.png" alt="预算" width="200" />
  <img src="preview/v4/zh/dark/03-accounts.png" alt="资产" width="200" />
  <img src="preview/v4/zh/dark/04-ledgers.png" alt="多账本" width="200" />
</div>

</details>

### 桌面小组件

8 类内容、14 种规格,不打开 App 也能看账、一点直达记账:

<details>
<summary>查看桌面小组件全家福(8 类、14 规格)</summary>

<div align="center">
  <img src="demo/widgets/widgets-showcase-zh.png" alt="桌面小组件全家福:收支速览 / 净资产 / 快速记账 / 预算进度 / 最近交易 / 综合仪表盘 / 消费节奏 / 记账连续蜂迹" width="820" />
</div>

</details>

---

## ☁️ 云同步方案

蜜蜂记账提供 5 种同步方案,所有方案数据完全由你掌控,**详细配置教程见 [docs/cloud-setup.md](docs/cloud-setup.md)**。

| 方案 | 适用场景 | 特点 |
|---|---|---|
| **BeeCount Cloud** | 多端实时协同 + 自托管 + 多人共账 | Docker 一键、秒同步、自带 Web 端、多用户、**共享账本** |
| **iCloud** | iOS 单平台用户 | 零配置、原生集成 |
| **Supabase** | 无 NAS 的跨平台用户 | 免费额度充足、配置简单 |
| **WebDAV** | NAS 用户 | 数据本地化、群晖/绿联云/Nextcloud |
| **S3 协议** | 灵活云存储 | Cloudflare R2 / AWS S3 / MinIO,免费额度大 |

> 🔐 **为什么自建?** 隐私第一、成本可控、数据安全、开源可审计。所有同步代码开源。

---

## 🛠️ 开发指南

<details>
<summary>技术栈 + 快速开始</summary>

### 技术栈

- **Flutter 3.27+** · 跨平台 UI 框架
- **Riverpod** · 状态管理
- **Drift (SQLite)** · 本地数据库 ORM
- **Supabase / 自建 BeeCount Cloud / WebDAV / S3** · 云端同步多方案

### 快速开始

```bash
# 安装依赖
flutter pub get

# 代码生成
dart run build_runner build --delete-conflicting-outputs

# 运行应用
flutter run --flavor dev

# 构建发布
flutter build apk --flavor prod --release
```

更多开发规范见 [docs/contributing/CONTRIBUTING_ZH.md](docs/contributing/CONTRIBUTING_ZH.md)。

</details>

---

## 🤝 参与贡献

<details>
<summary>欢迎提交问题反馈与改进建议</summary>

- 🐛 **问题反馈**：发现 Bug？请先搜索已有 [Issues](https://github.com/mohanli1/beecount-fork/issues)，再[提交问题](https://github.com/mohanli1/beecount-fork/issues/new)，尽量附上版本、设备信息和复现步骤。
- 💡 **功能建议**：欢迎在 [Issues](https://github.com/mohanli1/beecount-fork/issues) 中交流使用场景与想法。
- 💻 **代码贡献**：Fork [本仓库](https://github.com/mohanli1/beecount-fork)，创建 `feature/*` 或 `fix/*` 分支，完成修改与测试后提交 Pull Request。

**提交 PR 前请留意：**
- 一个 PR 尽量聚焦一个问题或一项改进，并说明修改动机与影响范围。
- 根据改动补充测试；涉及界面变化时，尽量附上截图或录屏。
- 不要提交真实账单、个人财务数据、密钥、令牌或其他隐私信息。
- 提交信息与 PR 标题遵循约定式提交规范，使用中文描述。

**快速开始**：Fork → 创建 `feature/*` 或 `fix/*` 分支 → 开发与测试 → 提交 → 创建 PR。

详细流程、开发环境、代码规范和 PR 模板请查看[贡献指南](docs/contributing/CONTRIBUTING_ZH.md)。

> 上游项目（[TNT-Likely/BeeCount](https://github.com/TNT-Likely/BeeCount)）的功能建议与问题请提交至上游仓库；本仓库只维护修改版相关改动。

</details>

## 💬 常见问题

<details>
<summary>查看常见问题解答</summary>

**Q: 不配置云服务能正常使用吗?**
A: 完全可以!应用默认本地存储,所有功能都能正常使用。可随时导出 CSV 备份。

**Q: 应该选哪个云方案?**
A:
- iOS 单设备 → **iCloud**(零配置)
- 跨平台 + 多端实时协同 → **BeeCount Cloud**(自托管,推荐)
- 跨平台无 NAS → **Supabase / S3**
- 有 NAS → **WebDAV**

**Q: 如何确保数据安全?**
A: 使用自己的服务器 / Storage / Bucket,WebDAV 和 S3 建议 HTTPS 加密传输。BeeCount Cloud 备份默认 AES-256 加密。

更多详情见 [docs/cloud-setup.md](docs/cloud-setup.md) 或 [Issues](https://github.com/mohanli1/beecount-fork/issues)。

</details>

---

## 📄 开源协议

本项目采用 **商业源代码许可证(Business Source License,BSL)**。

| 用途 | 许可 |
|---|---|
| ✅ **个人使用 / 学习研究 / 开源贡献** | 完全免费 |
| ❌ **商业使用** | 需要付费授权 |

<details>
<summary>什么算商业使用</summary>

- 将本软件作为商业产品或服务提供给客户
- 在盈利性组织中使用本软件
- 基于本软件开发商业产品
- 提供基于本软件的付费云服务

商业授权价格与购买流程见 [COMMERCIAL_LICENSE.md](COMMERCIAL_LICENSE.md)，或邮件联系 **sunxiaoyes@outlook.com**。详见 [LICENSE](LICENSE)。

</details>

---

## 🙏 致谢

感谢 [TNT-Likely/BeeCount](https://github.com/TNT-Likely/BeeCount) 原作者 sunxiao 及所有为上游项目贡献代码、提出建议和反馈问题的朋友们。

本仓库是个人非官方修改版，问题与建议欢迎在[本仓库 Issues](https://github.com/mohanli1/beecount-fork/issues) 中提出。

**蜜蜂记账 🐝 — 让记账变得简单而安全**
