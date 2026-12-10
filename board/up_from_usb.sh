mkdir -p /mnt/usb && mount /dev/sda1 /mnt/usb && cd /mnt/usb

# 2) 铺模块（只换模块，p4 不动）
bash flash-kernel-modules.sh gk6323v100c-6.18.67-mediabox_q7.tar.gz

# 3) 放固件
mkdir -p /lib/firmware/uwe5621ds
cp -a uwe5621ds/. /lib/firmware/uwe5621ds/

# 4) 装套件
cd GK6323V100C-6.18 && bash board/uwe5621/install.sh

# 5) 重启后验收
reboot
