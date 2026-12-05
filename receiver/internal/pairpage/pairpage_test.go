package pairpage

import (
	"encoding/json"
	"net/http/httptest"
	"strings"
	"testing"
)

func sample() Payload {
	return Payload{V: 1, PC: "PC <b>", Addrs: []string{"192.168.1.10"}, Port: 47833, FP: "ab", Code: "ABCD2345"}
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
	Handler(sample).ServeHTTP(w, httptest.NewRequest("GET", "/", nil))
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
	Handler(sample).ServeHTTP(w, httptest.NewRequest("GET", "/payload.json", nil))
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
