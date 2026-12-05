// Package pairpage serves the local (127.0.0.1 only) page with the pairing QR code.
package pairpage

import (
	"encoding/base64"
	"encoding/json"
	"html/template"
	"net"
	"net/http"
	"sort"
	"strings"

	qrcode "github.com/skip2/go-qrcode"
)

// Payload is the QR content; see docs/protocol.md.
type Payload struct {
	V     int      `json:"v"`
	PC    string   `json:"pc"`
	Addrs []string `json:"a"`
	Port  int      `json:"p"`
	FP    string   `json:"fp"`
	Code  string   `json:"c"`
}

type addr struct{ ip, iface string }

var virtualHints = []string{"vethernet", "virtual", "vmware", "virtualbox", "hyper-v", "wsl", "docker", "vpn", "tap", "tun", "zerotier", "tailscale", "radmin", "hamachi"}

// orderAddrs puts physical adapters first, then 192.168/10/172.16 in that order.
func orderAddrs(in []addr) []string {
	rank := func(a addr) int {
		r := 0
		low := strings.ToLower(a.iface)
		for _, h := range virtualHints {
			if strings.Contains(low, h) {
				r += 10
				break
			}
		}
		switch {
		case strings.HasPrefix(a.ip, "192.168."):
		case strings.HasPrefix(a.ip, "10."):
			r++
		default:
			r += 2
		}
		return r
	}
	sort.SliceStable(in, func(i, j int) bool { return rank(in[i]) < rank(in[j]) })
	out := make([]string, len(in))
	for i, a := range in {
		out[i] = a.ip
	}
	return out
}

// LocalIPv4s lists private IPv4 addresses of up interfaces, most likely LAN first.
func LocalIPv4s() []string {
	ifs, _ := net.Interfaces()
	var list []addr
	for _, ifc := range ifs {
		if ifc.Flags&net.FlagUp == 0 || ifc.Flags&net.FlagLoopback != 0 {
			continue
		}
		as, _ := ifc.Addrs()
		for _, a := range as {
			n, ok := a.(*net.IPNet)
			if !ok {
				continue
			}
			ip := n.IP.To4()
			if ip == nil || !ip.IsPrivate() {
				continue // skips loopback, 169.254 link-local and public
			}
			list = append(list, addr{ip.String(), ifc.Name})
		}
	}
	return orderAddrs(list)
}

var page = template.Must(template.New("p").Parse(`<!doctype html>
<html lang="ru"><head><meta charset="utf-8"><meta http-equiv="refresh" content="540">
<title>Photo Sync — подключить телефон</title>
<style>body{font-family:system-ui,sans-serif;text-align:center;margin:40px;color:#222}
img{width:360px;height:360px;image-rendering:pixelated}p{font-size:18px}.s{color:#666;font-size:14px}</style>
</head><body>
<h1>Подключить телефон</h1>
<p>Отсканируйте код в приложении Photo Sync на телефоне</p>
<img src="data:image/png;base64,{{.QR}}" alt="QR-код">
<p class="s">Компьютер: {{.PC}} · Код действует 10 минут, страница обновит его сама</p>
</body></html>`))

// Handler serves "/" (QR page) and "/payload.json". Every request makes a new code.
func Handler(build func() Payload) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		p := build()
		b, _ := json.Marshal(p)
		png, err := qrcode.Encode(string(b), qrcode.Medium, 512)
		if err != nil {
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		page.Execute(w, map[string]any{"QR": base64.StdEncoding.EncodeToString(png), "PC": p.PC})
	})
	mux.HandleFunc("GET /payload.json", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		json.NewEncoder(w).Encode(build())
	})
	return localOnly(mux)
}

// localOnly refuses requests that did not come from this PC's own browser
// tab or a local tool: a foreign Host header means DNS rebinding, and a
// cross-site fetch means some web page is trying to read or reset the code.
func localOnly(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host := r.Host
		if h, _, err := net.SplitHostPort(host); err == nil {
			host = h
		}
		site := r.Header.Get("Sec-Fetch-Site")
		if (host != "127.0.0.1" && host != "localhost") || (site != "" && site != "none" && site != "same-origin") {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}
