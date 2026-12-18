package main

import (
	"crypto/sha1"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"
)

// Status says whether a movie can be played on Apple TV right now.
type Status string

const (
	StatusReady     Status = "ready"      // plays now
	StatusNeedsPrep Status = "needs_prep" // has to be repackaged first (soon by itself, or when someone opens it)
	StatusQueued    Status = "queued"     // waiting for another movie to finish preparing
	StatusPreparing Status = "preparing"  // ffmpeg is working on it
	StatusFailed    Status = "failed"
)

var errNotFound = errors.New("not found")

type Sidecar struct {
	Path string
	Lang string // as written in the file name, e.g. "en" in Movie.en.srt
}

type Movie struct {
	ID       string
	RelPath  string
	AbsPath  string
	Title    string
	Year     int
	Size     int64
	ModTime  time.Time
	Stamp    string // changes when the file (or its subtitles) change
	Duration float64
	Direct   bool // the original file plays on Apple TV as is
	Probe    *Probe
	Sidecars []Sidecar
	Poster   string
	Found    time.Time // when this version of the file was first seen

	// Guarded by Library.mu once the movie is in the library.
	Status        Status
	Progress      float64 // of converting
	Started       time.Time
	Requested     bool
	QueuePosition int
	Err           string
	Episode       *Episode
	Manual        bool
	Meta          *Meta // from TMDB; nil until looked up
}

// MovieView is what the API returns for a movie.
type MovieView struct {
	Episode *Episode `json:"episode,omitempty"`

	ID            string  `json:"id"`
	Title         string  `json:"title"`
	Year          int     `json:"year,omitempty"`
	Duration      float64 `json:"duration"`
	Size          int64   `json:"size"`
	Added         int64   `json:"added"` // unix seconds
	Status        Status  `json:"status"`
	Progress      float64 `json:"progress"`
	QueuePosition int     `json:"queuePosition,omitempty"`
	Remaining     int     `json:"remainingSeconds,omitempty"`
	Error         string  `json:"error,omitempty"`
	StreamURL     string  `json:"streamURL"`
	ThumbURL      string  `json:"thumbURL"`

	// From TMDB, when it found the movie. Title and Year above are TMDB's then too.
	Manual      bool     `json:"manualMatch,omitempty"`
	TMDBID      int      `json:"tmdbID,omitempty"`
	Overview    string   `json:"overview,omitempty"`
	Tagline     string   `json:"tagline,omitempty"`
	Genres      []string `json:"genres,omitempty"`
	Rating      float64  `json:"rating,omitempty"`      // out of 10
	PosterURL   string   `json:"posterURL,omitempty"`   // portrait cover; empty if there's none
	BackdropURL string   `json:"backdropURL,omitempty"` // wide picture; empty if there's none
	Trailer     string   `json:"trailer,omitempty"`     // YouTube video id
	TrailerURL  string   `json:"trailerURL,omitempty"`  // a page that plays it

	// Where someone stopped watching, kept on the server so every TV sees it.
	Position  float64 `json:"position,omitempty"`  // seconds; 0 when not started or finished
	Watched   bool    `json:"watched,omitempty"`   // played to the end at some point
	WatchedAt int64   `json:"watchedAt,omitempty"` // unix seconds of the last playback

	// For the desktop app, which manages the files.
	File      string `json:"file"`                // path inside the movies folder
	FileTitle string `json:"fileTitle,omitempty"` // the title in the file name, if TMDB's differs
	Format    string `json:"format,omitempty"`    // e.g. "MKV · HEVC · DTS 5.1"
	Plan      string `json:"plan,omitempty"`      // what converting will do; empty when it plays as is
}

func (m *Movie) view() MovieView {
	plan := ""
	if !m.Direct && m.Probe != nil && m.Probe.video() != nil {
		plan = describePlan(m)
	}
	return MovieView{
		Episode: m.Episode, ID: m.ID, Title: m.Title, Year: m.Year, Duration: m.Duration, Size: m.Size,
		Added: m.ModTime.Unix(), Status: m.Status, Progress: m.Progress, Error: m.Err,
		StreamURL: "/stream/" + m.ID,
		ThumbURL:  "/thumb/" + m.ID + "?v=" + shortHash(m.Stamp + m.Poster)[:6],
		File:      filepath.ToSlash(m.RelPath),
		Format:    formatSummary(m),
		Plan:      plan,
	}
}

// view is the movie as the API shows it, with its TMDB details and watch progress.
// Call it with l.mu held.
func (l *Library) view(m *Movie) MovieView {
	v := m.view()
	v.Manual = m.Manual
	if m.Status == StatusQueued {
		v.QueuePosition = m.QueuePosition
	}
	if m.Status == StatusPreparing && m.Progress > 0 && !m.Started.IsZero() {
		elapsed := time.Since(m.Started).Seconds()
		if elapsed >= 2 {
			v.Remaining = max(1, int(elapsed*(1-m.Progress)/m.Progress))
		}
	}
	if d := m.Meta; d != nil && !d.NotFound {
		if d.Title != "" && d.Title != v.Title {
			v.FileTitle, v.Title = v.Title, d.Title
		}
		if d.Year > 0 {
			v.Year = d.Year
		}
		v.TMDBID, v.Overview, v.Tagline, v.Genres, v.Rating = d.TMDBID, d.Overview, d.Tagline, d.Genres, d.Rating
		if d.Backdrop != "" {
			v.BackdropURL = "/backdrop/" + m.ID + "?v=" + shortHash(d.Backdrop)[:6]
		}
		if d.Trailer != "" {
			v.Trailer, v.TrailerURL = d.Trailer, "/trailer/"+m.ID
		}
	}
	switch {
	case m.Poster != "":
		v.PosterURL = "/poster/" + m.ID + "?v=" + shortHash(m.Stamp + m.Poster)[:6]
	case m.Meta != nil && m.Meta.Poster != "":
		v.PosterURL = "/poster/" + m.ID + "?v=" + shortHash(m.Meta.Poster)[:6]
	}
	if p := l.progress[m.ID]; p != nil {
		v.Position, v.Watched, v.WatchedAt = p.Position, p.Watched, p.Updated.Unix()
	}
	return v
}

type Library struct {
	root, cache string
	data        string // watch progress: things to keep, unlike the cache
	prepareAll  bool
	tmdb        *TMDB
	progress    map[string]*Progress // by movie id; guarded by mu
	metaWake    chan struct{}

	scanMu   sync.Mutex // one scan at a time
	mu       sync.Mutex
	movies   map[string]*Movie
	queue    []string
	current  *exec.Cmd
	playback activity

	wake       chan struct{}
	thumbSlots chan struct{}
}

func NewLibrary(root, cache, data string, prepareAll bool, tmdb *TMDB) *Library {
	l := &Library{
		root: root, cache: cache, data: data, tmdb: tmdb,
		movies:     map[string]*Movie{},
		wake:       make(chan struct{}, 1),
		metaWake:   make(chan struct{}, 1),
		thumbSlots: make(chan struct{}, 2),
	}
	l.prepareAll = prepareAll && !fileExists(l.onDemandPath())
	l.loadProgress()
	return l
}

// A new or changed file waits this long without changing before it's converted by itself,
// so a movie still being copied or downloaded isn't converted half-finished.
const settleTime = time.Minute

var videoExts = map[string]bool{
	".mp4": true, ".m4v": true, ".mov": true, ".mkv": true, ".avi": true, ".webm": true,
	".ts": true, ".m2ts": true, ".mts": true, ".wmv": true, ".flv": true, ".mpg": true, ".mpeg": true,
}

func (l *Library) cacheDir(id string) string { return filepath.Join(l.cache, id) }

func (l *Library) RescanEvery(d time.Duration) {
	for range time.Tick(d) {
		l.Scan()
	}
}

// Scan walks the movies folder, keeps what hasn't changed and probes what's new.
func (l *Library) Scan() { l.scan("") }

func (l *Library) scan(retry string) {
	l.scanMu.Lock()
	defer l.scanMu.Unlock()
	type found struct {
		rel, abs string
		info     fs.FileInfo
		sidecars []Sidecar
		poster   string
	}
	var files []found
	dirs := map[string][]fs.DirEntry{}
	_ = filepath.WalkDir(l.root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		name := d.Name()
		if strings.HasPrefix(name, ".") && path != l.root {
			if d.IsDir() {
				return filepath.SkipDir
			}
			return nil
		}
		if d.IsDir() || !videoExts[strings.ToLower(filepath.Ext(name))] {
			return nil
		}
		info, err := d.Info()
		if err != nil || (!info.Mode().IsRegular() && info.Mode()&fs.ModeSymlink == 0) {
			return nil
		}
		// Skip the "sample" clips that come with many downloads.
		if strings.Contains(strings.ToLower(name), "sample") && info.Size() < 300<<20 {
			return nil
		}
		dir := filepath.Dir(path)
		entries, ok := dirs[dir]
		if !ok {
			entries, _ = os.ReadDir(dir)
			dirs[dir] = entries
		}
		rel, _ := filepath.Rel(l.root, path)
		files = append(files, found{
			rel: filepath.ToSlash(rel), abs: path, info: info,
			sidecars: findSidecars(name, dir, entries),
			poster:   findPoster(name, dir, entries),
		})
		return nil
	})

	l.mu.Lock()
	old := l.movies
	l.mu.Unlock()

	next := make(map[string]*Movie, len(files))
	posters := map[string]string{}
	var fresh []*Movie
	for _, f := range files {
		id := l.movieID(f.info, f.rel)
		if _, duplicate := next[id]; duplicate {
			// Keep additional hard links separately visible.
			id = "v2-" + shortHash(id+"|"+f.rel)
		}
		stamp := makeStamp(f.info, f.sidecars)
		if m, ok := old[id]; ok && m.Stamp == stamp && m.RelPath == f.rel && id != retry {
			next[id] = m
			posters[id] = f.poster
			continue
		}
		title, year := parseTitle(filepath.Base(f.rel))
		episode, seriesYear := parseEpisode(filepath.Join(filepath.Base(l.root), f.rel))
		if episode != nil {
			title, year = episode.Series+" · "+episode.Label, seriesYear
		}
		m := &Movie{
			Episode: episode, ID: id, RelPath: f.rel, AbsPath: f.abs, Title: title, Year: year,
			Size: f.info.Size(), ModTime: f.info.ModTime(), Stamp: stamp,
			Sidecars: f.sidecars, Poster: f.poster, Found: time.Now(),
		}
		if id == retry {
			_ = os.Remove(filepath.Join(l.cacheDir(id), "probe.json"))
		}
		if old[id] == nil {
			l.migrateCache(m)
		}
		next[id] = m
		fresh = append(fresh, m)
	}

	// Probing runs ffprobe, so do a few at a time, outside the lock.
	var wg sync.WaitGroup
	slots := make(chan struct{}, 4)
	for _, m := range fresh {
		wg.Add(1)
		slots <- struct{}{}
		go func(m *Movie) {
			defer wg.Done()
			defer func() { <-slots }()
			l.setup(m)
		}(m)
	}
	wg.Wait()

	l.mu.Lock()
	migrated := false
	for _, m := range fresh {
		if l.migrateProgress(m) {
			migrated = true
		}
	}
	if migrated {
		l.saveProgress()
	}
	for id, p := range posters {
		next[id].Poster = p
	}
	removed := 0
	for id, was := range old {
		now, ok := next[id]
		if !ok {
			removed++
		}
		// A file that changed or went away while it was being converted: stop, the copy is
		// out of date. (The worker sees the movie was replaced and throws the copy away.)
		if now != was && was.Status == StatusPreparing && l.current != nil {
			_ = l.current.Process.Kill()
		}
	}
	groupEpisodes(next)
	l.movies = next
	l.queue = slices.DeleteFunc(l.queue, func(id string) bool { return next[id] == nil || next[id].Status != StatusQueued })
	l.numberQueue()
	if l.prepareAll {
		l.queueSettled()
	}
	l.mu.Unlock()
	l.signal()
	select {
	case l.metaWake <- struct{}{}:
	default:
	}

	if len(old) > 0 && (len(fresh) > 0 || removed > 0) {
		log.Printf("Library updated: %d movies (%d new or changed, %d removed)", len(next), len(fresh), removed)
	}
}

// setup reads a movie's details (cached) and decides whether it plays as is.
func (l *Library) setup(m *Movie) {
	dir := l.cacheDir(m.ID)
	// Throw away converted copies and thumbnails made from an older version of the file.
	if b, err := os.ReadFile(filepath.Join(dir, "stamp")); err != nil || string(b) != m.Stamp {
		_ = os.RemoveAll(dir)
		_ = os.MkdirAll(dir, 0o755)
		_ = os.WriteFile(filepath.Join(dir, "stamp"), []byte(m.Stamp), 0o644)
	}
	p, err := loadOrProbe(m.AbsPath, filepath.Join(dir, "probe.json"))
	if err != nil {
		m.Status, m.Err = StatusFailed, "Couldn’t read this movie. Check that the file is accessible and has finished downloading."
		log.Printf("Skipping %s: %v", m.RelPath, err)
		return
	}
	m.Probe = p
	m.Duration = p.duration()
	l.loadMatch(m)
	m.Direct = len(m.Sidecars) == 0 && p.playsAsIs(filepath.Ext(m.AbsPath))
	switch {
	case m.Direct || fileExists(filepath.Join(dir, "movie.mp4")):
		m.Status, m.Progress = StatusReady, 1
	case p.video() == nil:
		m.Status, m.Err = StatusFailed, "this file has no video"
	default:
		m.Status = StatusNeedsPrep
	}
}

// queueSettled queues every movie that needs converting and hasn't changed for settleTime,
// in folder order. Call it with l.mu held.
func (l *Library) queueSettled() {
	var ready []*Movie
	for _, m := range l.movies {
		if m.Status == StatusNeedsPrep && time.Since(m.Found) >= settleTime {
			ready = append(ready, m)
		}
	}
	sort.Slice(ready, func(i, j int) bool { return ready[i].RelPath < ready[j].RelPath })
	for _, m := range ready {
		m.Status, m.Progress = StatusQueued, 0
		l.queue = append(l.queue, m.ID)
		m.QueuePosition = len(l.queue)
	}
}

func (l *Library) Count() int {
	l.mu.Lock()
	defer l.mu.Unlock()
	return len(l.movies)
}

func (v *MovieView) sortTitle() string {
	if v.Episode != nil {
		return strings.ToLower(v.Episode.Series)
	}
	return strings.ToLower(v.Title)
}

func (l *Library) List() []MovieView {
	l.mu.Lock()
	out := make([]MovieView, 0, len(l.movies))
	for _, m := range l.movies {
		out = append(out, l.view(m))
	}
	l.mu.Unlock()
	sort.Slice(out, func(i, j int) bool {
		a, b := &out[i], &out[j]
		if x, y := a.sortTitle(), b.sortTitle(); x != y {
			return x < y
		}
		if a.Episode != nil && b.Episode != nil {
			if a.Episode.SeriesID != b.Episode.SeriesID {
				return a.Episode.SeriesID < b.Episode.SeriesID
			}
			return a.Episode.before(b.Episode, a.File, b.File)
		}
		if a.Episode != nil || b.Episode != nil {
			return a.Episode == nil
		}
		if a.Year != b.Year {
			return a.Year < b.Year
		}
		return a.File < b.File
	})
	return out
}

func (l *Library) Get(id string) (MovieView, bool) {
	l.mu.Lock()
	defer l.mu.Unlock()
	m, ok := l.movies[id]
	if !ok {
		return MovieView{}, false
	}
	return l.view(m), true
}

// Reserve the copy under the same lock used by cleanup. The caller must
// release it when the request ends. HEAD checks don't count as playback.
func (l *Library) streamFile(id string, playing bool) (string, MovieView, func(), error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	m, ok := l.movies[id]
	if !ok {
		return "", MovieView{}, nil, errNotFound
	}
	if m.Status != StatusReady {
		return "", l.view(m), nil, nil
	}
	path := m.AbsPath
	if !m.Direct {
		path = filepath.Join(l.cacheDir(id), "movie.mp4")
	}
	var release func()
	if playing {
		release = l.playback.stream(id)
	}
	return path, l.view(m), release, nil
}

// Thumb returns a picture for the movie: a poster next to the file if there
// is one, otherwise a frame grabbed from the video.
func (l *Library) Thumb(id string) (string, error) {
	l.mu.Lock()
	m, ok := l.movies[id]
	var poster, src string
	var at float64
	var v *Stream
	if ok {
		poster, src, at = m.Poster, m.AbsPath, m.Duration*0.2
		if m.Probe != nil {
			v = m.Probe.video()
		}
	}
	l.mu.Unlock()
	switch {
	case !ok:
		return "", errNotFound
	case poster != "":
		return poster, nil
	case v == nil:
		return "", errNotFound
	}

	out := filepath.Join(l.cacheDir(id), "thumb.jpg")
	if fileExists(out) {
		return out, nil
	}
	l.thumbSlots <- struct{}{}
	defer func() { <-l.thumbSlots }()
	if fileExists(out) {
		return out, nil
	}
	if at <= 0 {
		at = 5
	}
	tmp := fmt.Sprintf("%s.%d.jpg", out, time.Now().UnixNano())
	cmd := exec.Command("ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
		"-ss", fmt.Sprintf("%.2f", at), "-i", src, "-map", fmt.Sprintf("0:%d", v.Index),
		"-frames:v", "1", "-update", "1", "-vf", "scale=640:-2", "-q:v", "4", tmp)
	if msg, err := cmd.CombinedOutput(); err != nil {
		_ = os.Remove(tmp)
		return "", fmt.Errorf("thumbnail: %v: %s", err, strings.TrimSpace(string(msg)))
	}
	return out, os.Rename(tmp, out)
}

func (l *Library) signal() {
	select {
	case l.wake <- struct{}{}:
	default:
	}
}

func findSidecars(videoName, dir string, entries []fs.DirEntry) []Sidecar {
	base := strings.TrimSuffix(videoName, filepath.Ext(videoName))
	var out []Sidecar
	for _, e := range entries {
		n := e.Name()
		switch strings.ToLower(filepath.Ext(n)) {
		case ".srt", ".vtt", ".ass", ".ssa":
		default:
			continue
		}
		stem := strings.TrimSuffix(n, filepath.Ext(n))
		if stem != base && !strings.HasPrefix(stem, base+".") {
			continue
		}
		lang := ""
		if rest := strings.TrimPrefix(stem, base+"."); rest != stem {
			lang = strings.ToLower(strings.Split(rest, ".")[0])
		}
		out = append(out, Sidecar{Path: filepath.Join(dir, n), Lang: lang})
	}
	return out
}

func findPoster(videoName, dir string, entries []fs.DirEntry) string {
	byLower := map[string]string{}
	videos := 0
	for _, e := range entries {
		byLower[strings.ToLower(e.Name())] = e.Name()
		if videoExts[strings.ToLower(filepath.Ext(e.Name()))] {
			videos++
		}
	}
	base := strings.ToLower(strings.TrimSuffix(videoName, filepath.Ext(videoName)))
	stems := []string{base, base + "-poster"}
	if videos == 1 { // a folder per movie: its poster belongs to this movie
		stems = append(stems, "poster", "folder", "cover")
	}
	for _, s := range stems {
		for _, ext := range []string{".jpg", ".jpeg", ".png"} {
			if n, ok := byLower[s+ext]; ok {
				return filepath.Join(dir, n)
			}
		}
	}
	return ""
}

func makeStamp(info fs.FileInfo, sidecars []Sidecar) string {
	s := fmt.Sprintf("%d|%d", info.Size(), info.ModTime().UnixNano())
	for _, sc := range sidecars {
		if fi, err := os.Stat(sc.Path); err == nil {
			s += fmt.Sprintf("|%s:%d:%d", filepath.Base(sc.Path), fi.Size(), fi.ModTime().UnixNano())
		}
	}
	return s
}

func shortHash(s string) string {
	h := sha1.Sum([]byte(s))
	return hex.EncodeToString(h[:])[:12]
}

func fileExists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}
