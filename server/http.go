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
		_ = indexPage.Execute(w, map[string]string{"Name": name})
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
  #grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(160px, 1fr)); gap: 20px; }
  .card { cursor: pointer; }
  .pic { position: relative; }
  .card img { width: 100%; aspect-ratio: 2/3; object-fit: cover; border-radius: 8px; background: #222; display: block; }
  .bar { position: absolute; left: 8px; right: 8px; bottom: 8px; height: 4px; border-radius: 2px; background: rgba(255,255,255,.3); }
  .bar div { height: 100%; border-radius: 2px; background: #fff; }
  .check { position: absolute; top: 6px; right: 6px; background: rgba(0,0,0,.6); border-radius: 50%; width: 26px; height: 26px; text-align: center; line-height: 26px; font-size: 14px; }
  .credit { color: #777; font-size: 11px; margin-top: 32px; }
  .title { margin-top: 8px; font-size: 14px; }
  .sub { color: #999; font-size: 12px; margin-top: 2px; }
  .trailer { display: inline-block; color: #ccc; font-size: 12px; margin-top: 4px; text-decoration: none; }
  #player { position: fixed; inset: 0; background: #000; display: none; flex-direction: column; }
  #player video { flex: 1; width: 100%; min-height: 0; }
  #player button { position: absolute; top: 16px; right: 16px; z-index: 1; font-size: 16px; padding: 8px 14px; border-radius: 8px; border: 0; }
</style>
</head>
<body>
<h1>{{.Name}}</h1>
<div id="grid"></div>
<div class="credit" id="credit" hidden>Movie details and pictures from TMDB. This product uses the TMDB API but is not endorsed or certified by TMDB.</div>
<div id="player"><button onclick="closePlayer()">Close</button><video controls playsinline></video></div>
<script>
const grid = document.getElementById('grid');
const player = document.getElementById('player');
const video = player.querySelector('video');
const fmt = s => { const m = Math.round(s / 60); return m >= 60 ? Math.floor(m / 60) + ' h ' + (m % 60) + ' min' : m + ' min'; };
const label = m => m.status === 'ready' ? (m.position ? fmt(m.duration - m.position) + ' left' : fmt(m.duration))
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
    el.innerHTML = '<div class="pic"><img loading="lazy"></div><div class="title"></div><div class="sub"></div>';
    el.querySelector('img').src = m.posterURL || m.thumbURL;
    if (m.position && m.duration) {
      el.querySelector('.pic').insertAdjacentHTML('beforeend', '<div class="bar"><div></div></div>');
      el.querySelector('.bar div').style.width = Math.min(100, 100 * m.position / m.duration) + '%';
    } else if (m.watched) {
      el.querySelector('.pic').insertAdjacentHTML('beforeend', '<div class="check">✓</div>');
    }
    el.querySelector('.title').textContent = m.title + (m.year ? ' (' + m.year + ')' : '');
    el.querySelector('.sub').textContent = label(m);
    if (m.trailerURL) {
      const a = document.createElement('a');
      a.href = m.trailerURL; a.target = '_blank'; a.className = 'trailer'; a.textContent = '▶ Trailer';
      a.onclick = e => e.stopPropagation();
      el.appendChild(a);
    }
    el.onclick = () => open(m);
    grid.appendChild(el);
  }
  document.getElementById('credit').hidden = !movies.some(m => m.tmdbID);
  if (movies.some(m => m.status === 'preparing' || m.status === 'queued')) setTimeout(load, 2000);
}
// Report where playback is, so the TV (and this page) can pick up from there.
let playing = null, lastSaved = 0;
function save(watched) {
  if (!playing || !isFinite(video.duration)) return;
  lastSaved = Date.now();
  fetch('/api/movies/' + playing.id + '/progress', { method: 'PUT', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ position: video.currentTime, duration: video.duration, watched: !!watched }) });
}
video.addEventListener('timeupdate', () => { if (Date.now() - lastSaved > 10000) save(); });
video.addEventListener('pause', () => save());
video.addEventListener('ended', () => save(true));
async function open(m) {
  if (m.status !== 'ready') {
    await fetch('/api/movies/' + m.id + '/prepare', { method: 'POST' });
    return load();
  }
  playing = m;
  video.src = m.streamURL + (m.position ? '#t=' + Math.floor(m.position) : '');
  player.style.display = 'flex';
  video.play();
}
function closePlayer() { save(); playing = null; video.pause(); video.removeAttribute('src'); video.load(); player.style.display = 'none'; load(); }
load();
</script>
</body>
</html>
`))
