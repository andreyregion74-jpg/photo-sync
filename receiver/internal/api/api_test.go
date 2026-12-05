package api

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"photosync/internal/index"
	"photosync/internal/pairing"
	"photosync/internal/upload"
)

type env struct {
	h     http.Handler
	ps    *pairing.Store
	idx   *index.Index
	photo string
	dir   string // what photoDir() returns
}

func newEnv(t *testing.T) *env {
	t.Helper()
	e := &env{photo: t.TempDir()}
	e.dir = e.photo
	var err error
	e.ps, err = pairing.Open(filepath.Join(t.TempDir(), "phones.json"), time.Now)
	if err != nil {
		t.Fatal(err)
	}
	e.idx, _ = index.Open(filepath.Join(t.TempDir(), "index.jsonl"))
	t.Cleanup(func() { e.idx.Close() })
	e.h = Handler("PC", e.ps, e.idx, upload.New(e.photo, e.idx), func() string { return e.dir })
	return e
}

func (e *env) do(method, path, token string, body []byte, hdr map[string]string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, bytes.NewReader(body))
	if token != "" {
		r.Header.Set("Authorization", "Bearer "+token)
	}
	for k, v := range hdr {
		r.Header.Set(k, v)
	}
	w := httptest.NewRecorder()
	e.h.ServeHTTP(w, r)
	return w
}

func js(v any) []byte { b, _ := json.Marshal(v); return b }

func (e *env) pair(t *testing.T) string {
	t.Helper()
	w := e.do("POST", "/v1/pair", "", js(map[string]string{"code": e.ps.NewCode(), "phone": "Pixel"}), nil)
	var out struct{ Token, PC string }
	json.Unmarshal(w.Body.Bytes(), &out)
	if w.Code != 200 || out.Token == "" || out.PC != "PC" {
		t.Fatalf("pair: %d %s", w.Code, w.Body)
	}
	return out.Token
}

func TestNoTokenIs401(t *testing.T) {
	e := newEnv(t)
	e.pair(t)
	for _, tok := range []string{"", "someone-else"} {
		for _, rq := range []struct{ m, p string }{{"GET", "/v1/info"}, {"POST", "/v1/check"}, {"POST", "/v1/uploads"}, {"PUT", "/v1/uploads/" + string(bytes.Repeat([]byte("a"), 64))}} {
			if w := e.do(rq.m, rq.p, tok, []byte(`{}`), nil); w.Code != 401 {
				t.Errorf("%s %s tok=%q → %d", rq.m, rq.p, tok, w.Code)
			}
		}
	}
	if ents, _ := os.ReadDir(e.photo); len(ents) != 0 {
		t.Fatal("photo dir touched")
	}
}

func TestBadPairCodeIs401(t *testing.T) {
	e := newEnv(t)
	if w := e.do("POST", "/v1/pair", "", js(map[string]string{"code": "WRONG123", "phone": "x"}), nil); w.Code != 401 {
		t.Fatalf("%d", w.Code)
	}
}

func TestPairThenInfo(t *testing.T) {
	e := newEnv(t)
	tok := e.pair(t)
	w := e.do("GET", "/v1/info", tok, nil, nil)
	if w.Code != 200 || !bytes.Contains(w.Body.Bytes(), []byte(`"pc":"PC"`)) {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
}

func TestCheckReturnsMissing(t *testing.T) {
	e := newEnv(t)
	tok := e.pair(t)
	e.idx.Add(index.Entry{Key: "old", SHA256: "h", Path: "p"})
	w := e.do("POST", "/v1/check", tok, js(map[string]any{"keys": []string{"old", "new"}}), nil)
	var out struct{ Missing []string }
	json.Unmarshal(w.Body.Bytes(), &out)
	if w.Code != 200 || len(out.Missing) != 1 || out.Missing[0] != "new" {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
}

func meta(data []byte) upload.Meta {
	h := sha256.Sum256(data)
	return upload.Meta{Key: "k", Name: "IMG_1.jpg", SHA256: hex.EncodeToString(h[:]), Size: int64(len(data)), Taken: time.Date(2025, 1, 2, 3, 4, 5, 0, time.Local).UnixMilli()}
}

func TestUploadFlow(t *testing.T) {
	e := newEnv(t)
	tok := e.pair(t)
	data := []byte("0123456789abcdef")
	w := e.do("POST", "/v1/uploads", tok, js(meta(data)), nil)
	var b struct {
		ID     string
		Offset int64
	}
	json.Unmarshal(w.Body.Bytes(), &b)
	if w.Code != 200 || b.ID == "" {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	w = e.do("PUT", "/v1/uploads/"+b.ID, tok, data[:7], map[string]string{"Upload-Offset": "0"})
	if w.Code != 200 || !bytes.Contains(w.Body.Bytes(), []byte(`"offset":7`)) {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	w = e.do("PUT", "/v1/uploads/"+b.ID, tok, data[7:], map[string]string{"Upload-Offset": "7"})
	var done struct {
		Done      bool
		Path      string
		Duplicate bool
	}
	json.Unmarshal(w.Body.Bytes(), &done)
	if w.Code != 200 || !done.Done || done.Path != `2025\IMG_1.jpg` {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
	w = e.do("POST", "/v1/uploads", tok, js(meta(data)), nil)
	if !bytes.Contains(w.Body.Bytes(), []byte(`"exists":true`)) {
		t.Fatalf("second begin: %s", w.Body)
	}
}

func TestStaleOffsetIs409(t *testing.T) {
	e := newEnv(t)
	tok := e.pair(t)
	data := []byte("0123456789")
	w := e.do("POST", "/v1/uploads", tok, js(meta(data)), nil)
	var b struct{ ID string }
	json.Unmarshal(w.Body.Bytes(), &b)
	e.do("PUT", "/v1/uploads/"+b.ID, tok, data[:4], map[string]string{"Upload-Offset": "0"})
	w = e.do("PUT", "/v1/uploads/"+b.ID, tok, data, map[string]string{"Upload-Offset": "0"})
	if w.Code != 409 || !bytes.Contains(w.Body.Bytes(), []byte(`"offset":4`)) {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
}

func TestBadHashIs422(t *testing.T) {
	e := newEnv(t)
	tok := e.pair(t)
	w := e.do("POST", "/v1/uploads", tok, js(meta([]byte("real"))), nil)
	var b struct{ ID string }
	json.Unmarshal(w.Body.Bytes(), &b)
	if w = e.do("PUT", "/v1/uploads/"+b.ID, tok, []byte("fake"), map[string]string{"Upload-Offset": "0"}); w.Code != 422 {
		t.Fatalf("%d", w.Code)
	}
	if w = e.do("PUT", "/v1/uploads/nope", tok, nil, map[string]string{"Upload-Offset": "0"}); w.Code != 404 {
		t.Fatalf("unknown id %d", w.Code)
	}
	if w = e.do("PUT", "/v1/uploads/"+b.ID, tok, nil, map[string]string{"Upload-Offset": "x"}); w.Code != 400 {
		t.Fatalf("bad offset header %d", w.Code)
	}
}

func TestPhotoDirGoneIs503(t *testing.T) {
	e := newEnv(t)
	tok := e.pair(t)
	e.dir = filepath.Join(e.photo, "unplugged")
	if w := e.do("GET", "/v1/info", tok, nil, nil); w.Code != 503 {
		t.Fatalf("%d", w.Code)
	}
	e.dir = e.photo
	if w := e.do("GET", "/v1/info", tok, nil, nil); w.Code != 200 {
		t.Fatalf("%d", w.Code)
	}
}

func TestTooManyKeys(t *testing.T) {
	e := newEnv(t)
	tok := e.pair(t)
	keys := make([]string, 1001)
	for i := range keys {
		keys[i] = strconv.Itoa(i)
	}
	if w := e.do("POST", "/v1/check", tok, js(map[string]any{"keys": keys}), nil); w.Code != 400 {
		t.Fatalf("%d", w.Code)
	}
}
