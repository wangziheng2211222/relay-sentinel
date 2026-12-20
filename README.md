<p align="center">
  <img src="Resources/BrandMark.png" width="112" height="112" alt="中转站钱包保镖图标">
</p>

<h1 align="center">中转站钱包保镖</h1>

<p align="center">
  <b>菜单栏看余额，跨站比较 API 实际成本。</b><br>
  RelaySentinel 是一款原生 macOS 工具，帮你追踪 AI API 中转站的余额、用量和充值，<br>
  比较同一模型在不同站点的实际花费，并检查模型响应和 Token 计量是否异常。
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-126158?style=flat-square" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-126158?style=flat-square" alt="Apple Silicon arm64">
  <img src="https://img.shields.io/badge/SwiftUI-macOS%20原生-126158?style=flat-square" alt="SwiftUI">
</p>

<p align="center">
  <a href="https://github.com/wangziheng2211222/relay-sentinel/releases/latest"><b>下载 macOS 版</b></a>
  &nbsp;·&nbsp;
  <a href="#从源码构建">从源码构建</a>
  &nbsp;·&nbsp;
  <a href="https://github.com/wangziheng2211222/relay-sentinel/issues">反馈问题</a>
</p>

<p align="center">
  <img src="docs/screenshots/1.4/overview.png" alt="总览页面展示当前站点余额、今日每百万 Token 均价和 14 天用量趋势">
  <br>
  <sub>总览页面 · 演示数据</sub>
</p>

## 功能

<table>
  <tr>
    <td width="50%" valign="top">
      <b>菜单栏监控余额</b><br>
      在菜单栏常驻显示一个或多个站点的余额，随时查看今日用量和预计可用天数。余额低于设定阈值时，收到 macOS 通知。
    </td>
    <td width="50%" valign="top">
      <b>跨站比较实际花费</b><br>
      按每百万 Token 的实际成本比较各站，在同模型表格里查看均价、缓存读取占比和用量。可按已完成的人民币充值记录折算成本。
    </td>
  </tr>
  <tr>
    <td valign="top">
      <b>查看用量与充值</b><br>
      按模型查看请求次数、Token 和扣费，核对输入、输出与缓存单价。在总览汇总各站累计消费和实付充值。
    </td>
    <td valign="top">
      <b>检查模型响应与计量</b><br>
      对 OpenAI 兼容接口运行快速或标准验真，查看响应字段、Token 计量和流式行为的异常线索，报告保存在本机。
    </td>
  </tr>
</table>

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/1.4/compare.png" alt="横向对比页面展示各站和相同模型的每百万 Token 成本">
      <br><sub>跨站比价 · 演示数据</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/1.4/verify.png" alt="模型验真页面可选择 API 地址、模型、Key 和检测套件">
      <br><sub>模型验真 · 演示数据</sub>
    </td>
  </tr>
</table>

## 支持的站点

内置 **Sub2API、New API、Veloera、One API、One Hub 和 Done Hub** 的适配器。添加站点时，应用会识别面板类型和可用接口。余额、模型价格和充值记录的覆盖范围取决于站点提供的接口。

自研面板可以导入 `.relayadapter.json` 自定义适配文件。应用里可复制用于生成适配文件的 Codex 提示词。[查看适配说明](docs/guide.md#3-扩展新架构)

## 下载与安装

需要 **macOS 14.0 或更高版本**和 **Apple Silicon Mac**。

1. 从 [GitHub Releases](https://github.com/wangziheng2211222/relay-sentinel/releases/latest) 下载 `RelaySentinel-macOS-arm64.zip`，解压后把「中转站钱包保镖」拖入「应用程序」。
2. 打开应用，点击「添加中转站」，输入你正在使用的站点网址并登录。
3. 等待首次同步。点击菜单栏图标看余额，或打开主窗口查看总览、模型消费和横向对比。

> 安装包使用 ad-hoc 签名。首次打开如被 macOS 拦截，确认安装包来自本仓库的 Releases 后，前往「系统设置 → 隐私与安全性」，点击「仍要打开」。

凭证保存在本机应用数据目录的受用户权限保护文件中。模型验真会向你选定的 API 地址发送少量请求，按站点规则计费。报告用于排查异常线索。[查看使用说明与数据存放位置](docs/guide.md#数据与隐私)

## 从源码构建

在 Apple Silicon Mac 上安装 Xcode 或 Command Line Tools，然后运行以下命令。

```bash
git clone https://github.com/wangziheng2211222/relay-sentinel.git
cd relay-sentinel
bash scripts/build_app.sh
```

构建生成 `dist/中转站钱包保镖.app` 和分发 ZIP。项目使用 SwiftUI、Charts 和 WebKit，构建只依赖 Apple 工具链。[查看完整文档与版本记录](docs/guide.md)
