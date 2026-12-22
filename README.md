# NotifAI-USTC

中国科学技术大学校园通知聚合前端。应用使用 Vue 3、TypeScript 和 Vuetify，提供通知浏览、AI 摘要、截止日期、订阅过滤、收藏夹和通知日历。

当前仓库只包含前端。通知 API、内容抓取、AI 处理、反馈接收和后台推送服务需要独立部署。

## 已实现能力

- 通知流、分页、刷新、服务端关键词、来源、AI 分类与日期筛选
- 首页长列表按行虚拟滚动，只渲染视口附近的通知卡片；可用 `VITE_VIRTUAL_FEED=false` 关闭
- 通知卡片和详情页展示 AI 主题分类及已分析的内容类型；高级搜索支持临时单选内容类型，默认显示全部（含未分析的通知）
- 高级搜索主题分类选项由 `GET /categories` 动态提供；内容类型与主题分类独立，不作为持久化偏好
- 首次浏览无需关闭弹窗，可直接搜索和阅读。首页可按本科生、研究生或新生设置关注范围，之后再按需选学院和屏蔽词
- 通知详情、经过净化的原文、官网原文入口和附件链接复制
- 部门订阅、关键词屏蔽、已读、收藏、置顶和收藏夹
- 分类订阅：入门引导按身份自动设置，也可在“订阅与屏蔽”中调整关注类别
- 独立"我的收藏"页：与首页一致的卡片网格，桌面同排卡片等高、操作区底部对齐，移动端单列自然高度；支持按收藏夹筛选
- 登录后可在个人中心开启个性化通知推荐，在首页推荐区反馈「感兴趣」或「不感兴趣」
- 截止日期倒计时、月历/周历视图与 ICS 日历导出
- 自研月/周网格日历（不依赖已弃用的 VCalendar 组件）
- 分享弹窗支持系统分享、复制链接/内容/文本与二维码扫码分享
- 桌面顶部导航可直接进入校园发现和切换明暗外观；手机保留底部五项导航，首页「发现」可查活动。个人中心支持跟随系统主题
- 无需账号即可浏览；游客偏好保存在浏览器 LocalStorage，支持导入已有 JSON 备份
- 可选 NotifAI 账号：由维护者发放，Web 登录后可跨设备同步订阅、屏蔽词、收藏及收藏夹、置顶和标签
- 浏览通知时记录已读状态
- 前台提醒按动作和北京时间核对。报名和开场互不影响；改期保留自定提醒、备注和材料，取消后停止相关提醒
- 明确的加载、空数据、配置错误和网络重试状态
- 首页通知支持 IndexedDB 长效缓存：先展示缓存，再后台同步最新数据，网络失败时保留缓存并提示更新时间
- 从详情、发现、待办或订阅设置返回首页可恢复筛选和浏览位置；刷新页面后重新加载

前台提醒只在页面打开时检查。可选的 Web Push 需服务端配置、HTTPS、浏览器支持及用户主动授权；未配置、离线或系统拦截时不保证送达。账号设置可管理设备和撤销授权。

首页先看个人事项和已核验的近期截止。讲座、文体和社团预告移到「发现」，仍能在「全部」和搜索中查看。星标只影响排序，不改变关注范围。搜索框可输入「周五下午三点后东区的人工智能讲座」；在「发现」中逐个移除条件，区分符合条件、待核对和同义词扩展。保存时可选固定日期或每周重复。来源状态显示最近成功和预计更新周期。

详情可按角色核对每个动作及其原句，分别加入报名待办和活动开场。推断日期只供个人确认，未注明时刻不补成 23:59。日历按开场、截止、个人安排、发布记录分层。一次性 ICS 文件不会自动更新；单场订阅改期沿用同一标识。私人订阅撤销后还应在日历客户端移除旧副本。

个人待办、清单、备注和自定提醒只存在本设备。校园偏好同步需登录并单独启用；仅同步身份偏好、来源星标和主动保存的搜索。公开分享前请核对关键词，不要填写个人信息。

## 技术栈

| 层   | 技术                               |
| ---- | ---------------------------------- |
| 框架 | Vue 3 `<script setup>`             |
| 语言 | TypeScript 6 strict                |
| UI   | Vuetify 4 + Material Design 3      |
| 构建 | Vite 8                             |
| 路由 | Vue Router 4 Hash 模式             |
| 状态 | Pinia + LocalStorage               |
| 网络 | Axios + 运行时响应校验             |
| 测试 | Vitest、Vue Test Utils、Playwright |

Vuetify 配置启用 `md3` blueprint 和 MDI SVG 图标。
`public/layers.css` 在页面头部先于构建样式加载：全局 reset 位于 `notifai-base`，业务样式位于 `notifai-components`，Vuetify 的颜色、间距与字体工具类继续优先生效。
在首页按 `Ctrl+K` 或 `⌘K` 回到搜索框，也可以点搜索框下的示例查找校园活动。近期截止按日期排列，不自动轮播。点击卡片标题查看详情，星标用于关注来源排序，书签用于收藏通知，铃铛用于手动加入待办。多阶段通知优先显示下一项截止，展开后可逐项加入待办。

宽屏可并排核对 AI 摘要、办理事项和通知原文，窄屏依次阅读。详情页侧栏提供待办与问题反馈入口，手机上位于底部。

首页可以收起横幅、切换紧凑列表，选择仅保存在当前浏览器。搜索建议支持上下键、Enter、Esc 和逐条删除。搜索「我收藏过但还没有办理的通知」进入本机收藏与待办联合查询；没有本机记录不表示还没在学校系统办理。置顶、分享可从卡片「更多通知操作」打开。

「每日简报」只统计已加载的关注通知及当前本机待办，不代表全站总量。本周按北京日历的周一至周日排列；同一任务的多个时间在同一天合并展示，取消或待核对的时间不算已确认安排。材料可核对原文后选入个人清单。换设备或清除站点数据前，请注意本机待办不会自动跟随账号迁移。

个人中心可查看安装、更新、隐私与提醒说明。首次联网成功缓存生产版本后可断网打开应用；从未缓存的正文、实时搜索、账号和服务器推送仍需要联网。收到更新提示后先保存编辑再刷新。部署时不要将未知的静态资源地址重写成页面 HTML。

视觉回归：在 Linux、Noto Sans CJK SC、项目锁定的 Chromium 下，使用 `/api` 构建 `dist-e2e`，再执行 `NOTIFAI_VISUAL=1 PLAYWRIGHT_PREVIEW=true pnpm exec playwright test --project=md3 -g 'visual dashboard'`。首次生成或经人工确认接受设计变更时才加 `--update-snapshots`。生产离线检查：`pnpm exec playwright test --config tests/pwa/playwright.config.ts`。

## 快速开始

使用 Node.js 22 和 Corepack（启用后自动使用 `package.json` 中固定的 pnpm 版本）。

```bash
corepack enable
pnpm install --frozen-lockfile
cp .env.example .env.local
pnpm run dev
```

前端默认运行在 `http://localhost:5173`。

连接真实后端：

```dotenv
VITE_API_BASE_URL=http://localhost:3000/api
VITE_USE_MOCK=false
```

`VITE_SCHEDULE_DATES`、`VITE_SCHEDULE_EVENTS`、`VITE_SCHEDULE_SEARCH`、`VITE_SCHEDULE_CALENDAR` 分别控制动作核验界面、活动流、语句解析、日历图层。默认启用，设置为 `false` 后重新构建可独立回退。服务端对错误日期的拦截不随界面回退。验证新功能时请连接配套 API。

仅在本地使用模拟数据：

```dotenv
VITE_USE_MOCK=true
```

模拟数据必须显式启用，并且生产构建拒绝模拟模式。`VITE_API_BASE_URL` 只接受不含凭据、查询参数或 URL 片段的 HTTP(S) 地址或根相对路径。不要把密钥、学号或服务端凭据放进任何 `VITE_*` 变量，它们会进入浏览器产物。

## 质量检查

```bash
pnpm run lint
pnpm run type-check
pnpm run test
pnpm run test:e2e
pnpm run test:e2e:md3
pnpm run test:e2e:preview
pnpm run build
pnpm run check
```

`pnpm run lint` 和 `pnpm run format:check` 是只读检查；使用 `lint:fix` 或 `format` 才会修改文件。完整质量检查可通过 `pnpm run check` 一次执行（lint、类型检查、单测与构建），端到端测试使用 `pnpm run test:e2e`。

`test:e2e:md3` 和 `test:e2e:preview` 使用相同的浏览器 API 响应夹具，分别验证开发服务器和生产构建。覆盖六种屏幕宽度、深浅主题、横幅高度、弹窗和无障碍；生产预览构建使用 `/api` 基地址，不启用应用内模拟数据。

## 部署

每次 push 到 `main` 分支后，`.github/workflows/deploy-gh-pages.yml` 会自动执行 `pnpm run build` 并把 `dist/` 产物推送到当前仓库的 `gh-pages` 分支。生产构建必须配置 `VITE_API_BASE_URL`：workflow 会读取仓库变量 `API_BASE_URL`。

在 GitHub 仓库的 Settings → Pages 中选择从 `gh-pages` 分支部署即可启用站点。

### Android App Links

安装兼容版本并允许「打开支持的链接」后，从其他应用点击 `https://notifai.top/` 可打开 NotifAI；`https://notifai.top/#/detail/<通知 ID>` 打开对应通知。未安装 App 时照常访问网站。浏览器地址栏直接输入或站内点击是否跳转由浏览器决定。

发布时，在 GitHub 仓库变量 `ANDROID_APP_LINK_SHA256` 填入实际安装包的**签名证书 SHA-256 指纹**（冒号分隔的 32 字节；多个指纹以逗号分隔）。使用 Google Play App Signing 时取应用签名证书，不是上传证书；自行分发时可用 `apksigner verify --print-certs <APK>` 查看。不要把调试证书加入正式网站。构建将生成 `dist/.well-known/assetlinks.json`；部署后确认 `https://notifai.top/.well-known/assetlinks.json` 直接返回 `200 application/json`，不经重定向。可在 Android 12+ 运行 `adb shell pm get-app-links cc.enthusjast.notifai` 查看域名验证状态。

账号 API 通过 `/index.html#/user` 回跳，避免 Android App Link 截走 Web 统一身份认证。网页加载后自动将地址替换为 `/#/user`，保留登录参数，不增加浏览历史记录。

### Atom 订阅

在阅读器中添加 <https://api.notifai.top/api/atom.xml>，也可以输入 <https://notifai.top> 让支持自动发现的阅读器查找订阅。订阅无需登录，包含按发布日期排序的最新 50 条公开校园通知；每条通知链接到站内详情，有摘要和正文时会一并提供，正文为纯文本。

只看某个来源时，使用 `?source=英文标识`，例如[教务处（`teach`）](https://api.notifai.top/api/atom.xml?source=teach)或[图书馆（`lib`）](https://api.notifai.top/api/atom.xml?source=lib)。其他标识见[后端来源配置](https://github.com/NotifAI-USTC/backend/blob/main/config/sources.yaml)。每个地址只返回该来源最新的 50 条通知。

「个人中心 → 订阅与屏蔽」页面顶部提供全部通知的 Atom 入口；每个来源旁也有独立的 Atom 入口。它们使用来源英文标识生成地址，例如 `?source=teach`。

订阅由后端的 `GET /api/atom.xml` 实时生成。前端构建只在首页写入订阅链接，不请求后端，也不生成静态 XML。订阅链接取自 `VITE_API_BASE_URL`（GitHub Pages 工作流读取仓库变量 `API_BASE_URL`），在其末尾追加 `/atom.xml`。

- **GitHub Pages 与 API 分域**：将 `API_BASE_URL` 设为后端的绝对地址，例如 `https://api.notifai.top/api`。首页会直接指向后端的订阅地址；GitHub Pages 本身不会转发 `/api` 请求。
- **同域反向代理**：将 `VITE_API_BASE_URL` 设为 `/api`，并配置站点的反向代理将 `/api/*`（包括 `/api/atom.xml`）转发给后端。例如，对 `https://notifai.top` 提供同域代理后，订阅地址就是 `https://notifai.top/api/atom.xml`。

### 网站备案号

在前端目录的 `.env` 或 `.env.local` 填写完整备案号；GitHub Pages 部署则在 **Settings → Secrets and variables → Actions → Variables → Repository variables** 中配置：

| 页脚展示       | 前端 `.env` 变量            | GitHub Actions 仓库变量 |
| -------------- | --------------------------- | ----------------------- |
| ICP 备案号     | `VITE_ICP_RECORD_NUMBER`    | `ICP_RECORD_NUMBER`     |
| 公安联网备案号 | `VITE_POLICE_RECORD_NUMBER` | `POLICE_RECORD_NUMBER`  |

两项独立显示，留空则隐藏对应链接，两项都为空时不显示备案页脚。修改后需重启开发服务器；已部署站点需重新构建部署，可手动运行 **Build & Deploy to GitHub Pages**。

### 可选账号与跨设备同步

Web 默认提供登录入口，游客仍可浏览通知。维护者按 [后端部署说明](https://github.com/NotifAI-USTC/backend#账号服务) 配置 Web Origin，并按需创建密码账号。后端配置 OIDC 时，登录框显示「使用单点登录」。首次使用未绑定的身份时只需填写昵称，提交后自动创建账号并登录；这类账号没有用户名或密码。第三方密码只在身份提供方页面输入。

生产应将 Web 和 API 放在同一个 HTTPS 站点下。推荐由反向代理在 Web 同源转发 `/api`，此时使用 `API_BASE_URL=/api`。若使用同站点不同子域，保留 API 绝对地址，并在后端设置精确的 Web Origin；OIDC 回调必须配置在发起登录的 API 主机上，而不是未代理 `/api` 的 Web 主机。公共公告不等待账号服务；会话检查失败时可使用游客偏好，已确认登录但云端偏好不可用时不会显示或写入游客偏好。本机开发可使用同一 loopback 主机的两个端口，如 Web `http://127.0.0.1:5173` 与 API `http://127.0.0.1:8080/api`。

游客偏好和账号偏好分开保存。使用 NotifAI 密码登录且云端为空时，可主动选择「导入本机偏好」，不会删除游客数据；SSO 注册不导入游客偏好。已读记录、主题及浏览器提醒授权和开关不跨设备同步；账号模式不提供 JSON 导入。另一设备先保存时不会自动合并或覆盖；到个人中心查看差异，确认合并、采用云端版本或覆盖。网络失败时未同步草稿留在当前页面，可重试；关闭页面可能丢失草稿。

Flutter App 支持 NotifAI 密码账号，与同一后端的 Web 同步上述偏好。从游客引导首步或「我的 → 账号与同步」登录；Android、iOS、HarmonyOS 均使用各自的系统安全存储保存 App 会话。App 的 `WEB_BASE_URL` 的 Origin 须与后端 `NOTIFAI_ACCOUNT_WEB_ORIGIN` 一致，并与 `VITE_API_BASE_URL` 指向同一部署。已保存的会话在验证或读取云端偏好失败时不会套用游客偏好，但仍可浏览公共公告。重要标记、已读、外观和提醒留在本机，并按游客或账号隔离；App 重开后可继续同步本机草稿，云端版本冲突仍需手动处理。Android 12 及以上受支持设备默认使用系统动态配色，可在「我的 → 外观」关闭。

App 的首次使用引导只显示在首页。首次通过通知链接或提醒打开 App 可直接查看详情，返回首页后再设置偏好；也可从「我的」重新开始引导。

后端启用 OIDC 后，App 可选择「使用统一身份认证」。Android 优先使用浏览器的 Custom Tabs，无法使用时打开系统浏览器；不在 App 的 WebView 中加载校园登录页。校园密码只在浏览器中输入。认证结束后点「返回 NotifAI」，或手动切回 App；未自动接续时点「继续登录」。首次登录未绑定身份时填写昵称，已有绑定仍使用原账号。App 会话独立于浏览器；退出 NotifAI 不会退出浏览器中的校园会话。

### 构建 HarmonyOS 客户端

`mobile/ohos` 是面向 HarmonyOS 5.0.5（API 17）及以上手机、平板的客户端，与 Android、iOS 共用 `mobile/lib`。请使用 [CPF-Flutter 的 HarmonyOS SDK `3.47.9+ohos-0.0.1-canary`](https://gitcode.com/CPF-Flutter/flutter_flutter/tree/3.47.9%2Bohos-0.0.1-canary)（Dart 3.13.7），不是普通的 Flutter SDK。安装 DevEco Studio 和 **HarmonyOS** SDK，将 DevEco 的 `ohpm`、`hvigorw`、`hdc` 加入 PATH，并设置 `DEVECO_SDK_HOME` 或 `HOS_SDK_HOME` 指向 DevEco 的 `sdk` 目录。

Android 保留 Material 3 与系统动态配色；HarmonyOS 使用社区 Flutter 组件库 [`harmony_ui`](https://pub.dev/packages/harmony_ui) 的主题令牌、标题栏与光感材质，参考[华为底部页签设计规范](https://developer.huawei.com/consumer/cn/doc/design-guides/bottomtab-0000001956787789)。页面、业务状态和路由仍由 Flutter 共用；平板宽屏继续使用侧边导航。

```bash
cd mobile
flutter pub get
flutter build hap --debug --no-codesign
```

Flutter 会生成 `GeneratedPluginRegistrant.ets` 并准备引擎；不要在首次构建前用 Hvigor 单独编译 `ohos` 目录。真机部署前，在 DevEco 为 `cc.enthusjast.notifai` 配置签名，再运行 `flutter run -d <device-id>`。不要提交本地签名材料或签名配置中的私有路径和密码。

通知分享仍使用网页版链接；HarmonyOS 注册 `notifai://detail/<notice-id>` 与 `notifai://auth/complete`，不接管未配置域名关联的 HTTPS 链接。截止提醒需要系统通知权限；设备上的代理提醒权限还可能要求在 AppGallery Connect 开通能力并更新签名描述文件。提醒数量受设备系统限制，不是远程推送。

## 页面路由

| 路由                   | 页面                                               |
| ---------------------- | -------------------------------------------------- |
| `/#/`                  | 通知流、搜索和高级筛选                             |
| `/#/detail/:id`        | AI 摘要、原文和附件                                |
| `/#/calendar`          | 活动、截止、个人安排和发布记录的月历与周历         |
| `/#/agenda`            | 本机个人待办、每日简报与 ICS 导出                  |
| `/#/discover`          | 活动与通知、校园机会、知识检索、服务目录与来源状态 |
| `/#/favorites`         | 我的收藏、收藏夹筛选和离线正文管理                 |
| `/#/user/feeds`        | 智能订阅和日历订阅                                 |
| `/#/user/subscription` | 来源订阅、分类偏好和关键词屏蔽（从个人中心进入）   |
| `/#/user`              | 收藏夹管理、设备设置、个性化推荐和可选账号同步     |

旧地址 `/#/subscription` 会自动跳转到 `/#/user/subscription`。

## 数据边界

- API 响应在 `src/utils/validation.ts` 做运行时校验，TypeScript 类型不被当作外部数据验证。
- 浏览器在解析前限制 API 响应体：列表 16 MiB、详情 8 MiB；服务端和网关仍应设置更严格的业务上限。
- 通知原文（`cleanContent`）统一先按 Markdown 渲染（`html:true` 保留已存在的 HTML，自动识别链接与换行），再经 DOMPurify 和 DOM 二次过滤；事件属性、表单、iframe、内联样式、机构域名（`ustc.edu.cn` / `ustclug.org` 及其子域）之外的图片来源和 `javascript:` 链接会被移除。
- LocalStorage 数据带版本与迁移逻辑；损坏数据会回退到安全默认值。
- 账号云设置只保存偏好，不包含通知正文、已读记录、主题、浏览器推送权限、游客引导身份或本机多标签页日志。
- 生产部署仍应在服务器设置 CSP、HSTS、CORS 和缓存策略。

## 后端 API 契约

`GET /notices` 返回 `{ items: NoticeItem[], total: number, nextCursor: string | null }`。列表项与详情均为同一 `NoticeItem` 结构，字段如下：

```ts
interface NoticeItem {
  id: string // 通知唯一 MD5/ID
  title: string // 原始标题
  source: string // 发布来源，如 "教务处"、"计算机学院"
  contentType: 'news' | 'notice' | 'public_notice' | 'other' | null // 内容文体；null 表示尚无有效分析
  categories: string[] // 0~3 个 AI 分类英文 key
  publishDate: string | null // 发布日期 YYYY-MM-DD；未知时为 null（页面显示“未知”）
  aiSummary: string // AI 提炼的一句话摘要，可为空字符串
  deadline: string | null // 截止日期 YYYY-MM-DD，无则为 null
  targetAudience: string // 面向对象，如 "全体本科生"，可为空字符串
  coreAction: string // 核心行动/地点，可为空字符串
  originUrl: string // 可为空；仅接受 ustc.edu.cn / ustclug.org 及其子域的无凭据 HTTPS
  cleanContent: string // 通知原文：Markdown / 轻量 HTML / 纯文本，可为空字符串（前端按 Markdown 渲染）
  attachments: Array<{ name: string; url: string }> // 附件列表，可为空数组
  firstSeen: string | null // 首次抓取时间 ISO8601
  lastCrawl: string | null // 最近抓取时间 ISO8601
}
```

接口支持以下查询参数：

| 参数                                            | 语义                                                                        |
| ----------------------------------------------- | --------------------------------------------------------------------------- |
| `source` / `sources[]` / `sourceIds[]`          | 来源名称或稳定来源标识                                                      |
| `keyword`                                       | 标题、来源、摘要和正文，支持字面短词与可选同义词                            |
| `sort` / `includeSnippet` / `includeUnanalyzed` | 排序、命中片段、订阅时保留未分类通知                                        |
| `categories[]`                                  | 一个或多个 AI 分类 key；多项为 OR 语义                                      |
| `contentType`                                   | 单个内容类型精确筛选，仅 `GET /notices` 支持；省略时包含未知类型            |
| `dateFrom` / `dateTo`                           | 发布日期范围，格式为 `YYYY-MM-DD`                                           |
| `rangeFrom` / `rangeTo`                         | 日历范围；发布日或截止日任一命中即返回                                      |
| `hasDeadline`                                   | `true` 仅有截止日期，`false` 仅无截止日期                                   |
| `since`                                         | ISO8601 增量查询：仅返回 `first_seen >= since` 的通知，用于「有新通知」轮询 |
| `light`                                         | 轻量列表模式；为 `true` 时 `cleanContent` 保留字段但为空字符串              |
| `excludeIds[]`                                  | 服务端排除通知 ID，最多 500 项，并参与 `total` 统计                         |
| `cursor`                                        | 不透明游标；传入后忽略 `page`                                               |
| `page` / `pageSize`                             | 偏移分页；`page` 从 1 开始，`pageSize` 最大 1000                            |

`GET /notices/:id` 返回完整 `NoticeItem`。`contentType` 缺失或为 `null` 时按未知类型处理，不等同于 `other`；非法非空值会被拒绝。类型分别显示为新闻、通知/公告、公示和其他，与多值主题分类独立，组合筛选时为 AND。`aiSummary`、`targetAudience`、`coreAction`、`cleanContent` 和 `attachments` 为可选字段，缺失时前端按空值处理；`publishDate` 可为 `null` 或空字符串，前端归一化为 `null` 并显示“未知”；`firstSeen` / `lastCrawl` / `lastCrawlAt` 是 UTC ISO8601，展示时转为浏览器本地时间，而 `publishDate` / `deadline` 始终按本地日历日解析；`originUrl` 可为空，只接受 `ustc.edu.cn` / `ustclug.org` 及其子域的无凭据 HTTPS 地址，附件 URL 接受无凭据的 HTTP(S) 地址。来源旧名在 API 边界统一迁移为当前名称。详细边界见 `src/utils/validation.ts`。

偏移分页的响应 `nextCursor` 固定为 `null`。游标分页在页面满 `pageSize` 时返回下一枚不透明游标，末页返回 `null`；数据量恰好为整页时，最后一个游标请求可以返回空数组后结束。首页使用 `light=true`、游标分页和 `excludeIds[]`，详情页再请求完整正文。

### 扩展端点

以下端点已由前端使用：

| 端点                     | 用途                                                                         |
| ------------------------ | ---------------------------------------------------------------------------- |
| `POST /notices/batch`    | 批量详情：收藏页，替代 N+1 逐条请求，最多 500 个 ID                          |
| `GET /notices/calendar`  | 日历轻量视图：`month=YYYY-MM` 或 `week=YYYY-Www`，返回精简字段，替代分页循环 |
| `GET /notices/deadlines` | 即将截止轻量列表：首页紧急 DDL 横幅与前台提醒                                |
| `GET /sources`           | 来源列表：个人中心订阅页与首页来源下拉动态化，含分组与通知数                 |
| `GET /categories`        | 17 个 AI 分类及通知数：高级搜索分类多选和分类名称展示                        |
| `GET /stats`             | 聚合统计：通知总数、来源数、近期截止与新增通知数、最近抓取时间               |

- 批量详情请求体为 `{ "ids": string[], "light"?: boolean }`，响应 `{ "items": NoticeItem[], "missing": string[] }`，`items` 按发布日期倒序，重复 ID 自动去重。收藏页使用 `light: true`，只取列表字段并合并已有正文缓存，避免用空正文覆盖详情。
- 日历支持 `month`、`week` 或 `day`，每页最多 500 项。按 `nextCursor` 翻页；不把已加载部分当成完整日历。私有 ICS 订阅链接仅创建时显示，请勿分享给他人。
- 截止日期端点支持 `days=1..365`、`sources[]` 和分页，按截止日升序返回 `{ items, total }`；轻量条目含 `id` / `title` / `source` / `contentType` / `publishDate` / `deadline` / `aiSummary` / `targetAudience`。日历和截止日期端点不使用首页临时内容类型筛选。
- 来源条目为 `{ name, group, noticeCount }`，`group` 如「校级部门」「二级学院」「其他」。
- 分类条目为 `{ key, name, description, noticeCount }`；通知中的 `categories` 只保存英文 key，前端映射为中文名称。
- 统计响应为 `{ total, sourceCount, last7DaysDdl, last24hNew, lastCrawlAt }`，`lastCrawlAt` 可为 `null`。

## 目录

```text
src/
├── components/   业务组件与弹窗
├── composables/  跨组件浏览器状态
├── mock/         显式启用的开发数据
├── plugins/      Vuetify 配置
├── router/       Hash 路由与页面标题
├── stores/       本地偏好和缓存
├── types/        数据契约
├── utils/        API、校验、日期、分享
└── views/        Home、Detail、Calendar、Subscription、User
```
