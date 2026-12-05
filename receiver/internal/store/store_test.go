package store

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestSafeName(t *testing.T) {
	cases := map[string]string{
		`..\..\Windows\evil.jpg`: "evil.jpg",
		"a/b/IMG_1.jpg":          "IMG_1.jpg",
		"CON.jpg":                "_CON.jpg",
		"com1":                   "_com1",
		"Фото:1?.jpg":            "Фото1.jpg",
		"":                       "file",
		"..":                     "file",
		"x.jpg. ":                "x.jpg",
		"a\x00b.jpg":             "ab.jpg",
	}
	for in, want := range cases {
		if got := SafeName(in); got != want {
			t.Errorf("%q → %q, want %q", in, got, want)
		}
	}
}

func tmpFile(t *testing.T, dir, content string) string {
	t.Helper()
	p := filepath.Join(dir, "up.part")
	if err := os.WriteFile(p, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

var taken = time.Date(2023, 7, 1, 12, 0, 0, 0, time.Local)

func TestPlaceYearFolder(t *testing.T) {
	photo, tmp := t.TempDir(), t.TempDir()
	rel, err := Place(photo, tmpFile(t, tmp, "one"), "IMG_1.jpg", taken)
	if err != nil || rel != `2023\IMG_1.jpg` {
		t.Fatalf("%q %v", rel, err)
	}
	if b, _ := os.ReadFile(filepath.Join(photo, rel)); string(b) != "one" {
		t.Fatal("content")
	}
}

func TestPlaceNameTaken(t *testing.T) {
	photo, tmp := t.TempDir(), t.TempDir()
	Place(photo, tmpFile(t, tmp, "one"), "IMG_1.jpg", taken)
	rel, err := Place(photo, tmpFile(t, tmp, "two"), "IMG_1.jpg", taken)
	if err != nil || rel != `2023\IMG_1 (1).jpg` {
		t.Fatalf("%q %v", rel, err)
	}
	if b, _ := os.ReadFile(filepath.Join(photo, `2023\IMG_1.jpg`)); string(b) != "one" {
		t.Fatal("first file changed")
	}
}

func TestPlaceZeroTimeUsesThisYear(t *testing.T) {
	photo, tmp := t.TempDir(), t.TempDir()
	rel, _ := Place(photo, tmpFile(t, tmp, "x"), "a.jpg", time.Time{})
	want := filepath.Join(time.Now().Format("2006"), "a.jpg")
	if rel != want {
		t.Fatalf("%q", rel)
	}
}
