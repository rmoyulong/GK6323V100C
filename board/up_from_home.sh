#apt install unzip zip tar -y

cd /home

rm -rf /usr/lib/modules/*
tar zxvfp /home/modules.tar.gz -C /usr

dd if=/dev/mmcblk0p4 of=kernel.bak.img bs=1M conv=fsync
dd if=kernel.img of=/dev/mmcblk0p4 bs=1M conv=fsync

sync