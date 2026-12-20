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
  <a href="#开始使用">使用教程</a>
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

## 下载与安装

需要 **macOS 14.0 或更高版本**和 **Apple Silicon Mac**。

1. 打开 [GitHub Releases](https://github.com/wangziheng2211222/relay-sentinel/releases/latest)，在页面下方的 **Assets** 里下载 `RelaySentinel-macOS-arm64.zip`。
2. 双击 ZIP 解压，把「中转站钱包保镖」拖进「应用程序」，再打开它。

> 如果 macOS 拦截了首次打开，确认你从上面的 Releases 下载后，前往「系统设置 → 隐私与安全性」，点击「仍要打开」。

## 开始使用

### 第一次添加站点

1. 点「添加中转站」，在「站点地址」里填你平时登录或充值的网站首页，例如 `https://example.com`。「显示名称」可以留空。
2. 等应用识别站点，点「保存并登录」。用你在这个站点已有的账号登录。
3. 登录后应用会自动同步。看到菜单栏里出现余额，就可以点开查看今日花了多少。

<table>
  <tr>
    <td width="60%" align="center" valign="middle">
      <img src="docs/screenshots/1.4/add.png" width="400" alt="添加中转站时填写站点地址，显示名称可以留空">
      <br><sub>填写平时登录的站点网址</sub>
    </td>
    <td width="40%" align="center" valign="middle">
      <img src="docs/screenshots/1.4/menu.png" width="268" alt="Mac 菜单栏弹窗中的余额、今日已用和今日均价">
      <br><sub>同步后从菜单栏看余额 · 演示数据</sub>
    </td>
  </tr>
</table>

### 日常从哪里看

- **想知道钱花在哪了**，点菜单栏里的「总览」看余额和近期花费，再去左侧「模型消费」看每个模型花了多少。
- **想知道同一个模型哪家更便宜**，打开「横向对比」，点右上角「添加中转站」登录第二个站点。选一个时间范围，在「同模型比价」里找你用过的模型。表里的均价按这段时间的实际扣费计算。
- **想在余额不足时收到提醒**，到「站点与设置」打开「余额预警」，填入你希望收到提醒的余额。
- **怀疑模型响应或计费有异常**，打开「模型验真」，选模型、确认 API Key，再点「开始验真」。它会发几次测试请求，可能产生费用。完成后，在报告的「探针明细」里看哪一项有异常。

同步失败时，可以在菜单栏弹窗点「重试」。如果看到「重新登录」，登录该站点后再同步。更多问题见[常见问题](docs/guide.md#常见问题)。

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

登录凭证保存在本机。[查看数据存放位置](docs/guide.md#数据与隐私)

## 从源码构建

在 Apple Silicon Mac 上安装 Xcode 或 Command Line Tools，然后运行以下命令。

```bash
git clone https://github.com/wangziheng2211222/relay-sentinel.git
cd relay-sentinel
bash scripts/build_app.sh
```

构建生成 `dist/中转站钱包保镖.app` 和分发 ZIP。项目使用 SwiftUI、Charts 和 WebKit，构建只依赖 Apple 工具链。[查看完整文档与版本记录](docs/guide.md)
