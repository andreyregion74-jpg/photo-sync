// Command photosync is the Windows tray receiver for Photo Sync.
package main

import (
	"crypto/tls"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"fyne.io/systray"
	"github.com/sqweek/dialog"
	"golang.org/x/sys/windows"

	"photosync/internal/api"
	"photosync/internal/autostart"
	"photosync/internal/certs"
	"photosync/internal/config"
	"photosync/internal/discovery"
	"photosync/internal/index"
	"photosync/internal/pairing"
	"photosync/internal/pairpage"
	"photosync/internal/upload"
)

const title = "Photo Sync"

var instanceMutex windows.Handle // held for the process lifetime

func main() {
	appDir, err := config.AppDir()
	if err != nil {
		fatal("Не удалось открыть папку настроек: %v", err)
	}
	if f, err := os.OpenFile(filepath.Join(appDir, "photosync.log"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600); err == nil {
		log.SetOutput(f)
	}
	cfg, err := config.Load(appDir)
	if err != nil {
		log.Printf("config: %v (using defaults)", err)
	}
	if !singleInstance() {
		open(pairURL(cfg))
		return
	}
	if cfg.PhotoDir == "" {
		cfg.PhotoDir = chooseFolder()
		if err := config.Save(appDir, cfg); err != nil {
			fatal("Не удалось сохранить настройки: %v", err)
		}
		if exe, err := os.Executable(); err == nil {
			if err := autostart.Enable(exe); err != nil {
				log.Printf("autostart: %v", err)
			}
		}
	}

	cert, fp, err := certs.Ensure(appDir)
	if err != nil {
		fatal("Не удалось создать сертификат: %v", err)
	}
	ps, err := pairing.Open(filepath.Join(appDir, "phones.json"), time.Now)
	if err != nil {
		fatal("Не удалось прочитать список телефонов: %v", err)
	}
	idx, err := index.Open(filepath.Join(appDir, "index.jsonl"))
	if err != nil {
		fatal("Не удалось открыть индекс файлов: %v", err)
	}
	up := upload.New(cfg.PhotoDir, idx)

	apiLn, err := net.Listen("tcp", fmt.Sprintf(":%d", cfg.Port))
	if err != nil {
		fatal("Порт %d занят: Photo Sync уже запущен или порт занят другой программой.", cfg.Port)
	}
	pairLn, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", cfg.PairPort))
	if err != nil {
		fatal("Порт %d занят другой программой.", cfg.PairPort)
	}
	apiSrv := &http.Server{
		Handler:           api.Handler(cfg.PCName, ps, idx, up, func() string { return cfg.PhotoDir }),
		TLSConfig:         &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12},
		ReadHeaderTimeout: 15 * time.Second,
		IdleTimeout:       2 * time.Minute,
	}
	go func() { log.Printf("api: %v", apiSrv.ServeTLS(apiLn, "", "")) }()
	build := func() pairpage.Payload {
		return pairpage.Payload{V: 1, PC: cfg.PCName, Addrs: pairpage.LocalIPv4s(), Port: cfg.Port, FP: fp, Code: ps.NewCode()}
	}
	pairSrv := &http.Server{Handler: pairpage.Handler(build), ReadHeaderTimeout: 10 * time.Second}
	go func() { log.Printf("pair page: %v", pairSrv.Serve(pairLn)) }()
	stopMDNS := func() {}
	if stop, err := discovery.Advertise(cfg.PCName, cfg.Port, fp); err != nil {
		log.Printf("mdns: %v", err)
	} else {
		stopMDNS = stop
	}
	log.Printf("started: port %d, folder %s, fp %s", cfg.Port, cfg.PhotoDir, fp)

	systray.Run(func() { tray(cfg, ps, idx) }, func() {
		stopMDNS()
		apiSrv.Close()
		pairSrv.Close()
		idx.Close()
	})
}

func tray(cfg config.Config, ps *pairing.Store, idx *index.Index) {
	systray.SetIcon(trayIcon())
	tip := func() { systray.SetTooltip(fmt.Sprintf("%s — принято файлов: %d", title, idx.Count())) }
	tip()
	connect := systray.AddMenuItem("Подключить телефон", "Показать QR-код для телефона")
	folder := systray.AddMenuItem("Открыть папку", cfg.PhotoDir)
	unpair := systray.AddMenuItem("Отключить телефоны", "Забыть все подключённые телефоны")
	systray.AddSeparator()
	quit := systray.AddMenuItem("Выход", "")
	go func() {
		t := time.NewTicker(5 * time.Second)
		for {
			select {
			case <-t.C:
				tip()
			case <-connect.ClickedCh:
				open(pairURL(cfg))
			case <-folder.ClickedCh:
				open(cfg.PhotoDir)
			case <-unpair.ClickedCh:
				if dialog.Message("Отключить все телефоны? Чтобы снова отправлять фото, телефону нужно будет заново отсканировать QR-код.").Title(title).YesNo() {
					if err := ps.RemoveAll(); err != nil {
						dialog.Message("Не удалось отключить телефоны: %v", err).Title(title).Error()
					}
				}
			case <-quit.ClickedCh:
				systray.Quit()
				return
			}
		}
	}()
}

// chooseFolder asks for an empty folder until the user picks one or cancels.
func chooseFolder() string {
	msg := "Выберите пустую папку для фото с телефона"
	for {
		dir, err := dialog.Directory().Title(msg).Browse()
		if errors.Is(err, dialog.ErrCancelled) {
			os.Exit(0)
		}
		if err != nil {
			fatal("Не удалось открыть выбор папки: %v", err)
		}
		entries, err := os.ReadDir(dir)
		if err == nil && len(entries) == 0 {
			return dir
		}
		dialog.Message("Папка «%s» не пустая. Выберите пустую папку или создайте новую.", dir).Title(title).Info()
	}
}

func singleInstance() bool {
	name, _ := windows.UTF16PtrFromString(`Local\PhotoSync`)
	h, err := windows.CreateMutex(nil, false, name)
	if errors.Is(err, windows.ERROR_ALREADY_EXISTS) {
		return false
	}
	instanceMutex = h
	return true
}

func pairURL(cfg config.Config) string { return fmt.Sprintf("http://127.0.0.1:%d/", cfg.PairPort) }

func open(target string) {
	verb, _ := windows.UTF16PtrFromString("open")
	t, _ := windows.UTF16PtrFromString(target)
	windows.ShellExecute(0, verb, t, nil, nil, windows.SW_SHOWNORMAL)
}

func fatal(format string, args ...any) {
	log.Printf(format, args...)
	dialog.Message(format, args...).Title(title).Error()
	os.Exit(1)
}
