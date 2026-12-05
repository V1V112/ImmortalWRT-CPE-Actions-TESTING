package main

import (
	"os"
	"strconv"
)

// LuCI stores these optional settings in UCI. procd passes them at startup,
// so the LCD's existing JSON layout, themes and custom settings stay intact.
func applyManagedDisplaySettings(cfg *Config) {
	if brightness, err := strconv.Atoi(os.Getenv("PCAT2_MAX_BRIGHTNESS")); err == nil && brightness >= 0 && brightness <= 100 {
		cfg.ScreenMaxBrightness = brightness
		cfg.ScreenMinBrightness = min(cfg.ScreenMinBrightness, brightness)
	}
	if showSMS, err := strconv.ParseBool(os.Getenv("PCAT2_SHOW_SMS")); err == nil {
		cfg.ShowSms = showSMS
	}
}
