package main

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

func (l *Library) matchPath(id string) string { return filepath.Join(l.data, "match-"+id+".json") }

// Manual matches belong to the movie, independently of the shared
// title/year lookup cache. Never change another movie with the same title.
func (l *Library) loadMatch(m *Movie) {
	var meta Meta
	if b, err := os.ReadFile(l.matchPath(m.ID)); err == nil && json.Unmarshal(b, &meta) == nil && meta.TMDBID > 0 {
		m.Meta, m.Manual = &meta, true
	} else if m.Episode == nil {
		m.Meta = l.tmdb.Cached(m.Title, m.Year)
	}
}

func (l *Library) searchHandler(w http.ResponseWriter, r *http.Request) {
	title := strings.TrimSpace(r.URL.Query().Get("title"))
	if title == "" || len(title) > 512 {
		http.Error(w, "Enter a title", 400)
		return
	}
	if !l.tmdb.Enabled() {
		http.Error(w, "TMDB is unavailable", 503)
		return
	}
	results, err := l.tmdb.search(title, 0)
	if err != nil {
		http.Error(w, "TMDB search failed", 502)
		return
	}
	if results == nil {
		results = []searchResult{}
	}
	writeJSON(w, 200, results)
}

func (l *Library) matchHandler(w http.ResponseWriter, r *http.Request) {
	id := r.PathValue("id")
	target, err := strconv.Atoi(r.URL.Query().Get("tmdb"))
	if err != nil || target < 0 {
		http.Error(w, "Invalid movie number", 400)
		return
	}
	if _, ok := l.Get(id); !ok {
		http.NotFound(w, r)
		return
	}
	var meta *Meta
	if target > 0 {
		if !l.tmdb.Enabled() {
			http.Error(w, "TMDB is unavailable", 503)
			return
		}
		meta, err = l.tmdb.details(target)
		if err != nil || meta.TMDBID != target {
			http.Error(w, "Couldn't fetch movie details", 502)
			return
		}
		if err = os.MkdirAll(l.tmdb.dir, 0755); err != nil {
			http.Error(w, "Couldn't create image cache", 500)
			return
		}
		l.tmdb.pictures(meta)
	}
	// Don't hold locks across network calls. Serialize the file update with
	// scans so an in-flight rename can't restore the previous choice.
	l.scanMu.Lock()
	defer l.scanMu.Unlock()
	l.mu.Lock()
	defer l.mu.Unlock()
	m := l.movies[id]
	if m == nil {
		http.NotFound(w, r)
		return
	}
	path := l.matchPath(id)
	if meta != nil {
		var b []byte
		b, err = json.Marshal(meta)
		if err == nil {
			err = os.WriteFile(path+".tmp", b, 0600)
		}
		if err == nil {
			err = os.Rename(path+".tmp", path)
		}
	} else {
		err = os.Remove(path)
		if os.IsNotExist(err) {
			err = nil
		}
	}
	if err != nil {
		http.Error(w, "Couldn't save movie match", 500)
		return
	}
	m.Manual = meta != nil
	if meta == nil && m.Episode == nil {
		meta = l.tmdb.Cached(m.Title, m.Year)
		select {
		case l.metaWake <- struct{}{}:
		default:
		}
	}
	m.Meta = meta
	writeJSON(w, 200, l.view(m))
}
