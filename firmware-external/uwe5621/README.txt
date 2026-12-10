# UWE5621DS 固件（不进 Image，随 rootfs 分发到 /lib/firmware/uwe5621ds/）

需要两个文件：

  wcnmodem.bin              主固件（约 947 KB，含 WCNE 头；少了 WCNE 头会握手失败）
  wifi_56630001_3ant.ini    射频校准（文件名中的 56630001 即芯片 ID）

来源：优先从本机原厂安卓固件提取，校准与本板天线一致，比通用发布包更稳：

  /vendor/etc/firmware/        （或 /system/etc/firmware/）

注意：目录名必须与驱动源码里的固件路径宏一致。CoreELEC 源把固件搜索根与
request_firmware 名都写死 /lib/firmware/unisoc/；本项目的
scripts/patch-uwe5621-mainline.py 第 5 组补丁会把它改回
/lib/firmware/uwe5621ds/，与本 rootfs 约定一致。放固件时不要放错目录名。

详见 ../drivers-external/README.uwe5621ds.md §4。
