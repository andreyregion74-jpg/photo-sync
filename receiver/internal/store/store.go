// Package store moves a fully received file into <photo dir>\<year>\ under a
// safe, unused name. It never overwrites or deletes anything already there.
package store

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf16"
	"unicode/utf8"
)

// Windows limits a path component to 255 UTF-16 units; stay well below and
// leave room for a " (9999)" suffix.
const (
	maxNameUnits = 200
	maxExtUnits  = 16
	suffixRoom   = len(" (9999)")
)

func utf16Len(s string) int {
	n := 0
	for _, r := range s {
		n += utf16.RuneLen(r)
	}
	return n
}

// truncUTF16 cuts s to at most max UTF-16 units without splitting a rune.
func truncUTF16(s string, max int) string {
	n := 0
	for i, r := range s {
		if n+utf16.RuneLen(r) > max {
			return s[:i]
		}
		n += utf16.RuneLen(r)
	}
	return s
}

var reserved = map[string]bool{"CON": true, "PRN": true, "AUX": true, "NUL": true}

func init() {
	for i := 1; i <= 9; i++ {
		reserved[fmt.Sprintf("COM%d", i)] = true
		reserved[fmt.Sprintf("LPT%d", i)] = true
	}
}

// SafeName turns a name sent by the phone into a plain Windows file name.
func SafeName(name string) string {
	if i := strings.LastIndexAny(name, `/\`); i >= 0 {
		name = name[i+1:]
	}
	name = strings.Map(func(r rune) rune {
		if r < 32 || r == utf8.RuneError || strings.ContainsRune(`<>:"|?*`, r) {
			return -1
		}
		return r
	}, name)
	name = strings.TrimRight(strings.TrimSpace(name), ". ")
	if name == "" {
		return "file"
	}
	ext := filepath.Ext(name)
	if utf16Len(ext) > maxExtUnits {
		ext = "" // not a real extension: keep it as part of the name
	}
	stem := truncUTF16(strings.TrimSuffix(name, ext), maxNameUnits-utf16Len(ext)-suffixRoom)
	stem = strings.TrimRight(stem, ". ")
	if stem == "" {
		stem = "file"
	}
	if base, _, _ := strings.Cut(stem, "."); reserved[strings.ToUpper(base)] {
		stem = "_" + stem
	}
	return stem + ext
}

// Place moves tmpPath to photoDir\YYYY\SafeName(name), adding " (n)" before
// the extension while the name is taken. taken.IsZero() means the current year.
// It returns the path relative to photoDir.
func Place(photoDir, tmpPath, name string, taken time.Time) (string, error) {
	if taken.IsZero() {
		taken = time.Now()
	}
	year := taken.Local().Format("2006")
	dir := filepath.Join(photoDir, year)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	safe := SafeName(name)
	ext := filepath.Ext(safe)
	stem := strings.TrimSuffix(safe, ext)
	for n := 0; n < 10000; n++ {
		cand := safe
		if n > 0 {
			cand = fmt.Sprintf("%s (%d)%s", stem, n, ext)
		}
		dst := filepath.Join(dir, cand)
		// O_EXCL reserves the name atomically; nothing existing is ever touched.
		f, err := os.OpenFile(dst, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o644)
		if errors.Is(err, fs.ErrExist) {
			continue
		}
		if err != nil {
			return "", err
		}
		f.Close()
		if err := moveInto(tmpPath, dst); err != nil {
			os.Remove(dst) // only our own empty placeholder
			return "", err
		}
		return filepath.Join(year, cand), nil
	}
	return "", fmt.Errorf("store: no free name for %q", safe)
}

// moveInto replaces our reserved placeholder dst with src (rename, or copy across volumes).
func moveInto(src, dst string) error {
	if err := os.Rename(src, dst); err == nil {
		return nil
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_TRUNC, 0o644)
	if err != nil {
		return err
	}
	if _, err = io.Copy(out, in); err == nil {
		err = out.Sync()
	}
	if cerr := out.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	in.Close()
	return os.Remove(src)
}
