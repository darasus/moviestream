package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// fakeTMDB answers like TMDB for two movies called "Heat": 1995 and a 1986 one.
func fakeTMDB(t *testing.T, token string) (*TMDB, *[]string) {
	var asked []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked = append(asked, r.URL.Path+"?"+r.URL.RawQuery)
		// Pictures come from a CDN that needs no key; the API does.
		if !strings.HasPrefix(r.URL.Path, "/img/") &&
			r.Header.Get("Authorization") != "Bearer "+token && r.URL.Query().Get("api_key") != token {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		switch {
		case r.URL.Path == "/search/movie" && r.URL.Query().Get("query") == "Heat":
			_ = json.NewEncoder(w).Encode(map[string]any{"results": []map[string]any{
				{"id": 1, "title": "Heat", "release_date": "1986-03-14"},
				{"id": 949, "title": "Heat", "release_date": "1995-12-15"},
			}})
		case r.URL.Path == "/search/movie":
			_, _ = w.Write([]byte(`{"results": []}`))
		case r.URL.Path == "/movie/949":
			_, _ = w.Write([]byte(`{"id": 949, "title": "Heat", "release_date": "1995-12-15",
				"overview": "A group of high-end professional thieves…", "runtime": 170,
				"vote_average": 7.9, "vote_count": 7000, "poster_path": "/heat.jpg",
				"backdrop_path": "/heat-wide.jpg", "genres": [{"name": "Crime"}, {"name": "Drama"}],
				"videos": ` + heatVideos + `}`))
		case r.URL.Path == "/movie/949/videos":
			_, _ = w.Write([]byte(heatVideos))
		case strings.HasPrefix(r.URL.Path, "/img/"):
			_, _ = w.Write([]byte("jpeg"))
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	tm := NewTMDB(token, t.TempDir())
	tm.api, tm.images = srv.URL, srv.URL+"/img"
	return tm, &asked
}

const heatVideos = `{"results": [
	{"key": "featurette", "site": "YouTube", "type": "Featurette", "official": true, "size": 1080},
	{"key": "fan-cut", "site": "YouTube", "type": "Trailer", "official": false, "size": 1080},
	{"key": "vimeo", "site": "Vimeo", "type": "Trailer", "official": true, "size": 1080},
	{"key": "rerelease", "site": "YouTube", "type": "Trailer", "official": true, "size": 1080, "published_at": "2017-01-01T00:00:00.000Z"},
	{"key": "original", "site": "YouTube", "type": "Trailer", "official": true, "size": 1080, "published_at": "1995-09-01T00:00:00.000Z"},
	{"key": "teaser", "site": "YouTube", "type": "Teaser", "official": true, "size": 2160}
]}`

func TestTMDBLookupPicksTheRightYearAndSavesPictures(t *testing.T) {
	tm, _ := fakeTMDB(t, "eyJhbGciOiJIUzI1NiJ9.token.sig")
	m, err := tm.Lookup("Heat", 1995)
	if err != nil {
		t.Fatal(err)
	}
	if m.TMDBID != 949 || m.Year != 1995 || m.Runtime != 170 || m.Rating != 7.9 ||
		strings.Join(m.Genres, ",") != "Crime,Drama" {
		t.Fatalf("got %+v", m)
	}
	if m.Trailer != "original" || !m.HasVideos {
		t.Fatalf("trailer: %q", m.Trailer)
	}
	if m.Poster != "949-poster.jpg" || m.Backdrop != "949-backdrop.jpg" {
		t.Fatalf("pictures: %q %q", m.Poster, m.Backdrop)
	}
	if b, _ := os.ReadFile(filepath.Join(tm.dir, m.Poster)); string(b) != "jpeg" {
		t.Fatalf("poster wasn't downloaded")
	}
	if c := tm.Cached("heat ", 1995); c == nil || c.TMDBID != 949 {
		t.Fatalf("answer wasn't cached: %+v", c)
	}
}

func TestTMDBNotFoundIsRememberedAndAPIKeyWorks(t *testing.T) {
	tm, asked := fakeTMDB(t, "0123456789abcdef0123456789abcdef") // a v3 API key
	m, err := tm.Lookup("Home Video 2019", 0)
	if err != nil {
		t.Fatal(err)
	}
	if !m.NotFound {
		t.Fatalf("expected no match, got %+v", m)
	}
	if c := tm.Cached("Home Video 2019", 0); c == nil || !c.NotFound {
		t.Fatalf("a miss should be remembered, so it isn't asked again on every start")
	}
	if !strings.Contains((*asked)[0], "api_key=") {
		t.Fatalf("a v3 key goes in the query: %v", *asked)
	}
}

func TestTMDBBadTokenStopsLookups(t *testing.T) {
	tm, _ := fakeTMDB(t, "right")
	tm.token = "wrong"
	if _, err := tm.Lookup("Heat", 1995); err != errTMDBToken {
		t.Fatalf("got %v, want errTMDBToken", err)
	}
	if tm.Enabled() {
		t.Fatalf("lookups should stop after TMDB refuses the token")
	}
}

func TestProgressRulesAndPersistence(t *testing.T) {
	data := t.TempDir()
	newLib := func() *Library {
		l := NewLibrary(t.TempDir(), t.TempDir(), data, false, NewTMDB("", t.TempDir()))
		l.movies["m"] = &Movie{ID: "m", Title: "M", Duration: 6000, Status: StatusReady}
		return l
	}
	l := newLib()
	if v, _ := l.SetProgress("m", 10, 6000); v.Position != 0 {
		t.Fatalf("the first seconds shouldn't count: %+v", v)
	}
	if v, _ := l.SetProgress("m", 1200, 6000); v.Position != 1200 || v.Watched || v.WatchedAt == 0 {
		t.Fatalf("got %+v", v)
	}
	if v, _ := newLib().Get("m"); v.Position != 1200 {
		t.Fatalf("progress didn't survive a restart: %+v", v)
	}
	if v, _ := l.SetProgress("m", 5800, 6000); v.Position != 0 || !v.Watched {
		t.Fatalf("near the end should count as watched: %+v", v)
	}
	if v, _ := l.ClearProgress("m"); v.Position != 0 || v.Watched {
		t.Fatalf("clearing should forget both: %+v", v)
	}
	if _, err := l.SetProgress("nope", 100, 6000); err != errNotFound {
		t.Fatalf("got %v", err)
	}
}

func TestViewUsesTMDBDetails(t *testing.T) {
	l := NewLibrary(t.TempDir(), t.TempDir(), t.TempDir(), false, NewTMDB("", t.TempDir()))
	m := &Movie{ID: "h", Title: "Heat", Year: 1995, Status: StatusReady,
		Meta: &Meta{TMDBID: 949, Title: "Heat", Year: 1995, Overview: "Thieves.", Poster: "949-poster.jpg"}}
	l.movies["h"] = m
	v, _ := l.Get("h")
	if v.Overview != "Thieves." || !strings.HasPrefix(v.PosterURL, "/poster/h?v=") || v.BackdropURL != "" || v.FileTitle != "" {
		t.Fatalf("got %+v", v)
	}
	m.Meta.Title = "Heat (Director's Cut)"
	if v, _ := l.Get("h"); v.Title != "Heat (Director's Cut)" || v.FileTitle != "Heat" {
		t.Fatalf("TMDB's title should win and the file's be kept: %+v", v)
	}
}

func TestTMDBTokenPrefersTheEnvironmentOverTheBuiltInKey(t *testing.T) {
	saved := builtInTMDBToken
	defer func() { builtInTMDBToken = saved }()
	builtInTMDBToken = "built-in"

	t.Setenv("TMDB_TOKEN", "")
	if got := tmdbToken(); got != "built-in" {
		t.Fatalf("with no TMDB_TOKEN, got %q, want the built-in key", got)
	}
	t.Setenv("TMDB_TOKEN", "  from-env  ")
	if got := tmdbToken(); got != "from-env" {
		t.Fatalf("with TMDB_TOKEN set, got %q, want it", got)
	}
}

func TestTMDBAddsTrailersToAnswersSavedBeforeThem(t *testing.T) {
	tm, asked := fakeTMDB(t, "eyJhbGciOiJIUzI1NiJ9.token.sig")
	old := &Meta{TMDBID: 949, Title: "Heat", Year: 1995, Overview: "kept", Poster: "949-poster.jpg"}
	if err := os.MkdirAll(tm.dir, 0o755); err != nil {
		t.Fatal(err)
	}
	tm.save("Heat", 1995, old)
	if !needsMeta(tm.Cached("Heat", 1995)) {
		t.Fatal("an answer without trailers should be looked up again")
	}
	m, err := tm.Lookup("Heat", 1995)
	if err != nil {
		t.Fatal(err)
	}
	if m.Trailer != "original" || m.Overview != "kept" || m.Poster != "949-poster.jpg" {
		t.Fatalf("got %+v", m)
	}
	if len(*asked) != 1 || !strings.HasPrefix((*asked)[0], "/movie/949/videos") {
		t.Fatalf("should only ask for the videos, asked %v", *asked)
	}
	if needsMeta(tm.Cached("Heat", 1995)) || needsMeta(&Meta{NotFound: true}) {
		t.Fatal("looked up again after the trailer was added")
	}
}
