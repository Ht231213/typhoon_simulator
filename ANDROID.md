# 安卓版（android 分支）移植说明

> 生成日期：2026-11-06
> 版本：`1.2.0-android.1`（versionCode 1）
> 包名：`com.example.typhoon`，应用名 `Typhoon`
> 签名：`G:\typhoon\mygame-release.keystore`（别名 `typhoon_simulator`，口令在 `G:\typhoon\keystore password.txt`）
> 架构：`arm64-v8a`，minSdk 24（Android 7.0），targetSdk 36
> 渲染：Godot 4.7.2 mobile 渲染器（Vulkan）

---

## 一、目录与分支关系（重要）

| 目录 | 内容 | 说明 |
|---|---|---|
| `G:\typhoon\project` | **桌面版**工程 | 主线，本次移植**一个文件都没改** |
| `G:\typhoon\git` | 真实 git 仓库 | `project\.git` 是指向它的文件 |
| `G:\typhoon\android-port` | **安卓版**工程 | `android` 分支的独立工作树（`git worktree`），所有安卓改动都在这里 |
| `G:\typhoon\android-build` | 构建产物/验证报告 | APK、截图、校验报告 |

两个工程目录互相独立：桌面版继续在 `project`（`main` 分支）开发，安卓版在 `android-port`（`android` 分支）开发。
**不要把安卓改动写回 `project`**，否则会污染桌面主线。

---

## 二、相对桌面版的改动

### 1. 工程配置 `project.godot`

| 项 | 值 | 原因 |
|---|---|---|
| `display/window/handheld/orientation` | `4`（sensor_landscape） | 锁定横屏，兼容左右横放 |
| `display/window/stretch/aspect` | `expand` | 手机 20:9 屏幕铺满，逻辑高度仍 720，不拉伸变形 |
| `input_devices/pointing/emulate_mouse_from_touch` | `true` | 触摸自动转鼠标事件，原有点击逻辑不用改 |
| `config/quit_on_go_back` | `false` | 安卓返回键交给 `AndroidCompat` 分发，而不是直接退出 |
| `renderer/rendering_method(.mobile)` | `mobile` | Vulkan（沿用 1.2.0 桌面版的渲染管线） |
| `[autoload] AndroidCompat` | 新增 | 见下 |
| `config/version` | `1.2.0-android.1` | 和 APK versionName 一致 |

### 2. 新增 `scripts/android/AndroidCompat.gd`（autoload）

- **安全区**：`safe_insets()` 把 `DisplayServer.get_display_safe_area()` 的物理像素换算成逻辑像素 inset；
  `register_safe_area(margin_container)` 给注册过的 `MarginContainer` 叠加四边 margin（原始值存在节点 meta 上，重复注册不会叠加两次），窗口尺寸/旋转变化自动重算。桌面 inset 恒为 0。
- **返回键**：`NOTIFICATION_WM_GO_BACK_REQUEST` → 关设置覆盖层 → 取消暂停 → 暂停 → 退出（按节点分组 `settings_overlay` / `pause_layer` / `game_root`）。
- **平台判断**：`is_android()`。

### 3. 资源路径（桌面是外置文件夹，安卓必须打进 pck）

APK 里没有「exe 同目录」这种可浏览/可写的外部目录，Godot 安卓导出把 pck 内容平铺在 APK 的 `assets/` 下，只能用 `res://` 读：

| 文件 | 改动 |
|---|---|
| `scripts/IconPacks.gd` | 安卓走 `res://assets/icons`：导入资源（.ogv/.ogg/.png）用 `ResourceLoader.load()`，`index.json` 用 `FileAccess`；**存在性判断对 res:// 必须用 `ResourceLoader.exists()`**（pck 里 .ogg 源文件不存在，只有 remap）。桌面外置文件夹逻辑原样保留。 |
| `scripts/Constants.gd` | 安卓跳过「exe 同目录 sst.txt / simulation.cfg 覆盖」，只用打包进 pck 的 `res://config/*`。 |
| `scripts/BestTrack.gd` | 安卓最佳路径数据写到 `user://BestTrack`（APK 目录不可写）。 |
| `scripts/SimSettings.gd` | 同上，新增 `display_best_track_dir()` 把 `user://` 转成实际路径供 UI 显示。 |

### 4. UI 触摸适配

- 所有可点控件触摸目标 ≥ 44 逻辑像素（按钮 48~66、标签页 48、滑块 48 高 + 32px 圆形抓手、侧栏按钮 48~52、暂停菜单 64、对话框 OK 52）。
- 设置菜单 / 暂停菜单 / 标题画面的模拟设置面板：外面加 `Frame` 居中行，宽屏（逻辑宽度 >1280）时面板限宽 1280 居中，桌面 16:9 时与改动前逐像素一致；外框 `MarginContainer` 注册安全区。
- 主游戏场景加 `SafeArea` 外框包住「地图 + 右侧栏」，刘海/手势条不会挡侧栏按钮。
- 安卓隐藏「全屏显示」行和整个「视频」页（全屏由系统决定）；桌面保留。
- 标题画面按钮从「宽度百分比锚点」改成固定像素列，背景卫星图按视口等比放大铺满，宽屏不漂移。
- 返回键分组：`PauseLayer` → `pause_layer`；`SettingsMenu` / 标题画面 `AppSettings` / `SettingsPanel` → `settings_overlay`（都实现 `close()`）；`GameRoot` → `game_root`。

### 5. 导出预设 `export_presets.cfg` 的 `[preset.2] "Android"`

```ini
export_filter="all_resources"
include_filter="config/*,assets/icons/*/index.json"    # 非导入文件必须显式包含
exclude_filter="_dev/*,assets/android/*,*.md,*.log"     # 测试脚本/图标源文件不打包
architectures/arm64-v8a=true                            # 只出 arm64
launcher_icons/main_192x192="res://assets/android/launcher_192.png"
launcher_icons/adaptive_foreground_432x432="res://assets/android/launcher_fg_432.png"
launcher_icons/adaptive_background_432x432="res://assets/android/launcher_bg_432.png"
package/unique_name="com.example.typhoon"
version/code=1
version/name="1.2.0-android.1"
```

- `assets/icons/SMCY1.3/`（43.8 MB，57 个文件）现在**打进 pck**，所以 APK 从 46 MB 涨到约 89 MB。
- 启动图标由 `_dev/gen_launcher_icons.gd` 从 `assets/images/2630_Champi.jpg`（台风卫星云图）生成，产物在 `assets/android/`。

---

## 三、构建

```powershell
powershell -ExecutionPolicy Bypass -File G:\typhoon\android-port\build_android.ps1
# 资源没变、只改了 gd 脚本时可以跳过 import：
powershell -ExecutionPolicy Bypass -File G:\typhoon\android-port\build_android.ps1 -SkipImport
```

脚本做的事：

1. 检查环境（Godot / 导出模板 / Android SDK / JDK / keystore）；
2. 把 `TEMP`/`TMP` 指向 `G:\typhoon\tmp`（本机 Godot 只能写 G: 盘）；
3. 若缺 `AppData\Local\Android\Sdk` 就建目录 junction 指向 `C:\AndroidSdk`（Godot 编辑器设置里记的是旧路径）；
4. 从 `keystore password.txt` 读口令，通过 `GODOT_ANDROID_KEYSTORE_RELEASE_PATH / _USER / _PASSWORD` 交给 Godot 签名（不需要 `export_credentials.cfg`，口令不进 git）；
5. `godot --headless --import` → `godot --headless --export-release "Android" <out.apk>`；
6. 用 `apksigner verify --print-certs` 与 `aapt2 dump badging` 自检。

产物默认：`G:\typhoon\android-build\typhoon1.2.0-android.apk`。

---

## 四、安装 / 运行

- 要求：Android 7.0+（minSdk 24）、arm64（armeabi-v7a/x86 没打包）、支持 Vulkan 1.0 的 GPU（近几年的主流手机都满足）。
- 手机直接装：把 APK 传到手机，允许「安装未知来源应用」后安装。
- 或用 adb：
  ```cmd
  C:\AndroidSdk\platform-tools\adb.exe install -r G:\typhoon\android-build\typhoon1.2.0-android.apk
  ```
  （本机当前没有连接手机 / 也没有装模拟器，所以 APK 没在真机上跑过，见「已知限制」。）
- 换签名（自己重新出包）时注意：Android 不允许「同包名不同签名」覆盖安装，需先卸载旧包。

---

## 五、图标方案包（SMCY1.3）

- 设置 → 「预设」页 → 「方案」下拉：`Default` / `Advanced default`（代码程序化渲染）+ `SMCY1.3`（打进 APK 的视频方案包）。
- 默认仍是 `Default`（最稳）；想看视频图标就切到 `SMCY1.3`，设置会立即生效并存到 `user://settings.cfg`。
- 方案包目录格式与桌面版完全一致（`index.json` + `mainicon/` + `landfall/` + `particle/` + `sound/`），以后换素材只要替换 `assets/icons/<名字>/` 再重新构建即可。

---

## 六、验证记录（本机，2026-11-06）

| 项目 | 结果 |
|---|---|
| headless 导出 + Godot 内签名 | 通过（`apksigner`：v2/v3 有效，证书 SHA-256 `A7:5B:25:...:39:B9`，DN `CN=Ht231213`） |
| APK 清单 | 包名 `com.example.typhoon`、versionName `1.2.0-android.1`、versionCode 1、minSdk 24、targetSdk 36、`native-code: arm64-v8a` |
| pck 内容 | `assets/assets/icons/SMCY1.3/index.json` + 22 个 .ogv + 12 个 .ogg 导入产物 + `config/sst.txt` + `config/simulation.cfg` 全在包内 |
| 打包洁净度 | 无 `_dev/*`、`_build/*`、`*.log`、`*.md` |
| 启动图标 | `res/mipmap-anydpi-v26/icon.xml` 等 25 个资源（普通/自适应/单色） |
| 图标方案 res:// 链路 | `_dev/icon_res_test.gd` 32 项 PASS；并用**真实 pck 挂载**做等价验证（.ogg 只有 remap、必须走 ResourceLoader） |
| UI 自检（headless） | `_dev/ui_audit.gd` PASS=92 FAIL=0：触摸目标 ≥44、1280/1560/2000/2340x1080 宽屏布局、模拟安全区 inset、安卓平台分支、返回键分组 |
| 桌面窗口实跑 | 标题/设置/暂停/游戏截图正常，退出码 0，无脚本错误 |

截图与校验报告在 `G:\typhoon\android-build\screens\` 与 `G:\typhoon\android-build\VERIFY.md`。

---

## 七、已知限制 / 待办

1. **没有真机验证**：本机没有连接安卓设备、也没装模拟器。`OS.has_feature("android")` 分支、安全区真实数值、Theora 视频图标在手机上的播放效果，都需要装到真机后确认一次。
2. **Vulkan**：mobile 渲染器要求 Vulkan；极老/低端机可能不支持。若需要更广兼容，可把 `renderer/rendering_method` 改回 `gl_compatibility` 另出一版。
3. **键盘快捷键失效**：`G/T/R/F3~F6` 等调试快捷键在手机上无用（调试面板默认隐藏，不影响正常玩）。
4. **最佳路径导出**：写到应用私有目录 `user://BestTrack`（≈ `/sdcard/Android/data/com.example.typhoon/files/BestTrack` 不可直接访问，需要 adb pull 或文件管理器进应用私有目录）。这是 Android 10+ 分区存储的必然结果。
5. **触摸尺寸换算**：按技术文档「≥44 逻辑像素」实现（实际 48~66）。但要说明：`1280x720` 设计分辨率铺满手机横屏后，1 逻辑像素约等于 0.5 dp，
   也就是说这些按钮的**物理尺寸**约 4.5~6.5 mm，比 Material 的 48dp（约 7.6 mm）标准偏小（这是「720p 设计直接铺满手机」的固有结果，桌面版同样如此）。
   如果实际用起来觉得小，最省事的调法是加大 `project.godot` 的 `gui/theme/default_theme_scale`（当前 1.31）并同步调大各控件 `custom_minimum_size`；或者给 `window/stretch/scale` 设 <1 的值整体放大。
6. **全屏开关**：安卓上已隐藏；桌面版仍保留。
7. `com.example.typhoon` 是按技术文档沿用的示例包名；将来要上应用商店前应改成自己的正式包名（改 `export_presets.cfg` 的 `package/unique_name` 后重新构建，换包名 = 新应用，旧数据不迁移）。
8. 桌面版后续更新同步到安卓版：在 `G:\typhoon\android-port` 里 `git merge main`，冲突大概率集中在本说明「二、相对桌面版的改动」列出的文件上；改完重新跑 `build_android.ps1`。

---

## 八、改动文件清单

```
新增：
  scripts/android/AndroidCompat.gd        安卓适配层（安全区/返回键/平台判断）
  build_android.ps1                       一键构建脚本
  assets/android/launcher_192.png         启动图标（普通）
  assets/android/launcher_fg_432.png      启动图标（自适应前景）
  assets/android/launcher_bg_432.png      启动图标（自适应背景）
  ANDROID.md                              本文档

修改：
  project.godot                           横屏/aspect/返回键/autoload/version
  export_presets.cfg                      Android 预设：图标与 config 打进 pck、排除 _dev、图标/版本
  scripts/IconPacks.gd                    安卓 res:// 加载方案包
  scripts/Constants.gd                    安卓跳过 exe 同目录覆盖
  scripts/BestTrack.gd                    安卓写 user://BestTrack
  scripts/SimSettings.gd                  安卓导出目录
  scripts/SettingsMenu.gd                  触摸/安全区/宽屏/隐藏全屏页
  scripts/PauseLayer.gd                    安全区/宽屏/返回键分组
  scripts/GameRoot.gd                      安全区外框
  scripts/TitleScrBtnClk.gd                宽屏按钮列/背景
  scripts/Sidebar.gd                       触摸目标
  scripts/SettingsPanel.gd                 安全区/close()
  SettingsMenu.tscn PauseLayer.tscn TitleScreen.tscn GameRoot.tscn
  SimSettings.tscn ResultsPanel.tscn       UI 结构与触摸尺寸
  assets/icons/SMCY1.3/sound/*.ogg.import  补提交导入配置（安卓分支原来只提交了 ogg 本体）
```
