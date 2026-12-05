// Package config stores the receiver's settings in %APPDATA%\PhotoSync\config.json.
package config

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
)

const fileName = "config.json"

// Config is the receiver's persistent settings.
type Config struct {
	PhotoDir string
	Port     int
	PairPort int
	PCName   string
}

// Default returns the settings used before anything was saved.
func Default() Config {
	name, _ := os.Hostname()
	return Config{Port: 47833, PairPort: 47834, PCName: name}
}

// Load reads dir\config.json; a missing file yields Default() and no error.
func Load(dir string) (Config, error) {
	c := Default()
	b, err := os.ReadFile(filepath.Join(dir, fileName))
	if errors.Is(err, fs.ErrNotExist) {
		return c, nil
	}
	if err != nil {
		return c, err
	}
	if err := json.Unmarshal(b, &c); err != nil {
		return Default(), err
	}
	return c, nil
}

// Save writes dir\config.json atomically.
func Save(dir string, c Config) error {
	b, err := json.MarshalIndent(c, "", "  ")
	if err != nil {
		return err
	}
	return WriteFileAtomic(filepath.Join(dir, fileName), b)
}

// WriteFileAtomic writes data to a temp file next to path, syncs it and renames it over path.
func WriteFileAtomic(path string, data []byte) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), filepath.Base(path)+".*.tmp")
	if err != nil {
		return err
	}
	name := tmp.Name()
	if _, err = tmp.Write(data); err == nil {
		err = tmp.Sync()
	}
	if cerr := tmp.Close(); err == nil {
		err = cerr
	}
	if err == nil {
		err = os.Rename(name, path)
	}
	if err != nil {
		os.Remove(name)
	}
	return err
}

// AppDir returns %APPDATA%\PhotoSync, creating it if needed.
func AppDir() (string, error) {
	base, err := os.UserConfigDir()
	if err != nil {
		return "", err
	}
	dir := filepath.Join(base, "PhotoSync")
	return dir, os.MkdirAll(dir, 0o700)
}
