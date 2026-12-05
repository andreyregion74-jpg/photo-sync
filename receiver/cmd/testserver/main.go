// Command testserver runs the receiver API on 127.0.0.1 with throwaway
// state, for the phone app's contract tests. It prints one JSON line
// {"api_port","pair_port","fp","dir"} and exits when stdin closes.
package main

import (
	"crypto/tls"
	"encoding/json"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"photosync/internal/api"
	"photosync/internal/certs"
	"photosync/internal/index"
	"photosync/internal/pairing"
	"photosync/internal/pairpage"
	"photosync/internal/upload"
)

func main() {
	root, err := os.MkdirTemp("", "photosync-testserver-")
	if err != nil {
		log.Fatal(err)
	}
	defer os.RemoveAll(root)
	state, photos := filepath.Join(root, "state"), filepath.Join(root, "photos")
	for _, d := range []string{state, photos} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			log.Fatal(err)
		}
	}
	cert, fp, err := certs.Ensure(state)
	if err != nil {
		log.Fatal(err)
	}
	ps, err := pairing.Open(filepath.Join(state, "phones.json"), time.Now)
	if err != nil {
		log.Fatal(err)
	}
	idx, err := index.Open(filepath.Join(state, "index.jsonl"))
	if err != nil {
		log.Fatal(err)
	}
	defer idx.Close()

	apiLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	pairLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	apiPort := apiLn.Addr().(*net.TCPAddr).Port
	apiSrv := &http.Server{
		Handler:   api.Handler("TEST-PC", ps, idx, upload.New(photos, idx), func() string { return photos }),
		TLSConfig: &tls.Config{Certificates: []tls.Certificate{cert}},
	}
	go apiSrv.ServeTLS(apiLn, "", "")
	build := func() pairpage.Payload {
		return pairpage.Payload{V: 1, PC: "TEST-PC", Addrs: []string{"127.0.0.1"}, Port: apiPort, FP: fp, Code: ps.NewCode()}
	}
	go http.Serve(pairLn, pairpage.Handler(build))

	json.NewEncoder(os.Stdout).Encode(map[string]any{
		"api_port": apiPort, "pair_port": pairLn.Addr().(*net.TCPAddr).Port, "fp": fp, "dir": photos,
	})
	io.Copy(io.Discard, os.Stdin) // run until the test closes stdin
	apiSrv.Close()
}
