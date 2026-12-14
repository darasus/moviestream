package main

import (
	"errors"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"time"
)

type storageInfo struct {
	Bytes     int64 `json:"bytes"`
	Copies    int   `json:"copies"`
	Automatic bool  `json:"automatic"`
}

// These controls are only for the native app. Require a custom header
// and reject requests from browser origins, including other local pages.
func localOnly(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		host, _, _ := net.SplitHostPort(r.RemoteAddr)
		if !net.ParseIP(host).IsLoopback() || r.Header.Get("Origin") != "" || r.Header.Get("X-MovieStream-Desktop") != "1" {
			http.Error(w, "Desktop only", http.StatusForbidden)
			return
		}
		next(w, r)
	}
}

func (l *Library) onDemandPath() string { return filepath.Join(l.data, "on-demand-"+shortHash(l.root)) }

func (l *Library) automatic(enable bool) error {
	l.mu.Lock()
	defer l.mu.Unlock()
	if enable {
		if err := os.Remove(l.onDemandPath()); err != nil && !os.IsNotExist(err) {
			return err
		}
		l.queueSettled()
		l.signal()
	} else {
		if err := os.WriteFile(l.onDemandPath(), nil, 0600); err != nil {
			return err
		}
		// Keep the running conversion and movies requested by viewers.
		keep := l.queue[:0]
		for _, id := range l.queue {
			m := l.movies[id]
			if m.Requested {
				keep = append(keep, id)
			} else {
				m.Status = StatusNeedsPrep
			}
		}
		l.queue = keep
		l.numberQueue()
	}
	l.prepareAll = enable
	return nil
}

var cacheName = regexp.MustCompile("^(v2-)?[0-9a-f]{12}$")

// Include stale copies from removed movies, but never follow links or
// remove a directory, original, poster, metadata, or watch history.
func (l *Library) storage(action string) (storageInfo, error) {
	l.scanMu.Lock()
	defer l.scanMu.Unlock()
	var info storageInfo
	switch action {
	case "automatic", "on-demand", "clear":
		if err := l.automatic(action == "automatic"); err != nil {
			return info, err
		}
	case "":
	default:
		return info, errors.New("unknown storage action")
	}
	info.Automatic = l.prepareAll
	entries, err := os.ReadDir(l.cache)
	if err != nil {
		return info, err
	}
	for _, entry := range entries {
		id := entry.Name()
		if !entry.IsDir() || !cacheName.MatchString(id) || !fileExists(filepath.Join(l.cacheDir(id), "stamp")) {
			continue
		}
		for _, name := range []string{"movie.mp4", "movie.partial.mp4"} {
			path := filepath.Join(l.cacheDir(id), name)
			stat, err := os.Lstat(path)
			if err != nil || !stat.Mode().IsRegular() {
				continue
			}
			l.mu.Lock()
			m := l.movies[id]
			if m != nil && m.Status == StatusPreparing {
				l.mu.Unlock()
				continue
			}
			if action == "clear" && !l.playback.busy(id) {
				err = os.Remove(path)
				if err == nil && name == "movie.mp4" && m != nil && !m.Direct && m.Status == StatusReady {
					m.Status, m.Progress, m.Found = StatusNeedsPrep, 0, time.Now()
				}
				l.mu.Unlock()
				if err != nil && !os.IsNotExist(err) {
					return info, err
				}
				continue
			}
			l.mu.Unlock()
			info.Bytes += stat.Size()
			info.Copies++
		}
	}
	return info, nil
}

func (l *Library) storageHandler(w http.ResponseWriter, r *http.Request) {
	action := ""
	if r.Method == http.MethodPost {
		action = r.URL.Query().Get("action")
	}
	info, err := l.storage(action)
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	writeJSON(w, http.StatusOK, info)
}
