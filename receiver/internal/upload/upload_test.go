package upload

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"photosync/internal/index"
)

var taken2024 = time.Date(2024, 3, 3, 12, 0, 0, 0, time.Local).UnixMilli()

func meta(name string, data []byte) Meta {
	h := sha256.Sum256(data)
	return Meta{Key: name + "|x", Name: name, SHA256: hex.EncodeToString(h[:]), Size: int64(len(data)), Taken: taken2024}
}

func setup(t *testing.T) (*Manager, *index.Index, string) {
	t.Helper()
	photo := t.TempDir()
	idx, err := index.Open(filepath.Join(t.TempDir(), "index.jsonl"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { idx.Close() })
	return New(photo, idx), idx, photo
}

func TestFullUpload(t *testing.T) {
	m, idx, photo := setup(t)
	data := []byte("hello photo")
	md := meta("a.jpg", data)
	id, off, exists, err := m.Begin(md)
	if err != nil || exists || off != 0 {
		t.Fatalf("%v %v %v", off, exists, err)
	}
	n, res, err := m.Write(id, 0, bytes.NewReader(data), nil)
	if err != nil || n != int64(len(data)) || res == nil || res.Duplicate || res.Path != `2024\a.jpg` {
		t.Fatalf("%v %+v %v", n, res, err)
	}
	if _, ok := idx.HasHash(md.SHA256); !ok || !idx.HasKey(md.Key) {
		t.Fatal("not indexed")
	}
	if b, _ := os.ReadFile(filepath.Join(photo, res.Path)); !bytes.Equal(b, data) {
		t.Fatal("content")
	}
}

func TestResume(t *testing.T) {
	m, idx, photo := setup(t)
	data := bytes.Repeat([]byte("0123456789"), 100)
	md := meta("v.mp4", data)
	id, _, _, _ := m.Begin(md)
	if n, res, err := m.Write(id, 0, bytes.NewReader(data[:500]), nil); err != nil || n != 500 || res != nil {
		t.Fatalf("%v %v %v", n, res, err)
	}
	m2 := New(photo, idx) // program restarted
	id2, off, exists, err := m2.Begin(md)
	if err != nil || exists || id2 != id || off != 500 {
		t.Fatalf("%s %d %v %v", id2, off, exists, err)
	}
	if _, res, err := m2.Write(id2, 500, bytes.NewReader(data[500:]), nil); err != nil || res == nil {
		t.Fatalf("%v %v", res, err)
	}
	entries, _ := os.ReadDir(filepath.Join(photo, "2024"))
	if len(entries) != 1 {
		t.Fatalf("%d files", len(entries))
	}
}

func TestHashMismatch(t *testing.T) {
	m, _, photo := setup(t)
	md := meta("a.jpg", []byte("real"))
	id, _, _, _ := m.Begin(md)
	_, _, err := m.Write(id, 0, bytes.NewReader([]byte("fake")), nil)
	if !errors.Is(err, ErrHashMismatch) {
		t.Fatalf("%v", err)
	}
	if _, err := os.Stat(filepath.Join(photo, "2024")); err == nil {
		if e, _ := os.ReadDir(filepath.Join(photo, "2024")); len(e) != 0 {
			t.Fatal("file placed")
		}
	}
	if _, off, _, err := m.Begin(md); err != nil || off != 0 {
		t.Fatalf("%d %v", off, err)
	}
}

func TestDuplicateByHash(t *testing.T) {
	m, _, _ := setup(t)
	data := []byte("same")
	id, _, _, _ := m.Begin(meta("a.jpg", data))
	m.Write(id, 0, bytes.NewReader(data), nil)
	_, _, exists, err := m.Begin(meta("renamed.jpg", data))
	if err != nil || !exists {
		t.Fatalf("%v %v", exists, err)
	}
}

func TestWrongOffset(t *testing.T) {
	m, _, _ := setup(t)
	data := []byte("abcdef")
	id, _, _, _ := m.Begin(meta("a.jpg", data))
	m.Write(id, 0, bytes.NewReader(data[:3]), nil)
	n, _, err := m.Write(id, 0, bytes.NewReader(data), nil)
	if !errors.Is(err, ErrOffset) || n != 3 {
		t.Fatalf("%d %v", n, err)
	}
}

func TestTooMuchData(t *testing.T) {
	m, _, photo := setup(t)
	md := meta("a.jpg", []byte("abc"))
	id, _, _, _ := m.Begin(md)
	_, res, err := m.Write(id, 0, bytes.NewReader([]byte("abcdef")), nil)
	if !errors.Is(err, ErrTooLarge) || res != nil {
		t.Fatalf("%v %v", res, err)
	}
	if _, err := os.Stat(filepath.Join(photo, "2024", "a.jpg")); err == nil {
		t.Fatal("placed")
	}
}

func TestUnknownAndBadID(t *testing.T) {
	m, _, _ := setup(t)
	for _, id := range []string{"nope", `..\..\x`, "0000000000000000000000000000000000000000000000000000000000000000"} {
		if _, _, err := m.Write(id, 0, bytes.NewReader(nil), nil); !errors.Is(err, ErrUnknownID) {
			t.Fatalf("%q: %v", id, err)
		}
	}
}

func TestBadMeta(t *testing.T) {
	m, _, _ := setup(t)
	if _, _, _, err := m.Begin(Meta{Name: "a", SHA256: "xyz", Size: 1}); !errors.Is(err, ErrBadMeta) {
		t.Fatalf("%v", err)
	}
}

// stallReader returns first, then blocks until aborted.
type stallReader struct {
	first []byte
	abort chan struct{}
}

func (s *stallReader) Read(p []byte) (int, error) {
	if len(s.first) > 0 {
		n := copy(p, s.first)
		s.first = s.first[n:]
		return n, nil
	}
	<-s.abort
	return 0, errors.New("aborted")
}

func TestBeginAbortsStalledWrite(t *testing.T) {
	m, _, _ := setup(t)
	data := bytes.Repeat([]byte("x"), 1000)
	md := meta("v.mp4", data)
	id, _, _, _ := m.Begin(md)
	sr := &stallReader{first: data[:100], abort: make(chan struct{})}
	var once sync.Once
	go m.Write(id, 0, sr, func() { once.Do(func() { close(sr.abort) }) })
	time.Sleep(200 * time.Millisecond)
	done := make(chan int64)
	go func() { _, off, _, _ := m.Begin(md); done <- off }()
	select {
	case off := <-done:
		if off != 100 {
			t.Fatalf("offset %d", off)
		}
	case <-time.After(2 * time.Second):
		close(sr.abort)
		t.Fatal("Begin blocked by stalled writer")
	}
}

func TestIndexAddFailureNoDuplicate(t *testing.T) {
	photo := t.TempDir()
	ip := filepath.Join(t.TempDir(), "index.jsonl")
	idx, _ := index.Open(ip)
	m := New(photo, idx)
	data := []byte("precious")
	md := meta("a.jpg", data)
	id, _, _, _ := m.Begin(md)
	idx.Close() // disk append will fail
	_, res, err := m.Write(id, 0, bytes.NewReader(data), nil)
	if err != nil || res == nil || res.Path != `2024\a.jpg` {
		t.Fatalf("%+v %v", res, err)
	}
	if _, _, exists, _ := m.Begin(md); !exists {
		t.Fatal("same run: not known")
	}
	idx2, _ := index.Open(ip) // restart: index on disk lacks the file
	defer idx2.Close()
	m2 := New(photo, idx2)
	if _, off, exists, err := m2.Begin(md); err != nil || !exists {
		t.Fatalf("after restart: off=%d exists=%v err=%v", off, exists, err)
	}
	if ents, _ := os.ReadDir(filepath.Join(photo, "2024")); len(ents) != 1 {
		t.Fatalf("%d files", len(ents))
	}
	if !idx2.HasKey(md.Key) {
		t.Fatal("not re-indexed")
	}
}
