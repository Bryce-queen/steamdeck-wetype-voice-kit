# 水滴语音输入 + 微信输入法 + Vinput 离线部署套件（Steam Deck / SteamOS）

一套面向 **SteamOS 桌面模式**（Steam Deck，x86_64，KDE Wayland）的离线部署脚本：把
**微信输入法（fcitx5-wetype）**、**Vinput 2.4.2 语音听写（本地离线模型）**、**水滴语音输入（桌面版 KDE + 游戏模式 Decky 插件）** 连同配置、补丁一起装齐；重装系统或换机时，一条命令恢复整套，部署过程不联网。

- 套件版本：**v1.0**（2026-12-31 打包）
- 适用：SteamOS / Steam Deck（x86_64、KDE Wayland）；其他 x86_64 KDE 发行版理论上类似，但只在 Steam Deck 上验证过
- **非官方项目**：本仓库只是个人整理的部署脚本与离线包，不是微信输入法、Vinput、水滴语音的官方仓库。`waterdrop-installer.tar.gz` 是水滴语音作者发布的第三方闭源「一键安装包」原件（未改动），安装时需要管理员权限（`pkexec` 屏幕密码框）；请自行评估风险并做好备份。

## 公开版数据说明（重要）

本仓库和 Release 里的 `payload.tar.gz` 是**脱敏版**，已从原始打包中移除：

| 移除内容 | 说明 |
|---|---|
| `.local/state/wetype-ime/account/` | 微信输入法设备凭据与账号状态（`identity.json` 私钥、`device_code`、`uin`、设备名、`handshake.log` 等） |
| `.var/app/org.fcitx.Fcitx5/data/fcitx5/pinyin/user.dict`、`user.history` | 个人词库与打字记录 |
| `.local/share/wetype-ime/common-phrases.bin` | 常用语 |

其余运行时与配置原样保留。**公开版不含登录态和个人打字数据；装好后需要自己重新登录（配对）微信输入法账号，个人词库/常用语请靠同步或重新积累。** 含凭据的原版 payload 只在作者本机，不公开。

`checksums.sha256` 里的 `payload.tar.gz` 是脱敏版的 SHA-256；`restore.sh` 第 1 步会校验全部 7 个文件。

## 适用环境

- SteamOS 桌面模式（KDE 会话）的 Konsole 里，用普通用户（默认 `deck`）运行，**不要 `sudo`**；需要提权的步骤由脚本调用 `pkexec`，在屏幕弹出的系统密码框里输密码。
- 需要先联网准备两样系统级东西（脚本不替你装系统组件，缺了会提示并停止/跳过）：
  1. **Flatpak 版 Fcitx5**（系统级）：
     ```bash
     flatpak remote-add --if-not-exists --system flathub https://flathub.org/repo/flathub.flatpakrepo
     flatpak install --system flathub org.fcitx.Fcitx5
     ```
  2. **Decky Loader**（只有要游戏模式的水滴 Decky 插件才需要）：用官方安装器 <https://decky.xyz>（release 稳定版）。没装时脚本照装桌面部分，插件部分跳过，装好 Decky 后重跑即可。
- `/home` 至少留 1 GB 空闲（全新安装约落盘 540 MB）。

## 仓库内容（git 追踪）

clone 并跑完 `fetch-assets.sh` 之后的目录（`*` = 不入 git，由 `fetch-assets.sh` 从 Release 下载）：

```text
steamdeck-wetype-voice-kit/
├── README.md                        # 本文件
├── checksums.sha256                 # 7 个部署文件的 SHA-256
├── restore.sh                       # 一键部署器
├── fetch-assets.sh                  # 下载 Release 大文件并校验
├── payload.tar.gz *                 # 脱敏版运行时 + 配置
├── assets/
│   ├── Vinput-full-x86_64.flatpak   # Vinput 2.4.2 完整包
│   ├── vinput-model-x-asr-zh-en-punct-int8.tar.gz *  # 语音模型
│   ├── waterdrop-installer.tar.gz * # 水滴官方安装器
│   └── decky/
│       ├── controls.json
│       ├── waterdrop-0.3.87-main.py.orig
│       └── waterdrop-0.3.87-main.py.patched
└── .gitignore
```

| 路径 | 大小 | 说明 |
|---|---|---|
| `restore.sh` | 36 KB | 一键部署器（9 步、幂等；支持 `--check` / `--dry-run` / `--help`） |
| `fetch-assets.sh` | 4 KB | 从本仓库 Release 下载 3 个大文件并校验，放到约定位置 |
| `checksums.sha256` | — | 全部 7 个部署文件的 SHA-256（4 个跟着仓库走，3 个来自 Release） |
| `assets/Vinput-full-x86_64.flatpak` | 16 MB | Vinput 2.4.2 完整包（commit `865a6021…`），固定版本用 |
| `assets/decky/waterdrop-0.3.87-main.py.orig` | 36,677 B | 水滴 Decky 插件 0.3.87 原版 `main.py` |
| `assets/decky/waterdrop-0.3.87-main.py.patched` | 36,895 B | 打了 `STEAM_GAME=769` 排除补丁的 `main.py`（桌面开 Steam 不再多冒一个浮窗） |
| `assets/decky/controls.json` | 484 B | 插件设置基准值（`gamepad_keyboard_position={x:0.5,y:1}` 等） |
| `README.md` | — | 本文件 |
| `.gitignore` | — | 防止把 Release 大文件、解包产物、凭据误提交 |

## Release 资产（不入 git，`fetch-assets.sh` 自动下载）

Release 页：<https://github.com/Bryce-queen/steamdeck-wetype-voice-kit/releases/tag/v1.0>

| 资产 | 大小 | 仓库内落盘位置 | SHA-256（前 12 位） |
|---|---|---|---|
| `payload.tar.gz`（脱敏版） | 128.7 MB（解压约 256 MB） | `./payload.tar.gz` | `2c200ea17670` |
| `vinput-model-x-asr-zh-en-punct-int8.tar.gz` | 133.3 MB（解压约 168 MB） | `assets/vinput-model-x-asr-zh-en-punct-int8.tar.gz` | `901f41227eb9` |
| `waterdrop-installer.tar.gz` | 89.4 MB | `assets/waterdrop-installer.tar.gz` | `fda07787d3b4` |

- `payload.tar.gz`：相对 `$HOME` 解包的运行时 + 配置（不含 `~/homebrew/**`，也**不含**上面「公开版数据说明」里移除的凭据与词库）。主要包含：微信输入法 `libfcitx5-wetype.so`、Android 引擎运行时（qemu-aarch64，约 190 MB）、图标、图标主题、云工具 venv、Vinput 配置、Flatpak override、autostart、`environment.d`、systemd 用户服务、水滴桌面版偏好、`switch-input-method.sh` 等。
- 模型包：`sherpa-onnx` 中英双语标点 int8 模型（X-ASR），解压到 `~/.var/app/org.fcitx.Fcitx5/data/vinput/`，装好**完全离线**可用。
- 水滴安装包：官方「一键双装」安装器原件，内含桌面版 KDE 0.1.116 和 Decky 插件 0.3.87 的安装器（约 150 MB 解压）；`restore.sh` 用它装本体，再打本地补丁。

## 快速开始

```bash
git clone https://github.com/Bryce-queen/steamdeck-wetype-voice-kit.git
cd steamdeck-wetype-voice-kit

./fetch-assets.sh        # 联网下载 3 个 Release 大文件并校验（约 351 MB）
bash restore.sh --check  # 只读预演：不写任何文件，看当前缺什么
bash restore.sh          # 正式部署（幂等，已就绪的自动跳过）
```

不想用 git：在 Release 页下载 **Source code (zip)**（或 `git archive`）解压后进目录，后面同样跑 `./fetch-assets.sh`。也可以自己把 3 个资产下载到上表「落盘位置」；`fetch-assets.sh` 只跳过已就位且校验通过的文件（要重下加 `--force`），需要 `curl` 与 `sha256sum`。

手动校验：`sha256sum -c checksums.sha256`（7 个文件全就位后应全部 `成功 / OK`）。

装完注销重登（或重启）一次最稳。`restore.sh` 退出码 0 表示自检全过；有 ✗ 会列在最后，修掉后重跑即可。

部署时若弹出系统密码框（`pkexec`）是在做这两件事之一：把 Decky 插件装入 root 所有的 `~/homebrew/plugins/`；重启 `plugin_loader.service` 让补丁/设置生效。

## 它装了什么

| 块 | 内容 | 由谁装 |
|---|---|---|
| A. 微信输入法 fcitx5-wetype（桌面模式） | `libfcitx5-wetype.so`、Android 引擎运行时（qemu-aarch64）、Fcitx5 addon/inputmethod 配置、图标 `wetype-official`（10 个尺寸）、云工具、`wetype-clipboard.service`、`wetype.conf`（右 Ctrl 触发语音）、`environment.d`、autostart 屏蔽 | payload 写入 |
| B. Vinput 2.4.2 语音（用户级 Flatpak，固定版本） | `assets/Vinput-full-x86_64.flatpak`；用户级 `flatpak mask/pin` 锁版本；`vinput.conf`（听写键左 Alt）；本地模型配置；`vinput-daemon.service`；离线模型 | 第 6 步 |
| C. 水滴桌面版 KDE 0.1.116 | 包内官方安装器装本体（约 57 MB，免密）；登录自启 `waterdrop-voice-input.desktop`；偏好文件 | 第 3 步（缺才装） |
| D. 水滴 Decky 插件 0.3.87（游戏模式） | 包内官方安装器装本体（约 74 MB，需 pkexec）；`main.py` 换补丁版；`controls.json` 基准校正；重启 Decky | 第 3、7 步（缺才装） |

### `restore.sh` 的 9 步

1. 校验 `checksums.sha256`（7 个文件齐全且匹配才继续）。
2. 环境检查：x86_64、基础命令、Flatpak Fcitx5、用户级 systemd、Decky Loader 是否在、KDE 会话、`/home` 剩余空间。
3. 补装本体（缺才装）：水滴桌面版 0.1.116 → Decky 插件 0.3.87（root 目录 → `pkexec` 密码框）。
4. 写入运行时与配置：payload 先解到临时目录与现役逐个比对；**配置型**文件不同才覆盖（覆盖前旧文件存到 `~/Backups/deploy-snapshots/<时间>/`）；**运行时/状态目录**只补缺不覆盖；新机器全量写入。
5. `kwriteconfig6` 写 KWin `[Wayland]`：`InputMethod=org.fcitx.Fcitx5.desktop`、`VirtualKeyboardMode=1`。
6. Vinput 2.4.2：commit 不对或没装 → 用包内 flatpak 装/回滚；补用户级 mask + pin；模型缺才解压；启用 `vinput-daemon.service`。
7. Decky 插件：`main.py` 已是补丁版跳过；是 0.3.87 原版才换；都不是则警告不动。校正 `controls.json`；有变动才 `pkexec systemctl restart plugin_loader.service`。
8. 启用 `wetype-clipboard.service`；有改动才重载 Fcitx5；再（重）启 `vinput-daemon.service` 等识别后端就绪。
9. 逐项自检（约 30 项，按 A/B/C/D 四组列 ✓ / ! / ✗）。

全流程幂等；中途取消密码框或失败，直接重跑。

### `controls.json` 的规则

基准在 `assets/decky/controls.json`：

- 文件不存在/损坏 → 写整份基准；
- 已有 → **只**保证 `gamepad_keyboard_position == {x:0.5,y:1}`（游戏模式手柄触字键盘贴底居中），并补上缺失的键；
- **不动** `keyboard_position`、`floating_position`（你拖出来的位置）和你在 Decky 界面改过的其他开关；
- 改动了 `gamepad_keyboard_position` 或新建 → 触发 Decky 重启；
- 想恢复出厂偏好：删掉 `~/homebrew/settings/水滴语音输入插件版/controls.json` 后重跑 `./restore.sh`。

## 换机恢复（新设备 / 新用户）

1. 新机正常进 KDE 桌面模式，用普通用户（`deck`）。
2. 按「适用环境」装系统级 **Flatpak Fcitx5**；需要游戏模式插件的话再装 **Decky Loader**（都走官方源）。
3. 取回本仓库并拉大文件：
   ```bash
   git clone https://github.com/Bryce-queen/steamdeck-wetype-voice-kit.git
   cd steamdeck-wetype-voice-kit
   ./fetch-assets.sh
   ```
4. 跑 `bash restore.sh --check` 看缺什么 → `bash restore.sh` 开装。首次预期：第 3 步装桌面版（免密）→ 第 4 步写入约 250 MB 文件 → 第 6 步装 Vinput + 解压模型 → 第 7 步打补丁/写 controls → 两次 `pkexec` 密码框。完成后注销重登。
5. **重新登录微信输入法**：公开版 payload 没有账号凭据与个人词库，第一次用需要按微信输入法自己的流程重新登录/配对（通常是手机扫码）；原词库/常用语可重新同步或重新积累。

说明：

- 不需要带（也没放进来）：Steam 游戏、存档、Steam 控制器布局、着色器缓存、KDE 其它配置、编译 `vtype-linux` 所需的 3 GB 源码与 NDK。
- payload 里的 Python venv（`wetype-cloud` 等小工具用）按 SteamOS 的 Python 3.14 构建；若新系统换成别的 Python 版本，这些云小工具可能失效（输入法引擎本体不走 venv），需要时自行重建 venv。
- 脚本只写 KWin 的 `InputMethod` 与 `VirtualKeyboardMode` 两个键，不碰 `kwinrc` 其它内容。

## 装好之后怎么用（速查）

桌面模式（KDE）：

- **微信输入法**：右 Ctrl 说话，松开上屏；打 `nihao` 出候选。
- **Vinput 听写**：左 Alt 触发，走 Fcitx5，任意应用输入框都能用。
- **水滴桌面版**：登录后右下角有悬浮水滴麦克风；应用菜单 →「工具」→「水滴语音输入」；点水滴下方键盘图标（或按住 L1 再按菜单键 ≡）展开/收起触字键盘。

游戏模式（Steam 游戏里）：

- 先在游戏里打开游戏自己的聊天框。悬浮水滴来自 Decky 插件「水滴语音输入插件版」（「…」→ Decky → 插件面板可打开设置：悬浮、皮肤、录音时长等）。
- **语音**：轻点水滴开始录音，再点一次提前识别（倒计时到也会自动识别），文字进草稿。
- **触字键盘**：按手柄 **菜单键（≡）** 呼出/隐藏；九宫格、全键盘用插件内置词库（拼音、英文、符号），不依赖 Fcitx5。
- **填入**：打完按 **RT**（或点键盘上的「填入游戏」）把草稿填进游戏聊天框；**发送还是按游戏自己的按键**。
- **手柄语音快捷键**（可选）：在插件设置「语音快捷键」里绑 Steam Deck 内置手柄按键，还能在「组合键」里再选一个配对；本套件写入的基准是 `voice_shortcut: off`，默认只靠点悬浮水滴。
- **不用改 Steam Input 布局**：插件直接读内置手柄（Steam Deck 自带手柄；标准外接手柄经 SDL2 尽力支持）。

键位、九宫格、皮肤、待处理文字等细节见插件自带说明：`~/homebrew/plugins/水滴语音输入插件版/README.md`。

## 恢复后验证

1. 微信输入法：任意输入框打 `nihao` → 出现「你好」；右 Ctrl 说话松开上屏。
2. Vinput：左 Alt 触发听写；`busctl --user call org.fcitx.Vinput /org/fcitx/Vinput org.fcitx.Vinput.Service GetStatus` 有响应。
3. 水滴桌面版：登录 KDE 后右下角出现悬浮麦克风；应用菜单里「水滴语音输入」。
4. 水滴 Decky（游戏模式）：「…」→ Decky →「水滴语音输入插件版」。
5. 体检：`bash restore.sh --check` → `校验通过：0 项失败`。

## 回滚 / 卸载 / 常见问题

- **单文件回退**：每次覆盖前旧文件都在 `~/Backups/deploy-snapshots/<时间>/<相对 $HOME 的路径>`，拷回原处即可。
- **Vinput 被自动升级**（水滴报 `The name is not available`；`flatpak info --user --show-commit runtime/org.fcitx.Fcitx5.Addon.Vinput/x86_64/stable` 不是 `865a6021…`）：再跑 `bash restore.sh` 会回到 2.4.2 并补回 mask/pin。手动：
  `flatpak install --user --reinstall --bundle --no-deps --no-related -y assets/Vinput-full-x86_64.flatpak`
- **撤销 Vinput 防更新**：`flatpak mask --user --remove runtime/org.fcitx.Fcitx5.Addon.Vinput/x86_64/stable`、`flatpak pin --user --remove …`。
- **插件升级后重打补丁**：插件更新后 `main.py` 既不是原版也不是补丁版，脚本会拒绝覆盖并警告。对照 `assets/decky/*.orig` 与 `*.patched` 的 diff，把补丁手工加回 `main.py`（桌面开 Steam 时排除 `STEAM_GAME=769` 的 Steam 客户端窗口）后 `pkexec systemctl restart plugin_loader.service`。
- **卸载水滴**：Decky 插件在 Decky 设置里卸载；官方安装包解压后有 `卸载.sh`（`tar -xzf assets/waterdrop-installer.tar.gz` 可见）。
- **本套件不提供整套自动卸载**：它是「安装/修复」工具；要彻底移除，按上面卸载水滴，再按需删微信输入法 / Vinput 相关文件与 KDE 输入法配置，或从你自己的系统备份恢复。
- **忘了密码/没弹密码框**：直接在桌面模式 Konsole 里跑 `pkexec systemctl restart plugin_loader.service` 会再次弹框。

## 注意

- **部署会覆盖与包内不同的配置文件**（覆盖前自动快照到 `~/Backups/deploy-snapshots/`）；已存在的运行时/状态只补缺不覆盖。
- 改微信语音键：编辑 `~/.var/app/org.fcitx.Fcitx5/config/fcitx5/conf/wetype.conf` 的 `[VoiceInputKey] 0=Control_R`（别在 `fcitx5-configtool` 里点选，会写成 `Control+Control_R`）。
- 有改动时 `restore.sh` 会重载一次 Fcitx5（输入法重启一下，已开的窗口重新聚焦即可）；Vinput 听写一时没反应就等模型加载几秒。
- 游戏模式不走微信输入法桌面进程：游戏内中文靠触字键盘（Steam+X / 水滴插件）和 Vinput 听写。
- 第三方组件的版权归各自作者；`assets/Vinput-full-x86_64.flatpak`、`waterdrop-installer.tar.gz`、开源脚本来源均按原样分发，本仓库只提供打包与部署脚本。如相关作者有异议，请开 issue 联系删除。

## 第三方组件与来源

本仓库只做打包、配置与部署脚本；下列组件的版权归各自作者：

| 组件 | 来源 | 说明 |
|---|---|---|
| 微信输入法 Linux 引擎 `libfcitx5-wetype.so` + Android 引擎运行时 | GitHub 项目 `zhl-HFUT/vtype-linux` 的编译产物 | 源码与 NDK（约 3 GB）不随仓库分发 |
| Vinput 2.4.2（听写） | Fcitx5 附加件 `org.fcitx.Fcitx5.Addon.Vinput`（Flatpak） | `assets/Vinput-full-x86_64.flatpak` 原样分发，固定 commit `865a6021…` |
| 水滴语音输入：桌面版 0.1.116 / Decky 插件 0.3.87 | 第三方闭源，作者发布的「一键双装」安装器原件（`waterdrop-installer.tar.gz`，未改动） | 安装需管理员权限；插件目录自带 `LICENSE`（GPL-3.0-or-later）与 `DECKY-API-LICENSE` |
| Decky Loader | SteamDeckHomebrew 官方安装器 <https://decky.xyz> | 不随仓库分发，需自行安装 |
| 语音模型 | sherpa-onnx 的 X-ASR 中英双语标点 int8 模型 | 解压到 `~/.var/app/org.fcitx.Fcitx5/data/vinput/`，离线可用 |
