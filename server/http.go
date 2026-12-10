package main

import (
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

	var playLog playLogger
	mux.HandleFunc("GET /stream/{id}", func(w http.ResponseWriter, r *http.Request) {
		path, m, err := lib.StreamFile(r.PathValue("id"))
		switch {
		case errors.Is(err, errNotFound):
			http.NotFound(w, r)
			return
		case path == "":
			writeJSON(w, http.StatusConflict, map[string]any{"error": "not ready yet", "status": m.Status})
			return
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

	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_ = indexPage.Execute(w, map[string]string{"Name": name})
	})
	return mux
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

// A small page for watching in a browser (phones, laptops). The TV app uses the API.
var indexPage = template.Must(template.New("index").Parse(`<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{{.Name}}</title>
<style>
  :root { color-scheme: dark; font-family: -apple-system, system-ui, sans-serif; }
  body { margin: 0; padding: 24px; background: #111; color: #eee; }
  h1 { font-size: 22px; font-weight: 600; margin: 0 0 20px; }
  #grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(220px, 1fr)); gap: 20px; }
  .card { cursor: pointer; }
  .card img { width: 100%; aspect-ratio: 16/9; object-fit: cover; border-radius: 8px; background: #222; display: block; }
  .title { margin-top: 8px; font-size: 14px; }
  .sub { color: #999; font-size: 12px; margin-top: 2px; }
  #player { position: fixed; inset: 0; background: #000; display: none; flex-direction: column; }
  #player video { flex: 1; width: 100%; min-height: 0; }
  #player button { position: absolute; top: 16px; right: 16px; z-index: 1; font-size: 16px; padding: 8px 14px; border-radius: 8px; border: 0; }
</style>
</head>
<body>
<h1>{{.Name}}</h1>
<div id="grid"></div>
<div id="player"><button onclick="closePlayer()">Close</button><video controls playsinline></video></div>
<script>
const grid = document.getElementById('grid');
const player = document.getElementById('player');
const video = player.querySelector('video');
const fmt = s => { const m = Math.round(s / 60); return m >= 60 ? Math.floor(m / 60) + ' h ' + (m % 60) + ' min' : m + ' min'; };
const label = m => m.status === 'ready' ? fmt(m.duration)
  : m.status === 'preparing' ? 'Preparing… ' + Math.round(m.progress * 100) + '%'
  : m.status === 'queued' ? 'Waiting to prepare'
  : m.status === 'failed' ? 'Can’t play: ' + (m.error || 'error')
  : fmt(m.duration) + ' · needs preparing first';

async function load() {
  const movies = await (await fetch('/api/movies')).json();
  grid.innerHTML = '';
  for (const m of movies) {
    const el = document.createElement('div');
    el.className = 'card';
    el.innerHTML = '<img loading="lazy"><div class="title"></div><div class="sub"></div>';
    el.querySelector('img').src = m.thumbURL;
    el.querySelector('.title').textContent = m.title + (m.year ? ' (' + m.year + ')' : '');
    el.querySelector('.sub').textContent = label(m);
    el.onclick = () => open(m);
    grid.appendChild(el);
  }
  if (movies.some(m => m.status === 'preparing' || m.status === 'queued')) setTimeout(load, 2000);
}
async function open(m) {
  if (m.status !== 'ready') {
    await fetch('/api/movies/' + m.id + '/prepare', { method: 'POST' });
    return load();
  }
  video.src = m.streamURL;
  player.style.display = 'flex';
  video.play();
}
function closePlayer() { video.pause(); video.removeAttribute('src'); video.load(); player.style.display = 'none'; }
load();
</script>
</body>
</html>
`))
