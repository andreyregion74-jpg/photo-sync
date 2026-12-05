//go:build windows

// Package autostart starts the receiver when the user logs in to Windows.
package autostart

import "golang.org/x/sys/windows/registry"

const (
	runKey = `Software\Microsoft\Windows\CurrentVersion\Run`
	name   = "PhotoSync"
)

// Enable registers exePath under HKCU\...\Run.
func Enable(exePath string) error {
	k, _, err := registry.CreateKey(registry.CURRENT_USER, runKey, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	return k.SetStringValue(name, `"`+exePath+`"`)
}

// Disable removes the registration.
func Disable() error {
	k, err := registry.OpenKey(registry.CURRENT_USER, runKey, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	return k.DeleteValue(name)
}
