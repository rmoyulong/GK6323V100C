#!/bin/bash
# 把本套件装到板子上：
#   脚本      -> /opt/uwe5621/
#   systemd   -> /etc/systemd/system/
#   dispatcher-> /etc/NetworkManager/dispatcher.d/
#   站点配置  -> /etc/uwe5621.conf
# 不重启机器、不重启 NetworkManager、不改路由；已有文件先备份。
set -u

ROOT="$(cd "$(dirname "$0")" && pwd)"
DEST=/opt/uwe5621
CONF=/etc/uwe5621.conf
BK="/root/uwe-setup-backup-$(date +%Y%m%d-%H%M%S)"
KR="$(uname -r)"

[ "$(id -u)" -eq 0 ] || { echo "请用 root 跑：sudo bash $0"; exit 1; }

echo "=== UWE5621DS 套件安装 ==="
echo "内核 : $KR"
echo "架构 : $(uname -m)"

echo "[1/6] 依赖检查"
missing=""
for c in iw modprobe depmod rfkill; do
    command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
done
for c in btattach bluetoothctl; do
    command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
done
if [ -n "$missing" ]; then
    echo "  缺依赖：$missing"
    echo "  Debian 系安装：sudo apt-get install -y iw bluez rfkill kmod"
    echo "  若 apt 卡在 IPv6 不可达，先写："
    echo "    echo 'Acquire::ForceIPv4 \"true\";' | sudo tee /etc/apt/apt.conf.d/99force-ipv4"
else
    echo "  依赖齐全"
fi

echo "[2/6] 检查模块与固件"
if [ -d "/lib/modules/$KR/extra/uwe5621" ]; then
    echo "  模块目录在位：/lib/modules/$KR/extra/uwe5621"
else
    echo "  警告：/lib/modules/$KR/extra/uwe5621 不存在"
    echo "        请先把 modules.tar.gz 解进 rootfs，release 必须等于 uname -r"
fi
for f in wcnmodem.bin wifi_56630001_3ant.ini; do
    if [ -f "/lib/firmware/uwe5621ds/$f" ]; then
        echo "  固件在位：/lib/firmware/uwe5621ds/$f"
    else
        echo "  警告：缺 /lib/firmware/uwe5621ds/$f（见 firmware-external/uwe5621/README.txt）"
    fi
done

echo "[3/6] 备份已有文件"
mkdir -p "$BK"
for f in "$CONF" /opt/uwe5621/load.sh /opt/uwe5621/bt-load.sh; do
    if [ -e "$f" ]; then cp -a "$f" "$BK/" 2>/dev/null || true; fi
done
echo "  备份目录：$BK"

echo "[4/6] 装脚本 -> $DEST"
mkdir -p "$DEST"
install -m 0755 "$ROOT"/load.sh "$ROOT"/bt-load.sh "$ROOT"/keepalive.sh \
    "$ROOT"/recover-wifi.sh "$ROOT"/wifi-guard.sh \
    "$ROOT"/diagnose.sh "$ROOT"/verify.sh "$ROOT"/apply-nm-profiles.sh \
    "$ROOT"/netup.sh "$ROOT"/install.sh "$DEST/"
install -m 0644 "$ROOT"/uwe5621.conf.example "$DEST/" 2>/dev/null || true

echo "[5/6] 装 systemd 单元与 NM dispatcher"
install -m 0644 "$ROOT"/systemd/uwe5621-wifi.service \
    "$ROOT"/systemd/uwe5621-bt.service \
    "$ROOT"/systemd/uwe5621-bt-retry.timer \
    "$ROOT"/systemd/uwe5621-keepalive.service \
    "$ROOT"/systemd/uwe5621-keepalive.timer \
    "$ROOT"/systemd/uwe5621-wifi-guard.service \
    "$ROOT"/systemd/uwe5621-netup.service \
    /etc/systemd/system/
systemctl daemon-reload
systemctl enable uwe5621-wifi.service uwe5621-bt.service bluetooth.service 2>&1 | tail -3
systemctl enable uwe5621-netup.service 2>&1 | tail -1

# 网络后端：本板 netplan 的 renderer 是 systemd-networkd，而 Debian 默认**不启用**它。
# 不启用的话，开机没人把 netplan 的配置落到接口上，症状就是
# "每次启动都要手工 netplan apply，无线才起来"。这里补一次 enable。
if [ -d /etc/netplan ] && command -v netplan >/dev/null 2>&1; then
    if systemctl is-enabled systemd-networkd.service >/dev/null 2>&1; then
        echo "  systemd-networkd.service 已是开机自启"
    else
        systemctl enable systemd-networkd.service >/dev/null 2>&1 \
            && echo "  已把 systemd-networkd.service 设为开机自启（此前未启用 —— 开机不生效的主因）" \
            || echo "  警告：enable systemd-networkd.service 失败，请手工执行"
    fi
else
    echo "  未发现 /etc/netplan，跳过网络后端检查"
fi
systemctl enable --now uwe5621-bt-retry.timer 2>&1 | tail -2
systemctl enable --now uwe5621-keepalive.timer 2>&1 | tail -2
systemctl disable uwe5621-wifi-guard.service 2>/dev/null || true

if [ -d /etc/NetworkManager/dispatcher.d ]; then
    install -m 0755 "$ROOT"/networkmanager/99-uwe5621-bt.sh \
        /etc/NetworkManager/dispatcher.d/99-uwe5621-bt.sh
    echo "  NM dispatcher 已装"
else
    echo "  无 /etc/NetworkManager/dispatcher.d，跳过 dispatcher（BT 由 bt.service 自身等 WiFi）"
fi

echo "[6/6] 站点配置"
if [ ! -f "$CONF" ]; then
    if [ -f "$ROOT/uwe5621.conf.example" ]; then
        install -m 0600 "$ROOT/uwe5621.conf.example" "$CONF"
    elif [ -f "$DEST/uwe5621.conf.example" ]; then
        install -m 0600 "$DEST/uwe5621.conf.example" "$CONF"
    fi
    echo "  已生成 $CONF —— 请立刻编辑"
else
    echo "  保留已有的 $CONF"
fi

for f in "$DEST"/*.sh /etc/NetworkManager/dispatcher.d/99-uwe5621-bt.sh; do
    if [ -f "$f" ]; then bash -n "$f" 2>/dev/null || echo "  语法告警：$f"; fi
done

echo
echo "=== 安装完成（未重启机器）==="
echo "下一步："
echo "  1) sudo nano $CONF"
echo "  2) sudo reboot"
echo "  3) sudo bash $DEST/verify.sh"
echo "备份：$BK"
