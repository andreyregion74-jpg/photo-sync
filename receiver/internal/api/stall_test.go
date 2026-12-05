package api

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// A phone that drops off Wi-Fi mid-upload must not block its own resume.
func TestStalledPutDoesNotBlockResume(t *testing.T) {
	old := idleTimeout
	idleTimeout = 30 * time.Second // long: the resume must not wait for it
	defer func() { idleTimeout = old }()
	e := newEnv(t)
	tok := e.pair(t)
	srv := httptest.NewServer(e.h)
	defer srv.Close()

	data := bytes.Repeat([]byte("v"), 1000)
	md := meta(data)
	w := e.do("POST", "/v1/uploads", tok, js(md), nil)
	var b struct{ ID string }
	json.Unmarshal(w.Body.Bytes(), &b)

	conn, err := net.Dial("tcp", strings.TrimPrefix(srv.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	fmt.Fprintf(conn, "PUT /v1/uploads/%s HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer %s\r\nUpload-Offset: 0\r\nContent-Length: 1000\r\n\r\n", b.ID, tok)
	conn.Write(data[:100]) // then go silent, like a phone that lost Wi-Fi
	time.Sleep(300 * time.Millisecond)

	done := make(chan string, 1)
	go func() {
		req, _ := http.NewRequest("POST", srv.URL+"/v1/uploads", bytes.NewReader(js(md)))
		req.Header.Set("Authorization", "Bearer "+tok)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			done <- err.Error()
			return
		}
		defer resp.Body.Close()
		line, _ := bufio.NewReader(resp.Body).ReadString('\n')
		done <- line
	}()
	select {
	case got := <-done:
		if !strings.Contains(got, `"offset":100`) {
			t.Fatalf("resume answer %q", got)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("resume blocked by the stalled upload")
	}
}

// A connection that goes silent is cut after the idle timeout even if no
// resume ever comes (frees the goroutine; covers trickled /v1/pair bodies too).
func TestSilentPutTimesOut(t *testing.T) {
	old := idleTimeout
	idleTimeout = 300 * time.Millisecond
	defer func() { idleTimeout = old }()
	e := newEnv(t)
	tok := e.pair(t)
	srv := httptest.NewServer(e.h)
	defer srv.Close()
	data := bytes.Repeat([]byte("v"), 1000)
	w := e.do("POST", "/v1/uploads", tok, js(meta(data)), nil)
	var b struct{ ID string }
	json.Unmarshal(w.Body.Bytes(), &b)
	conn, _ := net.Dial("tcp", strings.TrimPrefix(srv.URL, "http://"))
	defer conn.Close()
	fmt.Fprintf(conn, "PUT /v1/uploads/%s HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer %s\r\nUpload-Offset: 0\r\nContent-Length: 1000\r\n\r\n", b.ID, tok)
	conn.Write(data[:100])
	conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	resp, err := http.ReadResponse(bufio.NewReader(conn), nil)
	if err != nil {
		t.Fatalf("server did not answer or close in time: %v", err)
	}
	resp.Body.Close()
}
