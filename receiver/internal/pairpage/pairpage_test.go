package pairpage

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func sample() Payload {
	return Payload{V: 1, PC: "PC <b>", Addrs: []string{"192.168.1.10"}, Port: 47833, FP: "ab", Code: "ABCD2345"}
}

// local builds a request as the PC's own browser sends it.
func local(path string) *http.Request {
	r := httptest.NewRequest("GET", path, nil)
	r.Host = "127.0.0.1:47834"
	return r
}

func TestPayloadJSON(t *testing.T) {
	b, _ := json.Marshal(sample())
	var m map[string]any
	json.Unmarshal(b, &m)
	for _, k := range []string{"v", "pc", "a", "p", "fp", "c"} {
		if _, ok := m[k]; !ok {
			t.Errorf("missing %q in %s", k, b)
		}
	}
	if m["v"].(float64) != 1 {
		t.Fatal("v")
	}
}

func TestPageHasQR(t *testing.T) {
	w := httptest.NewRecorder()
	Handler(sample).ServeHTTP(w, local("/"))
	body := w.Body.String()
	if w.Code != 200 || !strings.HasPrefix(w.Header().Get("Content-Type"), "text/html") ||
		!strings.Contains(body, `<img src="data:image/png;base64,`) {
		t.Fatalf("%d %s", w.Code, body)
	}
	if strings.Contains(body, "PC <b>") {
		t.Fatal("pc name not escaped")
	}
}

func TestPayloadRoute(t *testing.T) {
	w := httptest.NewRecorder()
	Handler(sample).ServeHTTP(w, local("/payload.json"))
	var p Payload
	if err := json.Unmarshal(w.Body.Bytes(), &p); err != nil || w.Code != 200 || p.Code == "" {
		t.Fatalf("%d %s", w.Code, w.Body)
	}
}

func TestOrderAddrs(t *testing.T) {
	got := orderAddrs([]addr{{"172.30.199.246", "vEthernet (WSL)"}, {"10.0.0.5", "Ethernet"}, {"192.168.1.126", "Wi-Fi"}})
	want := []string{"192.168.1.126", "10.0.0.5", "172.30.199.246"}
	if strings.Join(got, ",") != strings.Join(want, ",") {
		t.Fatalf("%v", got)
	}
}

func TestRejectsForeignHostAndCrossSite(t *testing.T) {
	codes := 0
	h := Handler(func() Payload { codes++; return sample() })
	for _, tc := range []struct {
		host, site string
		want       int
	}{
		{"evil.example:47834", "", 403},         // DNS rebinding
		{"127.0.0.1:47834", "cross-site", 403},  // <img src> from a web page
		{"127.0.0.1:47834", "none", 200},        // opened from the tray menu
		{"localhost:47834", "same-origin", 200}, // the page refreshing itself
		{"127.0.0.1:47834", "", 200},            // smoke script / curl
	} {
		for _, path := range []string{"/", "/payload.json"} {
			r := httptest.NewRequest("GET", path, nil)
			r.Host = tc.host
			if tc.site != "" {
				r.Header.Set("Sec-Fetch-Site", tc.site)
			}
			w := httptest.NewRecorder()
			before := codes
			h.ServeHTTP(w, r)
			if w.Code != tc.want {
				t.Errorf("%s host=%s site=%s → %d, want %d", path, tc.host, tc.site, w.Code, tc.want)
			}
			if tc.want == 403 && codes != before {
				t.Errorf("%s host=%s site=%s minted a code", path, tc.host, tc.site)
			}
		}
	}
}
