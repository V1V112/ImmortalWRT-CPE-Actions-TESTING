# 光影猫二代的设备补丁

当前沿用 ImmortalWrt 的设备树、`kmod-photonicat-pm` 和 MCU 调速。如需追加此设备专用的 ImmortalWrt 源码树补丁，放入 `openwrt/`。

`wifi-init/openwrt/` 中的 WiFi 修复由构建菜单的 `enable_wifi_init_fix` 控制，默认启用。
手动运行 `stage-kernel-patches.sh` 时，可设置 `ENABLE_WIFI_INIT_FIX=false` 跳过该补丁。

补丁串行生成无线配置，并在热插拔添加 radio 后让 netifd 读取新配置。两块网卡
均生成可由 LuCI 管理的 radio。自动配置按 PCI 和 USB 硬件 ID 识别网卡，优先在
MT7922 上启用一个 5 GHz 热点。检测不到 MT7922 时，由 AIC8800 提供默认热点。
AIC8800 在双卡时仍可通过 LuCI 手动添加无线网络。

自动配置只迁移当前修复生成且未经修改的默认热点。已有的无线接口和用户修改的
配置予以保留。升级时仍会修正缺失或无效的国家代码，并把旧的 `6g` / `00` 组合
迁移到设备支持的首选频段。

cfg80211 在系统级应用监管域。无线配置中的第一个有效国家代码优先，其次是有效的
预配置或板级默认，最后使用 `CN`。hostapd 和内核使用同一个国家代码。
