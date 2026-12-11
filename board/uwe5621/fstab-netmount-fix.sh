#!/bin/sh
# 给 /etc/fstab 里的网络文件系统条目补齐"开机自动挂载"必需的选项。
#
# 症状（本板实测）：只用 Wi-Fi（不插网线）时，/etc/fstab 里的 NFS 开机挂不上，
#   登录后手工跑一次 `mount -a` 才好；插着网线时却正常。
# 原因：这类条目带 _netdev，systemd 会等到 network-online.target 才挂；
#   但本板 wlan0 的关联是 uwe5621-netup.service 在启动后期才促成的，
#   比早起的挂载尝试晚得多；手工 mount -a 发生在网络已好之后，所以一跑就成。
#
# 本脚本在**不改动其余列**的前提下，给每个网络文件系统条目的 options 补齐：
#   _netdev
#   nofail
#   x-systemd.mount-timeout=15
#   x-systemd.requires=uwe5621-netup.service
#   x-systemd.after=uwe5621-netup.service
# 让 systemd 生成的 mnt-*.mount 单元在"wlan0 已关联"之后再挂。
#
# 幂等：已有的选项不重复添加；改前自动备份；--check 只报告不改。
# 用法：
#   sudo sh fstab-netmount-fix.sh              # 就地修（先备份）
#   sudo sh fstab-netmount-fix.sh --check      # 只报告将要做的改动
#   sudo sh fstab-netmount-fix.sh --restore    # 从最近一次备份还原
set -eu

FSTAB="${FSTAB:-/etc/fstab}"
NETUP_UNIT="${UWE_NETUP_UNIT:-uwe5621-netup.service}"
FSTYPES="${UWE_FSTYPES:-nfs,nfs4,cifs,smb3,smbfs,fuse.sshfs}"
EXTRA="_netdev,nofail,x-systemd.mount-timeout=15,x-systemd.requires=$NETUP_UNIT,x-systemd.after=$NETUP_UNIT"
BACKUP_DIR="${UWE_FSTAB_BACKUP_DIR:-/root/fstab-netmount-backup}"

MODE=run
case "${1:-}" in
    --check)   MODE=check ;;
    --restore) MODE=restore ;;
    --help|-h)
        echo "用法: $0 [--check|--restore]"
        echo "  --check    只报告将要做的改动，不写文件"
        echo "  --restore  从最近一次备份还原 $FSTAB"
        exit 0 ;;
    "") ;;
    *) echo "未知参数：$1（用 --help）"; exit 2 ;;
esac

[ "$(id -u)" -eq 0 ] || { echo "需要 root：sudo sh $0"; exit 1; }
[ -r "$FSTAB" ] || { echo "读不到 $FSTAB"; exit 1; }

if [ "$MODE" = restore ]; then
    last=""
    if [ -d "$BACKUP_DIR" ]; then
        last="$(ls -1t "$BACKUP_DIR"/fstab.* 2>/dev/null | head -1 || true)"
    fi
    [ -n "$last" ] || { echo "没有可还原的备份（$BACKUP_DIR 为空）"; exit 1; }
    cat "$last" >"$FSTAB"
    echo "已从备份还原：$last -> $FSTAB"
    command -v systemctl >/dev/null 2>&1 && systemctl daemon-reload || true
    exit 0
fi

OUT="$(mktemp)"
trap 'rm -f "$OUT"' EXIT

# ---- 生成目标内容（其余行原样保留，只替换第 4 字段） ----
awk -v extra="$EXTRA" -v fstypes="$FSTYPES" '
BEGIN { n = split(extra, ex, ","); m = split(fstypes, ft, ",") }
function is_net(t,   i) { for (i = 1; i <= m; i++) if (t == ft[i]) return 1; return 0 }
function isws(c) { return (c == " " || c == "\t") }
{
    line = $0
    if (line ~ /^[ \t]*#/ || line ~ /^[ \t]*$/) { print line; next }
    if (NF < 4) { print line; next }
    if (!is_net($3)) { print line; next }

    # 定位第 4 个字段在原始行中的起止列（1-based）
    L = length(line); i = 1; cnt = 0; s = 0; e = 0
    while (i <= L && cnt < 4) {
        while (i <= L && isws(substr(line, i, 1))) i++
        if (i > L) break
        cnt++
        if (cnt == 4) {
            s = i
            while (i <= L && !isws(substr(line, i, 1))) i++
            e = i - 1
        } else {
            while (i <= L && !isws(substr(line, i, 1))) i++
        }
    }
    if (s == 0) { print line; next }

    opts = substr(line, s, e - s + 1)
    cnt2 = split(opts, o, ",")
    seen = "|"; kept = ""
    for (k = 1; k <= cnt2; k++) {
        v = o[k]
        if (v == "") continue
        key = v; sub(/=.*/, "", key)
        if (index(seen, "|" key "|") > 0) continue
        seen = seen key "|"
        kept = (kept == "" ? v : kept "," v)
    }
    for (k = 1; k <= n; k++) {
        v = ex[k]
        key = v; sub(/=.*/, "", key)
        if (index(seen, "|" key "|") > 0) continue
        seen = seen key "|"
        kept = (kept == "" ? v : kept "," v)
    }
    print substr(line, 1, s - 1) kept substr(line, e + 1)
}
' "$FSTAB" >"$OUT"

# ---- 有没有网络文件系统条目（没有就别做无谓的事） ----
if ! awk -v fstypes="$FSTYPES" '
BEGIN { m = split(fstypes, ft, ",") }
/^[ \t]*#/ { next }
NF >= 4 { for (i = 1; i <= m; i++) if ($3 == ft[i]) { found = 1; exit } }
END { exit(found ? 0 : 1) }
' "$FSTAB"; then
    echo "提示：$FSTAB 里没有网络文件系统条目（$FSTYPES），无需处理。"
    exit 0
fi

if [ "$MODE" = check ]; then
    echo "=== 将要做的改动（--check，不写文件）==="
    diff -u "$FSTAB" "$OUT" || true
    echo "=== 结束 ==="
    echo "去掉 --check 即就地修改（会先备份到 $BACKUP_DIR）。"
    exit 0
fi

# ---- 备份 + 就地写入 + 让 systemd 重读 ----
mkdir -p "$BACKUP_DIR"
bk="$BACKUP_DIR/fstab.$(date +%Y%m%d-%H%M%S)"
cp -a "$FSTAB" "$bk"
cat "$OUT" >"$FSTAB"
echo "已修改 $FSTAB（备份：$bk）"
echo "----- 改动后 -----"
diff -u "$bk" "$FSTAB" || true

if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload || true
    echo "已执行 systemctl daemon-reload（重新生成 mnt-*.mount 单元）"
fi

# 网络此刻若已就绪，顺手把人已经能挂的都挂上（幂等）
if command -v mount >/dev/null 2>&1; then
    echo "尝试挂载（网络未就绪时会失败，属正常；开机后由 netup 与 systemd 负责）"
    mount -a -t "$FSTYPES" 2>/dev/null && echo "  mount -a 完成" || echo "  mount -a 有失败项（网络未就绪时属正常）"
fi
