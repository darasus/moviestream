package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Movie details and pictures from The Movie Database (themoviedb.org), looked up by the
// title and year in the file name. Needs a TMDB API key or read access token in TMDB_TOKEN;
// without one, movies keep the title from their file name and a frame from the video.
//
// This product uses the TMDB API but is not endorsed or certified by TMDB.

// Meta is what TMDB knows about a movie.
type Meta struct {
	TMDBID   int      `json:"tmdbID,omitempty"`
	Title    string   `json:"title,omitempty"`
	Year     int      `json:"year,omitempty"`
	Overview string   `json:"overview,omitempty"`
	Tagline  string   `json:"tagline,omitempty"`
	Genres   []string `json:"genres,omitempty"`
	Runtime  int      `json:"runtime,omitempty"` // minutes
	Rating   float64  `json:"rating,omitempty"`  // out of 10
	Poster   string   `json:"poster,omitempty"`  // file in the TMDB cache folder
	Backdrop string   `json:"backdrop,omitempty"`
	Trailer  string   `json:"trailer,omitempty"` // YouTube video id
	// HasVideos says the trailer was looked up (answers saved before trailers lack it).
	HasVideos bool      `json:"hasVideos,omitempty"`
	NotFound  bool      `json:"notFound,omitempty"` // TMDB had no match; try again after a while
	Fetched   time.Time `json:"fetched"`
}

// A movie TMDB didn't find is looked up again after this long, in case it's been added.
const tmdbRetryAfter = 7 * 24 * time.Hour

type TMDB struct {
	token  string
	dir    string // cached answers and pictures
	api    string // https://api.themoviedb.org/3, or a test server
	images string // https://image.tmdb.org/t/p
	client *http.Client

	mu       sync.Mutex
	disabled string // why lookups stopped (a bad token), or ""
}

func NewTMDB(token, cache string) *TMDB {
	return &TMDB{
		token:  strings.TrimSpace(token),
		dir:    filepath.Join(cache, "tmdb"),
		api:    "https://api.themoviedb.org/3",
		images: "https://image.tmdb.org/t/p",
		client: &http.Client{Timeout: 20 * time.Second},
	}
}

func (t *TMDB) Enabled() bool {
	if t == nil || t.token == "" {
		return false
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.disabled == ""
}

// metaKey names the cached answer for a title and year.
func metaKey(title string, year int) string {
	return shortHash(strings.ToLower(strings.TrimSpace(title)) + "|" + strconv.Itoa(year))
}

// Cached returns the saved answer for a title and year, if there is one worth keeping.
func (t *TMDB) Cached(title string, year int) *Meta {
	if t == nil {
		return nil
	}
	b, err := os.ReadFile(filepath.Join(t.dir, metaKey(title, year)+".json"))
	if err != nil {
		return nil
	}
	var m Meta
	if json.Unmarshal(b, &m) != nil {
		return nil
	}
	if m.NotFound && time.Since(m.Fetched) > tmdbRetryAfter {
		return nil
	}
	return &m
}

// Lookup asks TMDB about a movie, downloads its pictures and saves the answer.
func (t *TMDB) Lookup(title string, year int) (*Meta, error) {
	if err := os.MkdirAll(t.dir, 0o755); err != nil {
		return nil, err
	}
	if old := t.Cached(title, year); old != nil && old.TMDBID > 0 && !old.HasVideos {
		// Saved before trailers: only the videos are missing.
		m := *old
		var v videoList
		if err := t.get(fmt.Sprintf("/movie/%d/videos", m.TMDBID), url.Values{}, &v); err != nil {
			return nil, err
		}
		m.Trailer, m.HasVideos = v.trailer(), true
		t.save(title, year, &m)
		return &m, nil
	}
	m, err := t.find(title, year)
	if err != nil {
		return nil, err
	}
	t.pictures(m)
	t.save(title, year, m)
	return m, nil
}

func (t *TMDB) pictures(m *Meta) {
	m.Fetched = time.Now()
	if !m.NotFound {
		// Pictures are nice to have: a failed download leaves the movie with its video frame.
		if m.Poster != "" {
			m.Poster = t.download("w500", m.Poster, fmt.Sprintf("%d-poster", m.TMDBID))
		}
		if m.Backdrop != "" {
			m.Backdrop = t.download("w1280", m.Backdrop, fmt.Sprintf("%d-backdrop", m.TMDBID))
		}
	}
}

func (t *TMDB) save(title string, year int, m *Meta) {
	b, _ := json.MarshalIndent(m, "", "  ")
	tmp := filepath.Join(t.dir, metaKey(title, year)+".json.tmp")
	if err := os.WriteFile(tmp, b, 0o644); err == nil {
		_ = os.Rename(tmp, filepath.Join(t.dir, metaKey(title, year)+".json"))
	}
}

type videoList struct {
	Results []struct {
		Key       string `json:"key"`
		Site      string `json:"site"`
		Type      string `json:"type"`
		Official  bool   `json:"official"`
		Size      int    `json:"size"`
		Published string `json:"published_at"`
	} `json:"results"`
}

// trailer picks the movie's YouTube trailer: an official one if there is, then a teaser,
// the sharpest and then the oldest (re-releases add later trailers).
func (v videoList) trailer() string {
	best, bestScore := "", 0
	bestPublished := ""
	for _, r := range v.Results {
		if r.Site != "YouTube" || r.Key == "" {
			continue
		}
		score := 0
		switch r.Type {
		case "Trailer":
			score = 400
		case "Teaser":
			score = 200
		default:
			continue
		}
		if r.Official {
			score += 100
		}
		score += min(r.Size, 2160) / 100
		if score > bestScore || score == bestScore && r.Published < bestPublished {
			best, bestScore, bestPublished = r.Key, score, r.Published
		}
	}
	return best
}

// find searches for the movie, with the year if there is one and then without it, and
// reads the best match's details.
func (t *TMDB) find(title string, year int) (*Meta, error) {
	var results []searchResult
	var err error
	if year > 0 {
		if results, err = t.search(title, year); err != nil {
			return nil, err
		}
	}
	if len(results) == 0 {
		if results, err = t.search(title, 0); err != nil {
			return nil, err
		}
	}
	best := bestMatch(results, title, year)
	if best == nil {
		return &Meta{NotFound: true}, nil
	}

	return t.details(best.ID)
}

func (t *TMDB) details(id int) (*Meta, error) {
	var d struct {
		ID          int     `json:"id"`
		Title       string  `json:"title"`
		ReleaseDate string  `json:"release_date"`
		Overview    string  `json:"overview"`
		Tagline     string  `json:"tagline"`
		Runtime     int     `json:"runtime"`
		VoteAverage float64 `json:"vote_average"`
		VoteCount   int     `json:"vote_count"`
		PosterPath  string  `json:"poster_path"`
		Backdrop    string  `json:"backdrop_path"`
		Genres      []struct {
			Name string `json:"name"`
		} `json:"genres"`
		Videos videoList `json:"videos"`
	}
	q := url.Values{"append_to_response": {"videos"}}
	if err := t.get(fmt.Sprintf("/movie/%d", id), q, &d); err != nil {
		return nil, err
	}
	m := &Meta{
		TMDBID: d.ID, Title: d.Title, Year: yearOf(d.ReleaseDate), Overview: d.Overview,
		Tagline: d.Tagline, Runtime: d.Runtime, Poster: d.PosterPath, Backdrop: d.Backdrop,
		Trailer: d.Videos.trailer(), HasVideos: true,
	}
	if d.VoteCount >= 10 { // a handful of votes says little
		m.Rating = d.VoteAverage
	}
	for _, g := range d.Genres {
		m.Genres = append(m.Genres, g.Name)
	}
	return m, nil
}

type searchResult struct {
	ID          int     `json:"id"`
	Title       string  `json:"title"`
	Original    string  `json:"original_title"`
	ReleaseDate string  `json:"release_date"`
	Popularity  float64 `json:"popularity"`
}

func (t *TMDB) search(title string, year int) ([]searchResult, error) {
	q := url.Values{"query": {title}, "include_adult": {"false"}}
	if year > 0 {
		q.Set("year", strconv.Itoa(year))
	}
	var r struct {
		Results []searchResult `json:"results"`
	}
	err := t.get("/search/movie", q, &r)
	return r.Results, err
}

var nonWord = regexp.MustCompile(`[^\p{L}\p{N}]+`)

func normalizeTitle(s string) string {
	return strings.TrimSpace(nonWord.ReplaceAllString(strings.ToLower(s), " "))
}

// bestMatch prefers an exact title match from the right year, then the right year, then an
// exact title, then TMDB's own order (its first result is usually right).
func bestMatch(results []searchResult, title string, year int) *searchResult {
	if len(results) == 0 {
		return nil
	}
	want := normalizeTitle(title)
	score := func(r searchResult) int {
		s := 0
		if normalizeTitle(r.Title) == want || normalizeTitle(r.Original) == want {
			s += 2
		}
		if ry := yearOf(r.ReleaseDate); year > 0 && ry > 0 && (ry == year || ry == year-1 || ry == year+1) {
			s += 3
			if ry == year {
				s++
			}
		}
		return s
	}
	best := 0
	for i := range results {
		if score(results[i]) > score(results[best]) {
			best = i
		}
	}
	return &results[best]
}

func yearOf(date string) int {
	if len(date) >= 4 {
		y, _ := strconv.Atoi(date[:4])
		return y
	}
	return 0
}

// errTMDBToken means TMDB refused the token: stop asking until it's changed.
var errTMDBToken = errors.New("TMDB refused the API key; check it in the app's settings")

func (t *TMDB) get(path string, q url.Values, out any) error {
	q.Set("language", "en-US")
	// A v3 "API key" is 32 hex characters; anything longer is a v4 read access token.
	if len(t.token) <= 40 && !strings.Contains(t.token, ".") {
		q.Set("api_key", t.token)
	}
	req, err := http.NewRequest(http.MethodGet, t.api+path+"?"+q.Encode(), nil)
	if err != nil {
		return err
	}
	if q.Get("api_key") == "" {
		req.Header.Set("Authorization", "Bearer "+t.token)
	}
	req.Header.Set("Accept", "application/json")
	for attempt := 0; ; attempt++ {
		resp, err := t.client.Do(req)
		if err != nil {
			return err
		}
		body, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
		resp.Body.Close()
		switch {
		case err != nil:
			return err
		case resp.StatusCode == http.StatusUnauthorized:
			t.mu.Lock()
			t.disabled = errTMDBToken.Error()
			t.mu.Unlock()
			return errTMDBToken
		case resp.StatusCode == http.StatusTooManyRequests && attempt < 3:
			time.Sleep(time.Duration(attempt+1) * 2 * time.Second)
			continue
		case resp.StatusCode != http.StatusOK:
			return fmt.Errorf("TMDB answered %s", resp.Status)
		}
		return json.Unmarshal(body, out)
	}
}

// download saves a TMDB picture and returns its file name, or "" if it couldn't.
func (t *TMDB) download(size, path, name string) string {
	file := name + filepath.Ext(path)
	dst := filepath.Join(t.dir, file)
	if fileExists(dst) {
		return file
	}
	resp, err := t.client.Get(t.images + "/" + size + path)
	if err != nil {
		log.Printf("TMDB picture: %v", err)
		return ""
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		log.Printf("TMDB picture %s: %s", path, resp.Status)
		return ""
	}
	f, err := os.CreateTemp(t.dir, "picture-*.tmp")
	if err != nil {
		return ""
	}
	tmp := f.Name()
	_, err = io.Copy(f, io.LimitReader(resp.Body, 20<<20))
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil || os.Rename(tmp, dst) != nil {
		_ = os.Remove(tmp)
		return ""
	}
	return file
}

// MetaWorker looks up movies TMDB hasn't been asked about yet, one at a time, whenever a
// scan finds some.
func (l *Library) MetaWorker() {
	if !l.tmdb.Enabled() {
		return
	}
	for range l.metaWake {
		for {
			todo := l.needingMeta()
			if len(todo) == 0 || !l.tmdb.Enabled() {
				break
			}
			found := 0
			for _, q := range todo {
				m, err := l.tmdb.Lookup(q.title, q.year)
				if errors.Is(err, errTMDBToken) {
					log.Printf("%v", err)
					return
				}
				if err != nil {
					log.Printf("Couldn't look up %q on TMDB: %v", q.title, err)
					m = &Meta{NotFound: true} // keep the file name's title; try again next start
				} else if !m.NotFound {
					found++
				}
				l.mu.Lock()
				for _, id := range q.ids {
					if mv, ok := l.movies[id]; ok && mv.Episode == nil && !mv.Manual && strings.EqualFold(mv.Title, q.title) && mv.Year == q.year && needsMeta(mv.Meta) {
						mv.Meta = m
					}
				}
				l.mu.Unlock()
			}
			log.Printf("TMDB: found %d of %d movies", found, len(todo))
		}
	}
}

// needsMeta says a movie hasn't been looked up, or was before trailers were.
func needsMeta(m *Meta) bool {
	return m == nil || m.TMDBID > 0 && !m.HasVideos
}

type metaQuery struct {
	title string
	year  int
	ids   []string
}

// needingMeta lists the titles to look up, with the movies each one is for, in title order.
func (l *Library) needingMeta() []metaQuery {
	l.mu.Lock()
	defer l.mu.Unlock()
	byKey := map[string]*metaQuery{}
	for id, m := range l.movies {
		if m.Episode != nil || m.Manual || !needsMeta(m.Meta) || m.Title == "" {
			continue
		}
		k := metaKey(m.Title, m.Year)
		if byKey[k] == nil {
			byKey[k] = &metaQuery{title: m.Title, year: m.Year}
		}
		byKey[k].ids = append(byKey[k].ids, id)
	}
	out := make([]metaQuery, 0, len(byKey))
	for _, q := range byKey {
		out = append(out, *q)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].title < out[j].title })
	return out
}

// Picture returns a movie's TMDB poster or backdrop file. A poster next to the movie file
// wins over TMDB's.
func (l *Library) Picture(id, kind string) (string, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	m, ok := l.movies[id]
	if !ok {
		return "", errNotFound
	}
	if kind == "poster" && m.Poster != "" {
		return m.Poster, nil
	}
	if m.Meta == nil {
		return "", errNotFound
	}
	name := m.Meta.Poster
	if kind == "backdrop" {
		name = m.Meta.Backdrop
	}
	if name == "" {
		return "", errNotFound
	}
	return filepath.Join(l.tmdb.dir, name), nil
}
