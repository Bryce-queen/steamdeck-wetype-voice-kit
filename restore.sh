#!/usr/bin/env bash
# 输入法栈离线一键部署器（SteamOS 桌面模式 KDE Wayland / x86_64，普通用户跑，勿 sudo）
# 一套装齐：微信输入法 fcitx5-wetype + 官方图标 + Vinput 2.4.2 语音（本地 Flatpak 包、固定版本、离线模型）
#           + 水滴语音桌面版 KDE 0.1.116 + 水滴 Decky 插件 0.3.87（补丁 + 设置）
# 全部安装包/运行时都在本目录（payload.tar.gz、assets/、checksums.sha256），部署时不联网。
# 已经对的项目自动跳过，可反复跑；改前旧文件自动备份到 ~/Backups/deploy-snapshots/<时间>/
# 用法:
#   bash restore.sh --dry-run   只读预演：不写任何文件，列出会做什么 + 逐项对照现状
#   bash restore.sh --check     同 --dry-run
#   bash restore.sh             一键部署 / 恢复（默认）
#   bash restore.sh --help      显示本说明
# 清单、换机恢复、回滚见同目录 README.md
set -u

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PAYLOAD="$KIT_DIR/payload.tar.gz"
CHECKSUM="$KIT_DIR/checksums.sha256"
ASSETS="$KIT_DIR/assets"
BUNDLE="$ASSETS/Vinput-full-x86_64.flatpak"
MODEL_TAR="$ASSETS/vinput-model-x-asr-zh-en-punct-int8.tar.gz"
WD_ASSET="$ASSETS/waterdrop-installer.tar.gz"
DK_PATCHED="$ASSETS/decky/waterdrop-0.3.87-main.py.patched"
CTRL_ASSET="$ASSETS/decky/controls.json"
DK_ORIG_SHA="a2229f8e360c9d03b6cb93e25276fb8c7150913cbbacd4d792bf56ff9c955b6e"
DK_PATCHED_SHA="229c7374810547a38c4a0d06bbbf0dfaeabff8692a78281aa0ec66631ac575d1"

VAPP="org.fcitx.Fcitx5"
VINPUT_REF="runtime/org.fcitx.Fcitx5.Addon.Vinput/x86_64/stable"
VINPUT_COMMIT="865a602166396acea9c63477661cdb27d00b7946bd34620bd80492c8cdbd12ea"
FCITX_HOME="$HOME/.var/app/org.fcitx.Fcitx5"
FCITX_CFG="$FCITX_HOME/config/fcitx5"
VINPUT_CFG="$FCITX_HOME/config/vinput/config.json"
VINPUT_MODEL_DIR="$FCITX_HOME/data/vinput/models/sherpa-onnx/x-asr-zipformer-transducer-zh-en-punct-int8"
PLUGIN_DIR="$HOME/homebrew/plugins/水滴语音输入插件版"
CTRL_JSON="$HOME/homebrew/settings/水滴语音输入插件版/controls.json"
WATERDROP_DESKTOP="$HOME/.local/share/vinput-global-mic/0.1.116"
SNAP_ROOT="$HOME/Backups/deploy-snapshots"

MODE="deploy"
case "${1:-}" in
  --check|-c|--dry-run|-n) MODE="check" ;;
  --restore|--deploy|--apply|"") MODE="deploy" ;;
  -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
  *) echo "未知参数: $1（用 --dry-run / --check / --help）"; exit 2 ;;
esac
if [ "$MODE" = check ]; then DRY=1; else DRY=0; fi

FAIL=0; WARN=0
WD_TMP=""; WD_INSTALLER_DIR=""; STAGE_DIR=""
SNAP_TS="$(date +%Y%m%d-%H%M%S)"
SNAP_DIR="$SNAP_ROOT/$SNAP_TS"
BACKED=0
SNAPSHOT_CREATED=0
RESTART_DECKY=0
PAYLOAD_CHANGED=0
CTRL_CHANGED=0
FCITX_RELOAD=0
VINPUT_TOUCHED=0
MODEL_NEW=0
HAS_DECKY=0

cleanup() {
  [ -n "$WD_TMP" ] && [ -d "$WD_TMP" ] && rm -rf -- "$WD_TMP"
  [ -n "$STAGE_DIR" ] && [ -d "$STAGE_DIR" ] && rm -rf -- "$STAGE_DIR"
  return 0
}
trap cleanup EXIT

say()  { printf '\n== %s ==\n' "$*"; }
ok()   { printf '  ✓ %s\n' "$*"; }
bad()  { printf '  ✗ %s\n' "$*"; FAIL=$((FAIL+1)); }
warn() { printf '  ! %s\n' "$*"; WARN=$((WARN+1)); }
info() { printf '  · %s\n' "$*"; }
plan() { printf '  → 将 %s\n' "$*"; }

# 识别后端是否已就绪（模型加载完、无报错、当前 provider 生效）
vinput_ready() {
  busctl --user --json=short --timeout=4s call org.fcitx.Vinput /org/fcitx/Vinput \
      org.fcitx.Vinput.Service GetAsrBackendState 2>/dev/null |
    python3 -c 'import json,sys; d=json.load(sys.stdin)["data"]; sys.exit(0 if d[6] is True and d[5] is False and not d[4] else 1)' 2>/dev/null
}

verify_checksums() {
  local n
  n="$(grep -c . "$CHECKSUM" 2>/dev/null || true)"
  if ( cd "$KIT_DIR" && sha256sum -c --quiet "$CHECKSUM" >/dev/null 2>&1 ); then
    ok "部署包校验和一致（payload.tar.gz + assets + 水滴安装包，共 ${n:-0} 个文件）"
    return 0
  else
    bad "部署包校验失败（缺失/损坏/被改动）: (cd $KIT_DIR && sha256sum -c checksums.sha256)"
    return 1
  fi
}

# 只有「坏了/丢了」才需要重装的运行时/状态目录：已存在就不覆盖（保护登录态、用户词库、看家运行时）
is_preserve() {
  case "$1" in
    .local/state/*|.local/share/wetype-ime/*|.local/share/vtype-linux/*|\
    .local/lib/wetype-ime/*|.local/lib/fcitx5/*|.var/app/org.fcitx.Fcitx5/data/pydeps/*) return 0 ;;
  esac
  return 1
}

same_entry() {  # $1=包内条目 $2=现役路径：符号链接比指向，普通文件比内容
  if [ -L "$1" ] || [ -L "$2" ]; then
    [ -L "$1" ] && [ -L "$2" ] && [ "$(readlink -- "$1")" = "$(readlink -- "$2")" ]
  else
    cmp -s -- "$1" "$2"
  fi
}

backup_existing() {  # $1=现役文件绝对路径  $2=相对 $HOME 的路径
  local dst="$SNAP_DIR/$2"
  mkdir -p -- "$(dirname -- "$dst")" || return 1
  cp -a -- "$1" "$dst" || return 1
  SNAPSHOT_CREATED=1
  BACKED=$((BACKED+1))
  return 0
}

ensure_installer() {
  if [ -n "$WD_INSTALLER_DIR" ] && [ -d "$WD_INSTALLER_DIR/components" ]; then return 0; fi
  if [ ! -f "$WD_ASSET" ]; then bad "缺包内安装器 $WD_ASSET"; return 1; fi
  WD_TMP="$(mktemp -d /tmp/waterdrop-installer.XXXXXX)" || return 1
  if tar -xzf "$WD_ASSET" -C "$WD_TMP" && [ -d "$WD_TMP/waterdrop-installer/components" ]; then
    WD_INSTALLER_DIR="$WD_TMP/waterdrop-installer"
    return 0
  fi
  bad "解不开包内安装器 $WD_ASSET"
  return 1
}

gamepad_ok() {
  [ -f "$CTRL_JSON" ] && python3 -c 'import json,sys
c=json.load(open(sys.argv[1]))
g=c.get("gamepad_keyboard_position") or {}
sys.exit(0 if g.get("x")==0.5 and g.get("y")==1 else 1)' "$CTRL_JSON" 2>/dev/null
}

# 校正 controls.json：只在缺文件/损坏时写整份基准；已有文件只保证 gamepad_keyboard_position={0.5,1} 并补缺失的键。
# 不动 keyboard_position、floating_position 等运行时位置，也不动在 Decky 界面里改过的开关。
# 返回 0=无需改；10=已改（改动说明打印到 stdout）；其他=出错
ensure_controls() {
  python3 - "$CTRL_ASSET" "$CTRL_JSON" <<'PY_CTRL'
import json, os, sys
asset_path, dst = sys.argv[1], sys.argv[2]
try:
    base = json.load(open(asset_path, encoding="utf-8"))
except Exception as e:
    print("读不了基准 %s: %s" % (asset_path, e)); sys.exit(2)
want = {"x": 0.5, "y": 1}
if not os.path.exists(dst):
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    with open(dst, "w", encoding="utf-8") as f: json.dump(base, f, ensure_ascii=False)
    print("新建 controls.json（基准值）"); sys.exit(10)
changed = []
try:
    cur = json.load(open(dst, encoding="utf-8"))
    if not isinstance(cur, dict): raise ValueError("不是 JSON 对象")
except Exception as e:
    cur = dict(base); changed.append("原文件损坏(%s)，按基准重建" % e)
if cur.get("gamepad_keyboard_position") != want:
    changed.append("gamepad_keyboard_position %s → %s" % (json.dumps(cur.get("gamepad_keyboard_position")), json.dumps(want)))
    cur["gamepad_keyboard_position"] = want
for k, v in base.items():
    if k not in cur:
        cur[k] = v; changed.append("补上缺失键 %s" % k)
if not changed: sys.exit(0)
tmp = dst + ".deploy-tmp"
with open(tmp, "w", encoding="utf-8") as f: json.dump(cur, f, ensure_ascii=False)
os.replace(tmp, dst)
print("; ".join(changed)); sys.exit(10)
PY_CTRL
}

check_all() {
  FAIL=0; WARN=0
  local v c h im wc wim ni pv ph

  echo "  [A] 微信输入法 fcitx5-wetype（桌面模式）"
  if flatpak info "$VAPP" >/dev/null 2>&1; then ok "Flatpak Fcitx5 应用已安装"; else bad "未装 Flatpak Fcitx5：flatpak install --system flathub org.fcitx.Fcitx5"; fi
  [ -s "$HOME/.local/lib/fcitx5/libfcitx5-wetype.so" ] && ok "引擎 ~/.local/lib/fcitx5/libfcitx5-wetype.so" || bad "缺 ~/.local/lib/fcitx5/libfcitx5-wetype.so（payload 未解包？）"
  [ -x "$HOME/.local/bin/wetype-ime-engine" ] && [ -x "$HOME/.local/bin/wetype-cloud" ] && ok "包装脚本 wetype-ime-engine / wetype-cloud / wetype-demo" || bad "缺 ~/.local/bin/wetype-* 包装脚本"
  wim="$FCITX_HOME/data/fcitx5/inputmethod/wetype-im.conf"
  grep -qx 'Icon=wetype-official' "$wim" 2>/dev/null && ok "微信输入法图标 Icon=wetype-official" || bad "wetype-im.conf 的 Icon 不是 wetype-official（当前: $(grep '^Icon=' "$wim" 2>/dev/null || echo 读不到)）"
  ni=0
  for p in "$HOME"/.local/share/icons/hicolor/*/apps/wetype-official.png; do [ -s "$p" ] && ni=$((ni+1)); done
  [ "$ni" -eq 10 ] && ok "图标文件 wetype-official.png（10 个尺寸）+ wetype-ime.png" || bad "wetype-official.png 只有 $ni/10 个尺寸"
  [ -s "$HOME/.local/share/icons/hicolor/256x256/apps/wetype-ime.png" ] || bad "缺旧图标 wetype-ime.png（回滚 Icon=fcitx-pinyin 时用）"
  wc="$FCITX_CFG/conf/wetype.conf"
  if grep -qx 'VoiceInputGlobal=True' "$wc" 2>/dev/null && grep -qx '0=Control_R' "$wc" 2>/dev/null; then ok "微信语音：右 Ctrl 触发 + 英文键盘下也可用"; else bad "wetype.conf 不符（应 [VoiceInputKey] 0=Control_R 且 VoiceInputGlobal=True）"; fi
  im=""
  command -v kreadconfig6 >/dev/null 2>&1 && im="$(kreadconfig6 --file kwinrc --group Wayland --key InputMethod 2>/dev/null || true)"
  case "$im" in
    *org.fcitx.Fcitx5.desktop) ok "kwinrc [Wayland] InputMethod → org.fcitx.Fcitx5.desktop" ;;
    "") warn "读不到 kwinrc 的 InputMethod（没有 KDE 会话？）" ;;
    *) bad "kwinrc InputMethod 指向异常: $im" ;;
  esac
  systemctl --user is-enabled --quiet wetype-clipboard.service 2>/dev/null && systemctl --user is-active --quiet wetype-clipboard.service 2>/dev/null && ok "wetype-clipboard.service 已启用且运行" || bad "wetype-clipboard.service 未启用或没在运行"
  if grep -q '^Hidden=true' "$HOME/.config/autostart/org.fcitx.Fcitx5.desktop" 2>/dev/null && grep -q '^Hidden=true' "$HOME/.config/autostart/ibus.desktop" 2>/dev/null; then ok "autostart 里 fcitx5/ibus 系统自启已屏蔽（Hidden=true）"; else warn "autostart 的 fcitx5/ibus 未全部 Hidden=true"; fi
  grep -q '^XMODIFIERS=@im=fcitx5' "$HOME/.config/environment.d/fcitx5.conf" 2>/dev/null && ok "environment.d：XMODIFIERS=@im=fcitx5" || bad "~/.config/environment.d/fcitx5.conf 缺 XMODIFIERS=@im=fcitx5"

  echo "  [B] Vinput 2.4.2 语音（用户级 Flatpak，固定版本）"
  v="$(flatpak info --user --show-commit "$VINPUT_REF" 2>/dev/null || true)"
  if [ "$v" = "$VINPUT_COMMIT" ]; then ok "Vinput 2.4.2（commit ${VINPUT_COMMIT:0:8}）"; else bad "Vinput 版本不对：当前 ${v:-未安装}，应为 865a6021…（被自动升级就跑 ./restore.sh 回滚）"; fi
  flatpak mask --user 2>/dev/null | grep -qF "$VINPUT_REF" && ok "用户级 flatpak mask（禁止更新该 runtime）" || bad "缺用户级 mask：flatpak mask --user $VINPUT_REF"
  flatpak pin --user 2>/dev/null | grep -qF "$VINPUT_REF" && ok "用户级 flatpak pin（防自动清理）" || bad "缺用户级 pin：flatpak pin --user $VINPUT_REF"
  if awk '/^\[/{tk=($0=="[TriggerKey]")} tk && $0=="0=Alt_L"{f=1} END{exit !f}' "$FCITX_CFG/conf/vinput.conf" 2>/dev/null; then ok "Vinput 听写键：左 Alt（[TriggerKey] 0=Alt_L）"; else bad "vinput.conf 的 [TriggerKey] 不是 0=Alt_L"; fi
  if python3 -c 'import json,sys
c=json.load(open(sys.argv[1])); a=c["asr"]; p=a["providers"][0]
sys.exit(0 if (a.get("active_provider")=="sherpa-onnx" and p.get("type")=="local" and p.get("model")=="model.sherpa-onnx.x-asr-zipformer-transducer-zh-en-punct-int8" and a.get("vad",{}).get("enabled") is False) else 1)' "$VINPUT_CFG" 2>/dev/null; then ok "Vinput 配置：本地 sherpa-onnx 中英 int8 模型、VAD 关闭"; else bad "Vinput config.json 与备份不符（模型/VAD 设置）"; fi
  if [ -s "$VINPUT_MODEL_DIR/encoder-epoch-99-avg-1.int8.onnx" ] && [ -s "$VINPUT_MODEL_DIR/joiner-epoch-99-avg-1.int8.onnx" ] && [ -s "$VINPUT_MODEL_DIR/decoder-epoch-99-avg-1.onnx" ] && [ -s "$VINPUT_MODEL_DIR/vinput-model.json" ]; then ok "识别模型就位（$(du -sh "$VINPUT_MODEL_DIR" 2>/dev/null | cut -f1)）"; else bad "缺识别模型：$VINPUT_MODEL_DIR（跑 ./restore.sh 从备份解出）"; fi
  systemctl --user is-enabled --quiet vinput-daemon.service 2>/dev/null && systemctl --user is-active --quiet vinput-daemon.service 2>/dev/null && ok "vinput-daemon.service 已启用且运行" || bad "vinput-daemon.service 未启用或没在运行"
  busctl --user --timeout=3s call org.fcitx.Vinput /org/fcitx/Vinput org.fcitx.Vinput.Service GetStatus >/dev/null 2>&1 && ok "D-Bus 名 org.fcitx.Vinput 在线（GetStatus 有响应）" || bad "D-Bus 名 org.fcitx.Vinput 无响应（水滴会报 The name is not available）"
  if vinput_ready; then ok "识别后端已就绪（本地模型加载完成，可离线识别）"; else warn "识别后端尚未就绪（可能刚启动还在加载模型；稍后试一次语音，或看 systemctl --user status vinput-daemon.service）"; fi

  echo "  [C] 水滴语音桌面版 0.1.116（KDE 桌面悬浮麦克风）"
  [ -x "$WATERDROP_DESKTOP/桌面启动.sh" ] && ok "程序目录 ~/.local/share/vinput-global-mic/0.1.116" || bad "水滴桌面版本体没装（跑 ./restore.sh 会从包内安装器自动装）"
  [ -f "$HOME/.local/share/applications/waterdrop-voice-input.desktop" ] && ok "应用菜单入口 waterdrop-voice-input.desktop" || warn "缺应用菜单入口（桌面版本体安装时生成；重装本体可补）"
  if [ -f "$HOME/.config/autostart/waterdrop-voice-input.desktop" ] && grep -q '0.1.116/桌面启动.sh' "$HOME/.config/autostart/waterdrop-voice-input.desktop"; then ok "登录自启 ~/.config/autostart/waterdrop-voice-input.desktop"; else bad "缺桌面版自启文件 ~/.config/autostart/waterdrop-voice-input.desktop"; fi
  [ -f "$HOME/.config/vinput-global-mic/recording.json" ] && ok "桌面版偏好 ~/.config/vinput-global-mic/recording.json" || warn "缺 recording.json（首次启动会用默认值）"
  if pgrep -f 'vinput-global-mic/0\.1\.116' >/dev/null 2>&1; then info "桌面版进程当前在跑"; else info "桌面版进程当前没跑（重登后自启，或应用菜单里点「水滴语音输入」）"; fi

  echo "  [D] 水滴 Decky 插件 0.3.87（游戏模式）"
  if [ -f "$PLUGIN_DIR/plugin.json" ]; then
    pv="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("version",""))' "$PLUGIN_DIR/plugin.json" 2>/dev/null || true)"
    [ "$pv" = "0.3.87" ] && ok "插件版本 0.3.87" || warn "插件版本是 ${pv:-未知}（本备份按 0.3.87 制作）"
    ph="$(sha256sum "$PLUGIN_DIR/main.py" 2>/dev/null | cut -d' ' -f1)"
    if [ "$ph" = "$DK_PATCHED_SHA" ]; then ok "main.py 含 STEAM_GAME=769 补丁（桌面开 Steam 不再多冒一个浮窗）"
    elif [ "$ph" = "$DK_ORIG_SHA" ]; then bad "main.py 是原版、补丁丢了（跑 ./restore.sh 自动打回）"
    else bad "main.py 既不是 0.3.87 原版也不是补丁版（插件更新/重装过？按 README「插件升级后」手工重打）"; fi
  else
    bad "没装 Decky 插件（跑 ./restore.sh 会从包内安装器自动装 0.3.87，前提是 Decky Loader 已装）"
  fi
  if gamepad_ok; then
    ok "controls.json：手柄触字键盘贴底居中 {x:0.5,y:1}"
    kv="$(python3 -c 'import json,sys; k=json.load(open(sys.argv[1])).get("keyboard_position"); print(json.dumps(k) if k is not None else "")' "$CTRL_JSON" 2>/dev/null || true)"
    [ -n "$kv" ] && info "桌面模式键盘位置：现役自定义值 $kv（部署不改它；基准里是 null=默认位置）"
  else bad "controls.json 缺或 gamepad_keyboard_position 不是 {x:0.5,y:1}（跑 ./restore.sh 校正）"; fi
  systemctl is-active --quiet plugin_loader.service 2>/dev/null && ok "Decky Loader（plugin_loader.service）运行中" || bad "plugin_loader.service 没在运行（Decky Loader 没装或没启动）"
}

summary() {
  echo
  if [ "$FAIL" -eq 0 ]; then echo "校验通过：0 项失败，$WARN 项提醒"; else echo "校验未通过：$FAIL 项失败，$WARN 项提醒"; fi
}

say "[1/9] 校验部署包完整性"
verify_checksums || { echo "✗ 部署包不完整，已停止（未写入任何文件）"; exit 1; }

if [ "$DRY" = 1 ]; then
  say "[1/1] 只读预演 + 对照当前状态（不写入任何文件）"
else
  [ "$(id -u)" != "0" ] || { echo "✗ 不要用 sudo/root 跑本脚本；用普通用户（deck）跑（只有需要重启 Decky 时才弹 pkexec 密码框）"; exit 1; }
fi

say "[2/9] 环境与依赖检查"
ENV_FAIL=0
arch="$(uname -m)"
if [ "$arch" = x86_64 ]; then ok "架构 x86_64"; else bad "架构 $arch 不是 x86_64（本套件只适配 Steam Deck / x86_64）"; ENV_FAIL=1; fi
missing_cmd=""
for c in flatpak systemctl busctl python3 sha256sum tar; do command -v "$c" >/dev/null 2>&1 || missing_cmd="$missing_cmd $c"; done
if [ -z "$missing_cmd" ]; then ok "基础命令就绪（flatpak/systemctl/busctl/python3/sha256sum/tar）"; else bad "缺少命令:$missing_cmd"; ENV_FAIL=1; fi
for c in kwriteconfig6 kreadconfig6 qdbus6 pkexec; do command -v "$c" >/dev/null 2>&1 || warn "缺命令 $c（用到它的步骤会跳过或需手动）"; done
if flatpak info "$VAPP" >/dev/null 2>&1; then
  ok "Flatpak 应用 org.fcitx.Fcitx5 已装"
else
  bad "缺 Flatpak 应用 org.fcitx.Fcitx5（系统级；换新机要先联网装一次，官方 Flathub）："
  echo "      flatpak remote-add --if-not-exists --system flathub https://flathub.org/repo/flathub.flatpakrepo"
  echo "      flatpak install --system flathub org.fcitx.Fcitx5"
  echo "      装好后重跑本脚本（本步失败时不会写入任何文件）"
  ENV_FAIL=1
fi
if systemctl --user show-environment >/dev/null 2>&1; then ok "用户级 systemd 可用"; else bad "连不上用户级 systemd：请在桌面模式 KDE 的 Konsole 里用普通用户（deck）跑，别用 sudo"; ENV_FAIL=1; fi
led_mod="$(systemctl show plugin_loader.service --property=LoadState --value 2>/dev/null || true)"
if [ "$led_mod" != "not-found" ] && [ -d "$HOME/homebrew/plugins" ]; then
  HAS_DECKY=1; ok "Decky Loader 已装（plugin_loader.service 存在，~/homebrew/plugins 在）"
else
  HAS_DECKY=0
  warn "未装 Decky Loader：第 3、7 步的 Decky 部分会跳过，其余照装。要游戏模式插件的话，先在桌面模式跑 Decky 官方安装器（decky.xyz，选 release 稳定版），装完重跑本脚本即可补上"
fi
case "${XDG_CURRENT_DESKTOP:-}" in
  *KDE*|*kde*) ok "当前是 KDE 会话" ;;
  "") info "环境里没有 XDG_CURRENT_DESKTOP（从后台/SSH 跑）：kwinrc 照写，Fcitx5 重载可能不生效" ;;
  *) warn "当前不是 KDE 会话（XDG_CURRENT_DESKTOP=$XDG_CURRENT_DESKTOP）：请到桌面模式的 Konsole 里跑" ;;
esac
avail_kb="$(df -Pk "$HOME" | awk 'NR==2{print $4}')"
if [ "${avail_kb:-0}" -ge 1572864 ]; then
  ok "$HOME 可用 $(awk -v k="$avail_kb" 'BEGIN{printf "%.1f", k/1048576}') GB"
else
  warn "$HOME 只剩 $(awk -v k="${avail_kb:-0}" 'BEGIN{printf "%.1f", k/1048576}') GB：首次安装（约 0.7 GB）可能不够"
  [ "$DRY" = 0 ] && ENV_FAIL=1
fi
if [ "$ENV_FAIL" = 1 ]; then
  if [ "$DRY" = 0 ]; then echo; echo "✗ 依赖不全，已停止（未写入任何文件）。按上面提示补齐后再跑。"; exit 1; fi
fi

say "[3/9] 补装本体（只缺才装）：水滴桌面版 KDE 0.1.116 + Decky 插件 0.3.87，用包内官方安装器"
if [ -x "$WATERDROP_DESKTOP/桌面启动.sh" ] && [ -f "$WATERDROP_DESKTOP/mic.py" ]; then
  ok "水滴桌面版 0.1.116 已在（~/.local/share/vinput-global-mic/0.1.116），跳过"
elif [ "$DRY" = 1 ]; then
  plan "用包内安装器 components/水滴语音和触字键盘/install.py 装桌面版 0.1.116（约 57 MB）+ 应用菜单/桌面快捷方式"
else
  if ensure_installer; then
    info "装水滴桌面版 0.1.116（包内官方安装器 --no-gui --no-launch）…"
    if python3 "$WD_INSTALLER_DIR/components/水滴语音和触字键盘/install.py" --no-gui --no-launch >/tmp/waterdrop-kde-install.log 2>&1; then
      if [ -x "$WATERDROP_DESKTOP/桌面启动.sh" ]; then ok "桌面版 0.1.116 已装好"; else bad "安装器跑完但没找到 $WATERDROP_DESKTOP"; fi
    else
      bad "桌面版安装失败，日志末尾："
      tail -n 6 /tmp/waterdrop-kde-install.log | sed 's/^/      /'
    fi
  fi
fi
if [ "$HAS_DECKY" != 1 ]; then
  warn "没有 Decky Loader：跳过插件本体、补丁与重启"
elif [ -f "$PLUGIN_DIR/plugin.json" ]; then
  ok "Decky 插件目录已在（~/homebrew/plugins/水滴语音输入插件版），跳过本体安装"
elif [ "$DRY" = 1 ]; then
  plan "用包内安装器 components/install-decky-plugin.py 装插件 0.3.87（约 74 MB）到 ~/homebrew/plugins（该目录属 root，会弹系统密码框）"
else
  if ensure_installer; then
    info "装 Decky 插件 0.3.87（包内官方安装器 install-decky-plugin.py）…"
    WD_OK=0
    if [ -w "$HOME/homebrew/plugins" ]; then
      python3 "$WD_INSTALLER_DIR/components/install-decky-plugin.py" "$HOME" && WD_OK=1
    elif command -v pkexec >/dev/null 2>&1; then
      info "~/homebrew/plugins 需要管理员权限 → 屏幕会弹密码框，请输入 Steam Deck 密码"
      pkexec /usr/bin/python3 "$WD_INSTALLER_DIR/components/install-decky-plugin.py" "$HOME" && WD_OK=1
    fi
    if [ "$WD_OK" = 1 ] && [ -f "$PLUGIN_DIR/plugin.json" ]; then
      ok "Decky 插件 0.3.87 本体已装好（第 7 步打补丁、重启 Decky）"; RESTART_DECKY=1
    else
      bad "Decky 插件本体没装成/被取消（重跑本脚本可再试）"
    fi
  fi
fi

say "[4/9] 备份现有配置，写入运行时与配置（payload.tar.gz）"
if [ "$DRY" = 1 ]; then
  plan "逐个文件比对 payload 与现役：只覆盖与包内不同的配置（覆盖前旧文件先存到 ~/Backups/deploy-snapshots/<时间>/）；运行时/状态目录（.local/state、.local/share/wetype-ime、.local/lib/wetype-ime、.local/lib/fcitx5、.local/share/vtype-linux、pydeps）只补缺不覆盖"
else
  STAGE_DIR="$(mktemp -d /tmp/wetype-payload.XXXXXX)" || { echo "✗ 建临时目录失败"; exit 1; }
  tar -xzpf "$PAYLOAD" -C "$STAGE_DIR" || { echo "✗ 解包失败（磁盘满了？）"; exit 1; }
  if [ "$HOME" != "/home/deck" ]; then
    while IFS= read -r -d '' f; do sed -i "s|/home/deck|$HOME|g" "$f"; done \
      < <(grep -rIlZ '/home/deck' "$STAGE_DIR" 2>/dev/null)
  fi
  TO_COPY=(); PRESKIP=0
  while IFS= read -r -d '' f; do
    rel="${f#"$STAGE_DIR"/}"
    dst="$HOME/$rel"
    if [ -e "$dst" ] || [ -L "$dst" ]; then
      same_entry "$f" "$dst" && continue
      if is_preserve "$rel"; then PRESKIP=$((PRESKIP+1)); continue; fi
      if ! backup_existing "$dst" "$rel"; then echo "✗ 备份 $rel 失败，已停止"; exit 1; fi
    fi
    TO_COPY+=("$rel")
  done < <(find "$STAGE_DIR" \( -type f -o -type l \) -print0)
  CHANGED=${#TO_COPY[@]}
  if [ "$CHANGED" -eq 0 ]; then
    ok "配置与运行时和包内一致，无需写入（未覆盖任何文件）"
  else
    if [ "$BACKED" -gt 0 ]; then info "已把 $BACKED 个即将被覆盖的旧文件备份到 $SNAP_DIR"; else info "新增 $CHANGED 个文件（没有旧文件被覆盖）"; fi
    for rel in "${TO_COPY[@]}"; do
      mkdir -p -- "$(dirname -- "$HOME/$rel")" || { echo "✗ 建目录失败: $rel"; exit 1; }
      cp -a -- "$STAGE_DIR/$rel" "$HOME/$rel" || { echo "✗ 写入失败: $rel"; exit 1; }
    done
    PAYLOAD_CHANGED=1; FCITX_RELOAD=1
    ok "已写入/更新 $CHANGED 个文件：微信输入法运行时与配置、图标、Vinput 偏好、水滴桌面版自启与偏好等"
  fi
  [ "$PRESKIP" -gt 0 ] && info "保留现役的运行时/状态文件 $PRESKIP 个（与包内版本不同，不覆盖；要还原可删掉该文件后重跑）"
  chmod +x "$HOME/.local/bin/wetype-cloud" "$HOME/.local/bin/wetype-demo" "$HOME/.local/bin/wetype-ime-engine" 2>/dev/null || true
  chmod +x "$HOME/.local/lib/wetype-ime/arm64/qemu-aarch64-static" "$HOME/.local/lib/wetype-ime/arm64/wetype-harness" 2>/dev/null || true
  chmod +x "$HOME/.config/autostart/waterdrop-voice-input.desktop" 2>/dev/null || true
fi

say "[5/9] KWin：Wayland 输入法前端指向 Fcitx5"
if command -v kwriteconfig6 >/dev/null 2>&1 && command -v kreadconfig6 >/dev/null 2>&1; then
  IM_DESKTOP=""
  for p in /var/lib/flatpak/exports/share/applications/org.fcitx.Fcitx5.desktop \
           "$HOME/.local/share/flatpak/exports/share/applications/org.fcitx.Fcitx5.desktop"; do
    [ -f "$p" ] && IM_DESKTOP="$p" && break
  done
  if [ -z "$IM_DESKTOP" ]; then
    warn "找不到 org.fcitx.Fcitx5.desktop（Flatpak 应用没装好？），跳过 kwinrc"
  else
    cur="$(kreadconfig6 --file kwinrc --group Wayland --key InputMethod 2>/dev/null || true)"
    vk="$(kreadconfig6 --file kwinrc --group Wayland --key VirtualKeyboardMode 2>/dev/null || true)"
    case "$cur" in
      *org.fcitx.Fcitx5.desktop)
        if [ "$vk" = "1" ]; then ok "kwinrc 已设好（InputMethod→org.fcitx.Fcitx5.desktop，VirtualKeyboardMode=1）"
        elif [ "$DRY" = 1 ]; then plan "补写 kwinrc [Wayland] VirtualKeyboardMode=1"
        elif kwriteconfig6 --file kwinrc --group Wayland --key VirtualKeyboardMode 1; then ok "已补写 kwinrc VirtualKeyboardMode=1"
        else bad "写 kwinrc VirtualKeyboardMode 失败"; fi ;;
      *)
        if [ "$DRY" = 1 ]; then plan "写 kwinrc [Wayland] InputMethod=$IM_DESKTOP、VirtualKeyboardMode=1"
        elif kwriteconfig6 --file kwinrc --group Wayland --key 'InputMethod[$e]' "$IM_DESKTOP" &&
             kwriteconfig6 --file kwinrc --group Wayland --key VirtualKeyboardMode 1; then
          ok "已写入 kwinrc：InputMethod=$IM_DESKTOP，VirtualKeyboardMode=1"
        else bad "写 kwinrc 失败"; fi ;;
    esac
  fi
else
  warn "kwriteconfig6/kreadconfig6 不在 PATH（KDE 工具缺失？）→ 手动：系统设置 → 虚拟键盘 → Fcitx 5"
fi

say "[6/9] Vinput 2.4.2：固定版本 Flatpak + 离线模型 + 登录自启"
have="$(flatpak info --user --show-commit "$VINPUT_REF" 2>/dev/null || true)"
if [ "$have" = "$VINPUT_COMMIT" ]; then
  ok "已是 Vinput 2.4.2（commit ${VINPUT_COMMIT:0:8}），不重装"
elif [ "$DRY" = 1 ]; then
  plan "用 assets/Vinput-full-x86_64.flatpak 装/回滚 Vinput 2.4.2（当前: ${have:-未安装}）"
else
  info "安装/回滚 Vinput 2.4.2（当前: ${have:-未安装}），来源 assets/Vinput-full-x86_64.flatpak"
  if flatpak info --user org.fcitx.Fcitx5.Addon.Vinput >/dev/null 2>&1; then
    flatpak install --user --reinstall --bundle --no-deps --no-related -y "$BUNDLE" 2>&1 | sed 's/^/      /'
  else
    flatpak install --user --bundle --no-deps --no-related -y "$BUNDLE" 2>&1 | sed 's/^/      /'
  fi
  have="$(flatpak info --user --show-commit "$VINPUT_REF" 2>/dev/null || true)"
  if [ "$have" = "$VINPUT_COMMIT" ]; then ok "已装好 2.4.2（commit ${VINPUT_COMMIT:0:8}）"; else bad "Vinput commit 仍是 ${have:-无}，看上面 flatpak 输出"; fi
  VINPUT_TOUCHED=1
fi
if flatpak mask --user 2>/dev/null | grep -qF "$VINPUT_REF"; then
  ok "用户级 mask 已在（Discover/flatpak 不会把它升到 3.x）"
elif [ "$DRY" = 1 ]; then
  plan "flatpak mask --user $VINPUT_REF"
elif flatpak mask --user "$VINPUT_REF"; then ok "已加 flatpak mask --user（锁 2.4.2）"
else bad "加 flatpak mask 失败"; fi
if flatpak pin --user 2>/dev/null | grep -qF "$VINPUT_REF"; then
  ok "用户级 pin 已在"
elif [ "$DRY" = 1 ]; then
  plan "flatpak pin --user $VINPUT_REF"
elif flatpak pin --user "$VINPUT_REF"; then ok "已加 flatpak pin --user（防自动清理）"
else bad "加 flatpak pin 失败"; fi
if [ -s "$VINPUT_MODEL_DIR/encoder-epoch-99-avg-1.int8.onnx" ] && [ -s "$VINPUT_MODEL_DIR/joiner-epoch-99-avg-1.int8.onnx" ] && [ -s "$VINPUT_MODEL_DIR/decoder-epoch-99-avg-1.onnx" ] && [ -s "$VINPUT_MODEL_DIR/vinput-model.json" ]; then
  ok "识别模型已在（$(du -sh "$VINPUT_MODEL_DIR" | cut -f1)），不覆盖"
elif [ "$DRY" = 1 ]; then
  plan "从包内解压识别模型（压缩 133 MB → 168 MB）到 ~/.var/app/org.fcitx.Fcitx5/data/vinput/"
else
  info "解压识别模型（压缩 133 MB → 约 168 MB）到 ~/.var/app/org.fcitx.Fcitx5/data/vinput/ …"
  mkdir -p "$FCITX_HOME/data"
  tar -xzpf "$MODEL_TAR" -C "$FCITX_HOME/data"
  if [ -s "$VINPUT_MODEL_DIR/encoder-epoch-99-avg-1.int8.onnx" ]; then ok "模型就位（$(du -sh "$VINPUT_MODEL_DIR" | cut -f1)）"; MODEL_NEW=1; else bad "模型解压后仍找不到 $VINPUT_MODEL_DIR"; fi
fi
if [ "$DRY" = 1 ]; then
  systemctl --user is-enabled --quiet vinput-daemon.service 2>/dev/null && ok "vinput-daemon.service 已设登录自启" || plan "systemctl --user enable vinput-daemon.service（第 8 步 Fcitx5 重载之后才启动它）"
else
  systemctl --user daemon-reload 2>/dev/null || true
  if systemctl --user is-enabled --quiet vinput-daemon.service 2>/dev/null; then ok "vinput-daemon.service 已设登录自启"
  elif systemctl --user enable vinput-daemon.service >/dev/null 2>&1; then ok "vinput-daemon.service 已设登录自启"
  else warn "vinput-daemon.service 设自启失败（systemctl --user enable vinput-daemon.service）"; fi
fi

say "[7/9] 水滴 Decky 插件 0.3.87：main.py 补丁 + controls.json"
if [ "$HAS_DECKY" != 1 ]; then
  warn "未装 Decky Loader：跳过插件补丁与重启（装好 Decky 后重跑本脚本即可补上）"
else
  if [ -f "$PLUGIN_DIR/main.py" ]; then
    h="$(sha256sum "$PLUGIN_DIR/main.py" | cut -d' ' -f1)"
    if [ "$h" = "$DK_PATCHED_SHA" ]; then
      ok "main.py 已是补丁版（排除 STEAM_GAME=769）"
    elif [ "$h" = "$DK_ORIG_SHA" ]; then
      if [ "$DRY" = 1 ]; then
        plan "把 main.py 换成补丁版（旧文件先备份），第 7 步末尾会重启 Decky"
      else
        backup_existing "$PLUGIN_DIR/main.py" "homebrew/plugins/水滴语音输入插件版/main.py" >/dev/null 2>&1 || true
        if cp -- "$DK_PATCHED" "$PLUGIN_DIR/main.py"; then
          h2="$(sha256sum "$PLUGIN_DIR/main.py" | cut -d' ' -f1)"
          if [ "$h2" = "$DK_PATCHED_SHA" ]; then ok "已把 main.py 换成补丁版（旧版备份在 $SNAP_DIR/）"; RESTART_DECKY=1
          else bad "main.py 拷过去后哈希不对"; fi
        else bad "写不进 $PLUGIN_DIR/main.py（权限？手动: pkexec cp \"$DK_PATCHED\" \"$PLUGIN_DIR/main.py\"）"; fi
      fi
    else
      warn "main.py 既不是 0.3.87 原版也不是补丁版（插件升级或被改过），没动它。按 README「插件升级后重打补丁」处理"
    fi
  else
    if [ "$DRY" = 1 ]; then plan "第 3 步装好插件本体后，把 main.py 换成补丁版并重启 Decky"
    else bad "没找到插件目录 $PLUGIN_DIR（第 3 步没装成？）"; fi
  fi
  if [ "$DRY" = 1 ]; then
    if gamepad_ok; then ok "controls.json：手柄触字键盘位置已是 {x:0.5,y:1}，缺的键会从基准补上"
    else plan "把 controls.json 的 gamepad_keyboard_position 校正为 {x:0.5,y:1}（只改这项 + 补缺失键，不动桌面键盘位置和其他开关）"; fi
  elif ctrl_out="$(ensure_controls)"; then
    ok "controls.json 已对（手柄键盘 {x:0.5,y:1} 在；桌面位置和其他开关保持现状）"
  elif [ "$?" = 10 ]; then
    CTRL_CHANGED=1; RESTART_DECKY=1; ok "controls.json 已校正：$ctrl_out"
  else
    bad "controls.json 读写失败（$ctrl_out）"
  fi
  if [ "$DRY" = 1 ]; then
    plan "若上面有补丁/设置改动或新装插件：pkexec systemctl restart plugin_loader.service（屏幕弹系统密码框）"
  elif [ "$RESTART_DECKY" = 1 ]; then
    info "重启 Decky 插件加载服务（屏幕弹系统密码框，请输入 Steam Deck 密码）…"
    if command -v pkexec >/dev/null 2>&1 && pkexec systemctl restart plugin_loader.service; then
      ok "plugin_loader.service 已重启，插件重新加载"
    else
      bad "重启失败或被取消；稍后手动: pkexec systemctl restart plugin_loader.service"
    fi
  else
    ok "Decky 无需重启（补丁与设置都已在位）"
  fi
fi

say "[8/9] 启用剪贴板服务，重载 Fcitx5（有需要时），启动/核对 Vinput 守护"
if [ "$DRY" = 1 ]; then
  if systemctl --user is-enabled --quiet wetype-clipboard.service 2>/dev/null && systemctl --user is-active --quiet wetype-clipboard.service 2>/dev/null; then
    ok "wetype-clipboard.service 已在运行"
  else
    plan "systemctl --user enable --now wetype-clipboard.service"
  fi
  if [ "$FCITX_RELOAD" = 1 ] || [ "$VINPUT_TOUCHED" = 1 ] || ! pgrep -x fcitx5-bin >/dev/null 2>&1; then
    plan "重载 Fcitx5（flatpak kill 后由 KWin 拉起），随后重启 vinput-daemon.service 并等识别模型加载就绪"
  else
    ok "Fcitx5 运行中；若上面预演的动作没有改动，则不需要重载它"
  fi
else
  if systemctl --user is-enabled --quiet wetype-clipboard.service 2>/dev/null && systemctl --user is-active --quiet wetype-clipboard.service 2>/dev/null; then
    ok "wetype-clipboard.service 已在运行"
  else
    systemctl --user daemon-reload 2>/dev/null || true
    if systemctl --user enable --now wetype-clipboard.service >/dev/null 2>&1; then ok "wetype-clipboard.service 已启用并启动"
    else warn "wetype-clipboard.service 启用失败（重登后再试：systemctl --user enable --now wetype-clipboard.service）"; fi
  fi
  need_reload=0
  [ "$FCITX_RELOAD" = 1 ] && need_reload=1
  [ "$VINPUT_TOUCHED" = 1 ] && need_reload=1
  pgrep -x fcitx5-bin >/dev/null 2>&1 || need_reload=1
  if [ "$need_reload" = 1 ]; then
    info "重载 Fcitx5（flatpak kill，随后由 KWin 拉起）…"
    flatpak run --command=fcitx5-remote "$VAPP" -r >/dev/null 2>&1 || true
    timeout 6 flatpak kill "$VAPP" >/dev/null 2>&1 || true
    for _ in $(seq 1 15); do pgrep -x fcitx5-bin >/dev/null 2>&1 && break; sleep 1; done
    if ! pgrep -x fcitx5-bin >/dev/null 2>&1 && command -v qdbus6 >/dev/null 2>&1; then
      qdbus6 org.kde.KWin /VirtualKeyboard org.kde.kwin.VirtualKeyboard.forceActivate >/dev/null 2>&1 || true
      sleep 3
    fi
    IM="$(timeout 8 flatpak run --command=fcitx5-remote "$VAPP" -n 2>/dev/null || true)"
    if pgrep -x fcitx5-bin >/dev/null 2>&1; then ok "Fcitx5 已在运行${IM:+，当前输入法: $IM}"
    else warn "Fcitx5 进程没起来；注销重登一次"; fi
  else
    ok "Fcitx5 正在运行且配置无改动，不重载"
  fi
  daemon_restart=0
  [ "$need_reload" = 1 ] && daemon_restart=1
  [ "$MODEL_NEW" = 1 ] && daemon_restart=1
  systemctl --user is-active --quiet vinput-daemon.service 2>/dev/null || daemon_restart=1
  if [ "$daemon_restart" = 1 ]; then
    # vinput-daemon 跑在 org.fcitx.Fcitx5 沙箱里，会被上面的 flatpak kill 连带结束，所以放到这之后才启动
    sleep 1
    systemctl --user reset-failed vinput-daemon.service 2>/dev/null || true
    if systemctl --user restart vinput-daemon.service 2>&1 | sed 's/^/      /'; then
      info "vinput-daemon.service 已（重）启动，等识别后端就绪（最多 20 秒）…"
      for _ in $(seq 1 10); do vinput_ready && break; sleep 2; done
    else
      bad "vinput-daemon.service 启动失败，看: systemctl --user status vinput-daemon.service"
    fi
  else
    ok "vinput-daemon 已在运行，不重启"
  fi
fi

say "[9/9] 逐项自检"
if [ "$DRY" = 1 ]; then
  check_all
  summary
  echo
  echo "（只读预演结束：以上为当前状态；「→ 将」是把上面的预演动作真正执行时的计划）"
  [ "$FAIL" -eq 0 ] || exit 1
  exit 0
fi

check_all
summary
if [ "$FAIL" -ne 0 ]; then
  echo
  echo "== 部署跑完了，但上面有 $FAIL 项没通过（看 ✗）。修掉后可重跑本脚本（已对的项目自动跳过） =="
  [ "$SNAPSHOT_CREATED" = 1 ] && echo "本次覆盖前的旧文件备份在: $SNAP_DIR"
  exit 1
fi

cat <<DONE

== 部署完成 ==
$( [ "$SNAPSHOT_CREATED" = 1 ] && printf '本次覆盖前的旧文件备份在: %s\n' "$SNAP_DIR" )建议注销重登一次（或重启），让自启与环境变量全部生效，然后验证：
  1) 微信输入法：任意输入框打 nihao → 出现「你好」候选；右 Ctrl 触发微信语音
  2) Vinput 语音：左 Alt 触发听写 → 说话上屏（游戏模式里由水滴插件调用）
  3) 水滴桌面版：登录 KDE 后右下角出现悬浮麦克风（或应用菜单 → 工具 → 水滴语音输入）
  4) 水滴 Decky（游戏模式）：按「…」→ Decky →「水滴语音输入插件版」

注意：~/.local/state/wetype-ime/account 等同微信输入法设备凭据，本部署包请勿外传。
DONE
