systemctl enable systemd-networkd-wait-online
systemctl restart systemd-networkd-wait-online
systemctl daemon-reload
mount -a