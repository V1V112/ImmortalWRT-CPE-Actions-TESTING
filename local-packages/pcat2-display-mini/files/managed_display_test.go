package main

import "testing"

func TestManagedDisplaySettings(t *testing.T) {
	settings := Config{ScreenMinBrightness: 20, ScreenMaxBrightness: 80, ShowSms: true}
	t.Setenv("PCAT2_MAX_BRIGHTNESS", "")
	t.Setenv("PCAT2_SHOW_SMS", "")
	applyManagedDisplaySettings(&settings)
	if settings.ScreenMaxBrightness != 80 || !settings.ShowSms {
		t.Fatal("empty overrides changed the user configuration")
	}
	t.Setenv("PCAT2_MAX_BRIGHTNESS", "10")
	t.Setenv("PCAT2_SHOW_SMS", "0")
	applyManagedDisplaySettings(&settings)
	if settings.ScreenMaxBrightness != 10 || settings.ScreenMinBrightness != 10 || settings.ShowSms {
		t.Fatal("brightness cap and disabled SMS override did not apply")
	}
}
