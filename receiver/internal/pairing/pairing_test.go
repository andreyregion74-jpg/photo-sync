package pairing

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type clock struct{ t time.Time }

func (c *clock) now() time.Time { return c.t }

func open(t *testing.T) (*Store, *clock, string) {
	t.Helper()
	c := &clock{time.Date(2026, 12, 5, 12, 0, 0, 0, time.UTC)}
	p := filepath.Join(t.TempDir(), "phones.json")
	s, err := Open(p, c.now)
	if err != nil {
		t.Fatal(err)
	}
	return s, c, p
}

func TestRedeemOnce(t *testing.T) {
	s, _, _ := open(t)
	code := s.NewCode()
	if len(code) != 8 {
		t.Fatalf("code %q", code)
	}
	tok, err := s.Redeem(code, "Pixel")
	if err != nil || !s.Valid(tok) {
		t.Fatalf("%q %v", tok, err)
	}
	if _, err := s.Redeem(code, "Pixel"); !errors.Is(err, ErrBadCode) {
		t.Fatalf("second redeem: %v", err)
	}
}

func TestCodeExpires(t *testing.T) {
	s, c, _ := open(t)
	code := s.NewCode()
	c.t = c.t.Add(10*time.Minute + time.Second)
	if _, err := s.Redeem(code, "Pixel"); !errors.Is(err, ErrExpired) {
		t.Fatalf("%v", err)
	}
}

func TestNewCodeReplacesOld(t *testing.T) {
	s, _, _ := open(t)
	old := s.NewCode()
	s.NewCode()
	if _, err := s.Redeem(old, "Pixel"); !errors.Is(err, ErrBadCode) {
		t.Fatalf("%v", err)
	}
}

func TestTokenSurvivesReopen(t *testing.T) {
	s, c, p := open(t)
	tok, err := s.Redeem(s.NewCode(), "Pixel")
	if err != nil {
		t.Fatal(err)
	}
	s2, err := Open(p, c.now)
	if err != nil || !s2.Valid(tok) {
		t.Fatalf("reopen: %v", err)
	}
	b, _ := os.ReadFile(p)
	if strings.Contains(string(b), tok) {
		t.Fatal("token stored in clear text")
	}
	if got := s2.Phones(); len(got) != 1 || got[0] != "Pixel" {
		t.Fatalf("%v", got)
	}
}

func TestRemoveAll(t *testing.T) {
	s, c, p := open(t)
	tok, _ := s.Redeem(s.NewCode(), "Pixel")
	if err := s.RemoveAll(); err != nil {
		t.Fatal(err)
	}
	if s.Valid(tok) || len(s.Phones()) != 0 {
		t.Fatal("still valid")
	}
	s2, _ := Open(p, c.now)
	if s2.Valid(tok) {
		t.Fatal("valid after reopen")
	}
}

func TestGarbageTokenInvalid(t *testing.T) {
	s, _, _ := open(t)
	s.Redeem(s.NewCode(), "Pixel")
	if s.Valid("") || s.Valid("abc") {
		t.Fatal("garbage accepted")
	}
}
