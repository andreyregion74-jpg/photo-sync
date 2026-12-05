// Package index remembers every file the receiver has stored, as an
// append-only JSON-lines file, so duplicates can be refused.
package index

import (
	"bytes"
	"encoding/json"
	"os"
	"sync"
)

// Entry is one stored file. Key comes from the phone ("name|size|taken ms"),
// Path is relative to the photo folder.
type Entry struct {
	Key    string
	SHA256 string
	Path   string
}

// Index is safe for concurrent use.
type Index struct {
	mu     sync.Mutex
	f      *os.File
	byKey  map[string]Entry
	byHash map[string]Entry
}

// Open loads path. A partially written last line (crash mid-append) is cut off.
func Open(path string) (*Index, error) {
	b, err := os.ReadFile(path)
	if err != nil && !os.IsNotExist(err) {
		return nil, err
	}
	x := &Index{byKey: map[string]Entry{}, byHash: map[string]Entry{}}
	good := 0
	for off := 0; off < len(b); {
		nl := bytes.IndexByte(b[off:], '\n')
		if nl < 0 {
			break // unterminated tail: drop it
		}
		var e Entry
		if json.Unmarshal(b[off:off+nl], &e) == nil && e.SHA256 != "" {
			x.put(e)
		}
		off += nl + 1
		good = off
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := f.Truncate(int64(good)); err != nil {
		f.Close()
		return nil, err
	}
	if _, err := f.Seek(int64(good), 0); err != nil {
		f.Close()
		return nil, err
	}
	x.f = f
	return x, nil
}

func (x *Index) put(e Entry) {
	x.byKey[e.Key] = e
	x.byHash[e.SHA256] = e
}

// HasKey reports whether a file with this phone key was stored.
func (x *Index) HasKey(key string) bool {
	x.mu.Lock()
	defer x.mu.Unlock()
	_, ok := x.byKey[key]
	return ok
}

// HasHash returns the stored entry with this content hash.
func (x *Index) HasHash(sha string) (Entry, bool) {
	x.mu.Lock()
	defer x.mu.Unlock()
	e, ok := x.byHash[sha]
	return e, ok
}

// Count returns how many files are stored.
func (x *Index) Count() int {
	x.mu.Lock()
	defer x.mu.Unlock()
	return len(x.byHash)
}

// Add records e in memory, then appends it to the file with fsync. Memory is
// updated even if the disk write fails, so this run never stores a duplicate.
func (x *Index) Add(e Entry) error {
	b, err := json.Marshal(e)
	if err != nil {
		return err
	}
	x.mu.Lock()
	defer x.mu.Unlock()
	x.put(e)
	if _, err := x.f.Write(append(b, '\n')); err != nil {
		return err
	}
	return x.f.Sync()
}

// Close releases the file.
func (x *Index) Close() error { return x.f.Close() }
