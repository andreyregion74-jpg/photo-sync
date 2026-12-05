// Package api is the HTTPS API the phone talks to. See docs/protocol.md.
package api

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"photosync/internal/index"
	"photosync/internal/pairing"
	"photosync/internal/upload"
)

// Version is reported by /v1/info.
const Version = "0.1.0"

const (
	maxJSON      = 1 << 20
	maxCheckKeys = 1000
	maxPhoneName = 64
)

type server struct {
	pc       string
	ps       *pairing.Store
	idx      *index.Index
	up       *upload.Manager
	photoDir func() string
}

// Handler builds the API. photoDir is checked on every request so an
// unplugged drive gives 503 and recovers without a restart.
func Handler(pc string, ps *pairing.Store, idx *index.Index, up *upload.Manager, photoDir func() string) http.Handler {
	s := &server{pc, ps, idx, up, photoDir}
	mux := http.NewServeMux()
	mux.HandleFunc("POST /v1/pair", s.pair)
	mux.Handle("GET /v1/info", s.auth(s.info))
	mux.Handle("POST /v1/check", s.auth(s.check))
	mux.Handle("POST /v1/uploads", s.auth(s.begin))
	mux.Handle("PUT /v1/uploads/{id}", s.auth(s.write))
	return mux
}

func reply(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

func fail(w http.ResponseWriter, code int, msg string) {
	reply(w, code, map[string]string{"error": msg})
}

func readJSON(w http.ResponseWriter, r *http.Request, v any) bool {
	rc := http.NewResponseController(w)
	rc.SetReadDeadline(time.Now().Add(idleTimeout))
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxJSON)).Decode(v); err != nil {
		fail(w, http.StatusBadRequest, "bad_json") // deadline stays: a trickled body cannot hang the drain
		return false
	}
	rc.SetReadDeadline(time.Time{})
	return true
}

func (s *server) auth(next http.HandlerFunc) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tok, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if !ok || !s.ps.Valid(tok) {
			fail(w, http.StatusUnauthorized, "unauthorized")
			return
		}
		if fi, err := os.Stat(s.photoDir()); err != nil || !fi.IsDir() {
			fail(w, http.StatusServiceUnavailable, "photo_dir_unavailable")
			return
		}
		next(w, r)
	})
}

func (s *server) pair(w http.ResponseWriter, r *http.Request) {
	var in struct{ Code, Phone string }
	if !readJSON(w, r, &in) {
		return
	}
	name := strings.TrimSpace(in.Phone)
	if r := []rune(name); len(r) > maxPhoneName {
		name = string(r[:maxPhoneName])
	}
	if name == "" {
		name = "Телефон"
	}
	tok, err := s.ps.Redeem(strings.ToUpper(strings.TrimSpace(in.Code)), name)
	if errors.Is(err, pairing.ErrBadCode) || errors.Is(err, pairing.ErrExpired) {
		fail(w, http.StatusUnauthorized, "bad_code")
		return
	}
	if err != nil {
		fail(w, http.StatusInternalServerError, "internal")
		return
	}
	reply(w, http.StatusOK, map[string]string{"token": tok, "pc": s.pc})
}

func (s *server) info(w http.ResponseWriter, r *http.Request) {
	reply(w, http.StatusOK, map[string]string{"pc": s.pc, "version": Version})
}

func (s *server) check(w http.ResponseWriter, r *http.Request) {
	var in struct{ Keys []string }
	if !readJSON(w, r, &in) {
		return
	}
	if len(in.Keys) > maxCheckKeys {
		fail(w, http.StatusBadRequest, "too_many_keys")
		return
	}
	missing := []string{}
	for _, k := range in.Keys {
		if !s.idx.HasKey(k) {
			missing = append(missing, k)
		}
	}
	reply(w, http.StatusOK, map[string][]string{"missing": missing})
}

func (s *server) begin(w http.ResponseWriter, r *http.Request) {
	var m upload.Meta
	if !readJSON(w, r, &m) {
		return
	}
	id, off, exists, err := s.up.Begin(m)
	switch {
	case errors.Is(err, upload.ErrBadMeta):
		fail(w, http.StatusBadRequest, "bad_meta")
	case err != nil:
		fail(w, http.StatusInternalServerError, "internal")
	case exists:
		reply(w, http.StatusOK, map[string]bool{"exists": true})
	default:
		reply(w, http.StatusOK, map[string]any{"id": id, "offset": off})
	}
}

func (s *server) write(w http.ResponseWriter, r *http.Request) {
	off, err := strconv.ParseInt(r.Header.Get("Upload-Offset"), 10, 64)
	if err != nil || off < 0 {
		fail(w, http.StatusBadRequest, "bad_offset")
		return
	}
	body := newIdleBody(w, r.Body)
	n, res, err := s.up.Write(r.PathValue("id"), off, body, body.abort)
	if err == nil {
		// Body fully read: lift the deadline for the next keep-alive request.
		// On error it stays, so the server's drain of the unread body cannot hang.
		body.rc.SetReadDeadline(time.Time{})
	}
	switch {
	case errors.Is(err, upload.ErrOffset):
		reply(w, http.StatusConflict, map[string]int64{"offset": n})
	case errors.Is(err, upload.ErrUnknownID):
		fail(w, http.StatusNotFound, "unknown_id")
	case errors.Is(err, upload.ErrHashMismatch):
		fail(w, http.StatusUnprocessableEntity, "hash_mismatch")
	case errors.Is(err, upload.ErrTooLarge):
		fail(w, http.StatusUnprocessableEntity, "too_large")
	case err != nil:
		reply(w, http.StatusInternalServerError, map[string]any{"error": "internal", "offset": n})
	case res != nil:
		reply(w, http.StatusOK, map[string]any{"done": true, "path": res.Path, "duplicate": res.Duplicate})
	default:
		reply(w, http.StatusOK, map[string]int64{"offset": n})
	}
}

// idleTimeout cuts a request whose body stops arriving (phone left Wi-Fi).
var idleTimeout = 60 * time.Second

// idleBody renews the connection's read deadline before every read, so a
// body that stops arriving fails after idleTimeout, and abort() makes a read
// that is already blocked return at once.
type idleBody struct {
	r       io.Reader
	rc      *http.ResponseController
	aborted atomic.Bool
}

func newIdleBody(w http.ResponseWriter, r io.Reader) *idleBody {
	return &idleBody{r: r, rc: http.NewResponseController(w)}
}

var errAborted = errors.New("api: upload replaced by a newer request")

func (b *idleBody) Read(p []byte) (int, error) {
	b.rc.SetReadDeadline(time.Now().Add(idleTimeout))
	if b.aborted.Load() { // checked after setting: abort's deadline always wins
		return 0, errAborted
	}
	return b.r.Read(p)
}

func (b *idleBody) abort() {
	b.aborted.Store(true)
	b.rc.SetReadDeadline(time.Now())
}
