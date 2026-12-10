rm /etc/netplan/*
cp ./netplan/q7_*.yaml /etc/netplan/
chmod -Rf 400 /etc/netplan/
ls /etc/netplan/

bash /board/uwe5621/install.sh
#bash /board/uwe5621/verify.sh
sync

reboot