package index

import (
	"os"
	"path/filepath"
	"testing"
)

func TestAddAndReopen(t *testing.T) {
	p := filepath.Join(t.TempDir(), "index.jsonl")
	x, err := Open(p)
	if err != nil {
		t.Fatal(err)
	}
	e := Entry{Key: "IMG_1.jpg|100|1700000000000", SHA256: "abc", Path: `2023\IMG_1.jpg`}
	if err := x.Add(e); err != nil {
		t.Fatal(err)
	}
	x.Close()
	y, err := Open(p)
	if err != nil {
		t.Fatal(err)
	}
	defer y.Close()
	if !y.HasKey(e.Key) {
		t.Fatal("key missing")
	}
	if got, ok := y.HasHash("abc"); !ok || got != e {
		t.Fatalf("%+v %v", got, ok)
	}
	if y.HasKey("other") {
		t.Fatal("unexpected key")
	}
}

func TestTruncatedLastLine(t *testing.T) {
	p := filepath.Join(t.TempDir(), "index.jsonl")
	x, _ := Open(p)
	x.Add(Entry{Key: "k", SHA256: "h", Path: "p"})
	x.Close()
	f, _ := os.OpenFile(p, os.O_APPEND|os.O_WRONLY, 0)
	f.WriteString(`{"Key":"x`)
	f.Close()
	y, err := Open(p)
	if err != nil {
		t.Fatal(err)
	}
	defer y.Close()
	if !y.HasKey("k") || y.HasKey("x") {
		t.Fatal("bad state")
	}
	if err := y.Add(Entry{Key: "k2", SHA256: "h2", Path: "p2"}); err != nil {
		t.Fatal(err)
	}
	y.Close()
	z, _ := Open(p)
	defer z.Close()
	if !z.HasKey("k2") {
		t.Fatal("entry after truncated line lost")
	}
}
