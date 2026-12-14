package main

import (
	"embed"
	"encoding/json"
	"errors"
	"html/template"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

func newHandler(lib *Library, name string) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/matches", localOnly(lib.searchHandler))
	mux.HandleFunc("POST /api/movies/{id}/match", localOnly(lib.matchHandler))
	mux.HandleFunc("GET /api/storage", localOnly(lib.storageHandler))
	mux.HandleFunc("POST /api/storage", localOnly(lib.storageHandler))
	mux.Handle("GET /web/", http.FileServerFS(browserAssets))

	mux.HandleFunc("GET /api/info", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{"name": name, "movies": lib.Count()})
	})
	mux.HandleFunc("GET /api/movies", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, lib.List())
	})
	mux.HandleFunc("GET /api/movies/{id}", func(w http.ResponseWriter, r *http.Request) {
		if m, ok := lib.Get(r.PathValue("id")); ok {
			writeJSON(w, http.StatusOK, m)
		} else {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": "no such movie"})
		}
	})
	// The desktop app calls this after renaming or deleting files so the list updates right away.
	mux.HandleFunc("POST /api/rescan", func(w http.ResponseWriter, r *http.Request) {
		lib.Scan()
		writeJSON(w, http.StatusOK, lib.List())
	})
	mux.HandleFunc("POST /api/movies/{id}/prepare", func(w http.ResponseWriter, r *http.Request) {
		m, err := lib.Prepare(r.PathValue("id"))
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": "no such movie"})
			return
		}
		writeJSON(w, http.StatusOK, m)
	})

	// Watch progress: the players report where they are every few seconds.
	mux.HandleFunc("PUT /api/movies/{id}/progress", func(w http.ResponseWriter, r *http.Request) {
		var body struct {
			Position float64 `json:"position"`
			Duration float64 `json:"duration"`
			Watched  bool    `json:"watched"` // played to the end, or "Mark as Watched"
		}
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&body); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "expected {position, duration}"})
			return
		}
		var m MovieView
		var err error
		if body.Watched {
			m, err = lib.SetWatched(r.PathValue("id"))
		} else {
			m, err = lib.SetProgress(r.PathValue("id"), body.Position, body.Duration)
		}
		writeMovie(w, m, err)
	})
	// "Start Over" and "Mark as Unwatched".
	mux.HandleFunc("DELETE /api/movies/{id}/progress", func(w http.ResponseWriter, r *http.Request) {
		m, err := lib.ClearProgress(r.PathValue("id"))
		writeMovie(w, m, err)
	})

	for _, kind := range []string{"poster", "backdrop"} {
		mux.HandleFunc("GET /"+kind+"/{id}", func(w http.ResponseWriter, r *http.Request) {
			path, err := lib.Picture(r.PathValue("id"), kind)
			if err != nil {
				http.NotFound(w, r)
				return
			}
			w.Header().Set("Cache-Control", "max-age=604800") // the URL changes with the picture
			http.ServeFile(w, r, path)
		})
	}

	var playLog playLogger
	mux.HandleFunc("GET /stream/{id}", func(w http.ResponseWriter, r *http.Request) {
		id := r.PathValue("id")
		path, m, release, err := lib.streamFile(id, r.Method == http.MethodGet)
		switch {
		case errors.Is(err, errNotFound):
			http.NotFound(w, r)
			return
		case path == "":
			writeJSON(w, http.StatusConflict, map[string]any{"error": "not ready yet", "status": m.Status})
			return
		}
		if release != nil {
			defer release()
		}
		f, err := os.Open(path)
		if err != nil {
			http.Error(w, "can't open the file", http.StatusInternalServerError)
			return
		}
		defer f.Close()
		fi, err := f.Stat()
		if err != nil {
			http.Error(w, "can't read the file", http.StatusInternalServerError)
			return
		}
		playLog.started(r, m)
		if strings.EqualFold(filepath.Ext(path), ".mov") {
			w.Header().Set("Content-Type", "video/quicktime")
		} else {
			w.Header().Set("Content-Type", "video/mp4")
		}
		// ServeContent handles Range requests, which players need to skip around.
		http.ServeContent(w, r, filepath.Base(path), fi.ModTime(), f)
	})

	mux.HandleFunc("GET /thumb/{id}", func(w http.ResponseWriter, r *http.Request) {
		path, err := lib.Thumb(r.PathValue("id"))
		if err != nil {
			if !errors.Is(err, errNotFound) {
				log.Printf("%v", err)
			}
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Cache-Control", "max-age=86400")
		http.ServeFile(w, r, path)
	})

	// Plays the movie's YouTube trailer. Served from here, not opened from a file, because
	// YouTube's player only plays on pages that have a web address.
	mux.HandleFunc("GET /trailer/{id}", func(w http.ResponseWriter, r *http.Request) {
		m, ok := lib.Get(r.PathValue("id"))
		if !ok || m.Trailer == "" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_ = trailerPage.Execute(w, m)
	})

	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_ = indexPage.ExecuteTemplate(w, "index.html", map[string]string{"Name": name})
	})
	return mux
}

func writeMovie(w http.ResponseWriter, m MovieView, err error) {
	switch {
	case errors.Is(err, errNotFound):
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "no such movie"})
	case err != nil:
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
	default:
		writeJSON(w, http.StatusOK, m)
	}
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

// playLogger logs "▶ Movie → device" once per viewing, not once per
// range request (players make many).
type playLogger struct {
	mu   sync.Mutex
	seen map[string]time.Time
}

func (p *playLogger) started(r *http.Request, m MovieView) {
	if r.Method != http.MethodGet {
		return
	}
	host, _, _ := net.SplitHostPort(r.RemoteAddr)
	key := host + "|" + m.ID
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.seen == nil {
		p.seen = map[string]time.Time{}
	}
	if time.Since(p.seen[key]) > 30*time.Minute {
		log.Printf("▶ %s → %s", m.Title, host)
	}
	p.seen[key] = time.Now()
}

var trailerPage = template.Must(template.New("trailer").Parse(`<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="strict-origin-when-cross-origin">
<title>{{.Title}} – Trailer</title>
<style>
  html, body { margin: 0; height: 100%; background: #000; overflow: hidden; }
  iframe { border: 0; width: 100%; height: 100%; display: block; }
</style>
</head>
<body>
<iframe src="https://www.youtube-nocookie.com/embed/{{.Trailer}}?autoplay=1&rel=0&playsinline=1&modestbranding=1"
  title="{{.Title}} trailer" allow="autoplay; encrypted-media; fullscreen; picture-in-picture"
  referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe>
</body>
</html>
`))

// Keep the browser client in the server binary for standalone installs.
//
//go:embed web/*
var browserAssets embed.FS

var indexPage = template.Must(template.ParseFS(browserAssets, "web/index.html"))
