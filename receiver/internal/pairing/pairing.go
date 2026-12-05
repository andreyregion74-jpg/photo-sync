// Package pairing hands out one-time pairing codes (shown in the QR) and
// exchanges them for long-lived phone tokens. Only SHA-256 hashes of tokens
// are kept on disk.
package pairing

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base32"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"sync"
	"time"

	"photosync/internal/config"
)

// CodeTTL is how long a pairing code stays valid.
const CodeTTL = 10 * time.Minute

var (
	ErrBadCode = errors.New("pairing: unknown or used code")
	ErrExpired = errors.New("pairing: code expired")
)

type phone struct {
	Name      string `json:"name"`
	TokenHash string `json:"token_sha256"`
	Paired    string `json:"paired"`
}

// Store is safe for concurrent use.
type Store struct {
	mu      sync.Mutex
	path    string
	now     func() time.Time
	phones  []phone
	code    string
	codeExp time.Time
}

// Open loads path (phones.json); a missing file means no paired phones.
func Open(path string, now func() time.Time) (*Store, error) {
	s := &Store{path: path, now: now}
	b, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	if err := json.Unmarshal(b, &s.phones); err != nil {
		return nil, err
	}
	return s, nil
}

// NewCode returns a fresh 8-character code; any previous unused code is cancelled.
func (s *Store) NewCode() string {
	b := make([]byte, 5)
	rand.Read(b)
	code := base32.StdEncoding.EncodeToString(b) // 5 bytes → 8 chars, no padding
	s.mu.Lock()
	s.code, s.codeExp = code, s.now().Add(CodeTTL)
	s.mu.Unlock()
	return code
}

// Redeem exchanges a valid code for a new token and remembers the phone.
func (s *Store) Redeem(code, phoneName string) (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.code == "" || subtle.ConstantTimeCompare([]byte(code), []byte(s.code)) != 1 {
		return "", ErrBadCode
	}
	if s.now().After(s.codeExp) {
		s.code = ""
		return "", ErrExpired
	}
	s.code = ""
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	tok := base64.RawURLEncoding.EncodeToString(raw)
	s.phones = append(s.phones, phone{Name: phoneName, TokenHash: hash(tok), Paired: s.now().Format(time.RFC3339)})
	if err := s.save(); err != nil {
		s.phones = s.phones[:len(s.phones)-1]
		return "", err
	}
	return tok, nil
}

// Valid reports whether token belongs to a paired phone.
func (s *Store) Valid(token string) bool {
	if token == "" {
		return false
	}
	h := []byte(hash(token))
	s.mu.Lock()
	defer s.mu.Unlock()
	ok := false
	for _, p := range s.phones {
		if subtle.ConstantTimeCompare(h, []byte(p.TokenHash)) == 1 {
			ok = true
		}
	}
	return ok
}

// Phones lists paired phone names.
func (s *Store) Phones() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]string, len(s.phones))
	for i, p := range s.phones {
		out[i] = p.Name
	}
	return out
}

// RemoveAll forgets every paired phone.
func (s *Store) RemoveAll() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	old := s.phones
	s.phones = nil
	if err := s.save(); err != nil {
		s.phones = old
		return err
	}
	return nil
}

func (s *Store) save() error {
	list := s.phones
	if list == nil {
		list = []phone{}
	}
	b, err := json.MarshalIndent(list, "", "  ")
	if err != nil {
		return err
	}
	return config.WriteFileAtomic(s.path, b)
}

func hash(tok string) string {
	h := sha256.Sum256([]byte(tok))
	return hex.EncodeToString(h[:])
}
