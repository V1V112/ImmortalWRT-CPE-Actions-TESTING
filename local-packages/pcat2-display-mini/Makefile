include $(TOPDIR)/rules.mk

PKG_NAME:=pcat2-display-mini
PKG_RELEASE:=5

PKG_SOURCE_PROTO:=git
PKG_SOURCE_URL:=https://github.com/photonicat/photonicat2_mini_display.git
PKG_SOURCE_DATE:=2026-11-04
PKG_SOURCE_VERSION:=a13b0fa01656e547a61140085740e15b3605ca8a
PKG_MIRROR_HASH:=skip

PKG_LICENSE:=GPL-3.0-only
PKG_LICENSE_FILES:=README.md
PKG_BUILD_DEPENDS:=golang/host
PKG_BUILD_PARALLEL:=1

GO_PKG:=github.com/photonicat/photonicat2_mini_display
GO_PKG_BUILD_PKG:=$(GO_PKG)
GO_PKG_INSTALL_EXTRA:=config(_debian)?\.json
GO_PKG_LDFLAGS_X:=main.version=$(PKG_VERSION)

include $(INCLUDE_DIR)/package.mk
include $(TOPDIR)/feeds/packages/lang/golang/golang-package.mk

define Package/pcat2-display-mini
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Photonicat 2 mini display
  URL:=https://github.com/photonicat/photonicat2_mini_display
  DEPENDS:=@TARGET_rockchip_armv8_DEVICE_ariaboard_photonicat2 +luci-app-mt5700m +mt5700m-transport +iw
endef

define Package/pcat2-display-mini/conffiles
/etc/config/pcat2-display-mini
/etc/pcat2_mini_display-user_config.json
endef

define Build/Prepare
	$(call Build/Prepare/Default)
	$(CP) ./files/*.go $(PKG_BUILD_DIR)/
endef

define Package/pcat2-display-mini/install
	$(INSTALL_DIR) $(1)/usr/bin $(1)/etc/init.d $(1)/etc/config $(1)/usr/share/pcat2_mini_display
	$(INSTALL_BIN) $(GO_PKG_BUILD_BIN_DIR)/photonicat2_mini_display $(1)/usr/bin/pcat2_mini_display
	$(INSTALL_BIN) ./files/pcat2-display-mini.init $(1)/etc/init.d/pcat2-display-mini
	$(INSTALL_CONF) ./files/pcat2-display-mini.config $(1)/etc/config/pcat2-display-mini
	$(INSTALL_DATA) ./files/managed-settings-v2 $(1)/usr/share/pcat2_mini_display/
	$(INSTALL_DATA) ./files/warthog618-sms.LICENSE $(1)/usr/share/pcat2_mini_display/
	$(CP) $(PKG_BUILD_DIR)/assets $(PKG_BUILD_DIR)/themes $(1)/usr/share/pcat2_mini_display/
endef

$(eval $(call BuildPackage,pcat2-display-mini))
