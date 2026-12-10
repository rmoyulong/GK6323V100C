
# 第 1 步：摘掉 wlan0，它的地址与路由一起消失，流量自动回到 eth0
sudo ip link set wlan0 down
ip -br a; ip route show
ping -c3 192.168.1.1

# 第 2 步：先修 apt 的 IPv6 不可达，再装缺的件
echo "Acquire::ForceIPv4 true;" | sudo tee /etc/apt/apt.conf.d/99force-ipv4
sudo apt-get update
sudo apt-get install -y wpasupplicant iw wireless-regdb rfkill bluez

# 第 3 步改完 netplan 后
sudo netplan apply

# 第 4 步：核实现状
iw dev wlan0 link
rfkill list
iw reg get
systemctl status wpa_supplicant netplan-wpa-wlan0 systemd-networkd NetworkManager --no-pager
journalctl -b --no-pager -u netplan-wpa-wlan0 -u wpa_supplicant -u systemd-networkd | tail -40


