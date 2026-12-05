// Package upload receives files in resumable chunks into
// <photo dir>\.photosync-tmp, verifies SHA-256, then hands them to store.Place.
package upload

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log"
	"os"
	"path/filepath"
	"sync"
	"time"

	"photosync/internal/config"
	"photosync/internal/index"
	"photosync/internal/store"
)

// TmpDirName is the folder inside the photo folder that holds partial uploads.
const TmpDirName = ".photosync-tmp"

var (
	ErrUnknownID    = errors.New("upload: unknown id")
	ErrOffset       = errors.New("upload: offset does not match")
	ErrHashMismatch = errors.New("upload: content does not match sha256")
	ErrTooLarge     = errors.New("upload: more data than declared size")
	ErrBadMeta      = errors.New("upload: bad metadata")
)

// Meta describes a file the phone wants to send. Taken is unix ms, 0 = unknown.
type Meta struct {
	Key    string `json:"key"`
	Name   string `json:"name"`
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
	Taken  int64  `json:"taken"`
}

// Result is returned once a file is complete.
type Result struct {
	Path      string
	Duplicate bool
}

// Manager is safe for concurrent use.
type Manager struct {
	photoDir string
	idx      *index.Index
	mu       sync.Mutex
	locks    map[string]*sync.Mutex
	active   map[string]func() // aborts the writer currently holding an id
}

// state is what <id>.json holds. Placed is set once the file is in the year
// folder, so a failed or interrupted index update can be finished later.
type state struct {
	Meta
	Placed string `json:"placed,omitempty"`
}

// New returns a manager storing into photoDir.
func New(photoDir string, idx *index.Index) *Manager {
	return &Manager{photoDir: photoDir, idx: idx, locks: map[string]*sync.Mutex{}, active: map[string]func(){}}
}

func (m *Manager) tmp() string { return filepath.Join(m.photoDir, TmpDirName) }

// abortActive interrupts a writer stuck on a dead connection so a resume
// does not wait for TCP to notice.
func (m *Manager) abortActive(id string) {
	m.mu.Lock()
	abort := m.active[id]
	m.mu.Unlock()
	if abort != nil {
		abort()
	}
}

func (m *Manager) lock(id string) func() {
	m.mu.Lock()
	l, ok := m.locks[id]
	if !ok {
		l = &sync.Mutex{}
		m.locks[id] = l
	}
	m.mu.Unlock()
	l.Lock()
	return l.Unlock
}

// validID: ids are the file's sha256, 64 lower-case hex chars — never a path.
func validID(s string) bool {
	if len(s) != 64 {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

func (m *Manager) paths(id string) (part, state string) {
	return filepath.Join(m.tmp(), id+".part"), filepath.Join(m.tmp(), id+".json")
}

// Begin starts or resumes an upload. exists=true means the content is already stored.
func (m *Manager) Begin(meta Meta) (id string, offset int64, exists bool, err error) {
	if !validID(meta.SHA256) || meta.Size < 0 || meta.Key == "" {
		return "", 0, false, ErrBadMeta
	}
	if _, ok := m.idx.HasHash(meta.SHA256); ok {
		return "", 0, true, nil
	}
	id = meta.SHA256
	m.abortActive(id)
	defer m.lock(id)()
	if err := os.MkdirAll(m.tmp(), 0o755); err != nil {
		return "", 0, false, err
	}
	part, statePath := m.paths(id)
	if old, err := readState(statePath); err == nil {
		if old.Placed != "" && m.recoverPlaced(old, statePath) {
			return "", 0, true, nil
		}
		if old.Placed == "" && old.Size == meta.Size {
			if fi, err := os.Stat(part); err == nil && fi.Size() <= meta.Size {
				return id, fi.Size(), false, nil
			}
		}
	}
	if err := writeState(statePath, state{Meta: meta}); err != nil {
		return "", 0, false, err
	}
	if err := os.WriteFile(part, nil, 0o600); err != nil {
		return "", 0, false, err
	}
	return id, 0, false, nil
}

func readState(path string) (state, error) {
	var st state
	b, err := os.ReadFile(path)
	if err == nil {
		err = json.Unmarshal(b, &st)
	}
	return st, err
}

func writeState(path string, st state) error {
	b, err := json.Marshal(st)
	if err != nil {
		return err
	}
	return config.WriteFileAtomic(path, b)
}

// recoverPlaced finishes an upload whose file reached the year folder but whose
// index entry was not saved. It reports whether the stored file is intact.
func (m *Manager) recoverPlaced(st state, statePath string) bool {
	sum, err := fileSHA(filepath.Join(m.photoDir, st.Placed))
	if err != nil || sum != st.SHA256 {
		os.Remove(statePath)
		return false
	}
	if m.idx.Add(index.Entry{Key: st.Key, SHA256: sum, Path: st.Placed}) == nil {
		os.Remove(statePath)
	}
	return true
}

// Write appends r at offset. When the declared size is reached the file is
// verified and stored, and a non-nil Result is returned. abort (may be nil)
// must make a blocked r.Read return; it is called if another request for the
// same id arrives while this one is still reading.
func (m *Manager) Write(id string, offset int64, r io.Reader, abort func()) (int64, *Result, error) {
	if !validID(id) {
		return 0, nil, ErrUnknownID
	}
	m.abortActive(id)
	defer m.lock(id)()
	if abort != nil {
		m.mu.Lock()
		m.active[id] = abort
		m.mu.Unlock()
		defer func() {
			m.mu.Lock()
			delete(m.active, id)
			m.mu.Unlock()
		}()
	}
	part, statePath := m.paths(id)
	st, err := readState(statePath)
	if err != nil || st.Placed != "" {
		return 0, nil, ErrUnknownID
	}
	meta := st.Meta
	f, err := os.OpenFile(part, os.O_WRONLY|os.O_CREATE, 0o600)
	if err != nil {
		return 0, nil, err
	}
	cur, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		f.Close()
		return 0, nil, err
	}
	if offset != cur {
		f.Close()
		return cur, nil, ErrOffset
	}
	n, copyErr := io.Copy(f, io.LimitReader(r, meta.Size-cur))
	cur += n
	syncErr := f.Sync()
	f.Close()
	if copyErr != nil {
		return cur, nil, copyErr // connection dropped: keep what arrived
	}
	if syncErr != nil {
		return cur, nil, syncErr
	}
	if cur < meta.Size {
		return cur, nil, nil
	}
	var extra [1]byte
	if k, _ := r.Read(extra[:]); k > 0 {
		m.reset(part, statePath)
		return 0, nil, ErrTooLarge
	}
	sum, err := fileSHA(part)
	if err != nil {
		return cur, nil, err
	}
	if sum != meta.SHA256 {
		m.reset(part, statePath)
		return 0, nil, ErrHashMismatch
	}
	if _, ok := m.idx.HasHash(sum); ok {
		m.reset(part, statePath)
		return cur, &Result{Duplicate: true}, nil
	}
	var taken time.Time
	if meta.Taken > 0 {
		taken = time.UnixMilli(meta.Taken)
	}
	rel, err := store.Place(m.photoDir, part, meta.Name, taken)
	if err != nil {
		return cur, nil, err
	}
	// Record where it went before touching the index: if the index write
	// fails (or the PC loses power) the next Begin finishes the job instead
	// of accepting a second copy.
	if err := writeState(statePath, state{Meta: meta, Placed: rel}); err != nil {
		log.Printf("upload: state for %s: %v", rel, err)
	}
	if err := m.idx.Add(index.Entry{Key: meta.Key, SHA256: sum, Path: rel}); err != nil {
		log.Printf("upload: index add for %s: %v (will retry on next request)", rel, err)
	} else {
		os.Remove(statePath)
	}
	return cur, &Result{Path: rel}, nil
}

func (m *Manager) reset(part, state string) {
	os.Remove(part)
	os.Remove(state)
}

func fileSHA(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}
