package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestParseEpisode(t *testing.T) {
	for _, tt := range []struct {
		path, series         string
		year, season, number int
		label                string
	}{
		{"North Shore (2026) - S01E02 - The Crossing (1080p WEB-DL x265).mkv", "North Shore", 2026, 1, 2, "S01E02 · The Crossing"},
		{"North.Shore.s2e10.720p.mkv", "North Shore", 0, 2, 10, "S02E10"},
		{"North_Shore.1x03.Pilot.mp4", "North Shore", 0, 1, 3, "S01E03 · Pilot"},
		{"North Shore/Season 2/01 - Return.mkv", "North Shore", 0, 2, 1, "S02E01 · Return"},
		{"North Shore/S02/E03.mkv", "North Shore", 0, 2, 3, "S02E03"},
		{"North Shore S02/Episode 5.mp4", "North Shore", 0, 2, 5, "S02E05"},
		{"North Shore/S00E01.mkv", "North Shore", 0, 0, 1, "S00E01"},
		{"North Shore - Season 1 Episode 101 - Home.mov", "North Shore", 0, 1, 101, "S01E101 · Home"},
	} {
		e, year := parseEpisode(tt.path)
		if e == nil || e.Series != tt.series || year != tt.year || e.Season != tt.season || e.Number != tt.number || e.Label != tt.label {
			t.Errorf("%s: got %+v, year %d", tt.path, e, year)
		}
	}
	for _, path := range []string{"Movies/Film.2026.1080p.x265.mkv", "Movies/02 - Film.mp4", "Film 2.mkv", "Movies/1920x1080.mkv", "Movies/Series.S01Extra.mkv", "Season 2/2020.mkv"} {
		if e, _ := parseEpisode(path); e != nil {
			t.Errorf("unexpected episode %s: %+v", path, e)
		}
	}
}

func TestSeriesScanAndProgress(t *testing.T) {
	l := NewLibrary(t.TempDir(), t.TempDir(), t.TempDir(), false, nil)
	legacyMovie(t, l, "Harbor.S1E10.mp4")
	l.Scan()
	original := l.List()[0]
	if original.Episode == nil || original.Episode.Count != 1 {
		t.Fatal(original)
	}
	if _, err := l.SetProgress(original.ID, 60, 120); err != nil {
		t.Fatal(err)
	}
	legacyMovie(t, l, "Harbor/Season 1/02 - Fog.mp4")
	legacyMovie(t, l, "Harbor.2x01.mp4")
	legacyMovie(t, l, "Harbor.2001.S01E01.mp4")
	legacyMovie(t, l, "Elsewhere.S01E01.mp4")
	legacyMovie(t, l, "Harbor.2024.mp4")
	l.Scan()
	var episodes []MovieView
	for _, m := range l.List() {
		if m.Episode != nil && m.Episode.SeriesID == original.Episode.SeriesID {
			episodes = append(episodes, m)
		} else if m.Episode != nil && m.Episode.Count != 1 {
			t.Fatal("merged unrelated shows", m)
		}
	}
	if len(episodes) != 3 || episodes[0].Episode.Label != "S01E02 · Fog" || episodes[1].ID != original.ID || episodes[2].Episode.Season != 2 {
		t.Fatalf("order: %+v", episodes)
	}
	for i, m := range episodes {
		if m.Episode.Count != 3 || m.Episode.First != (i == 0) || (m.Position == 60) != (i == 1) {
			t.Fatalf("episode %d: %+v, %+v", i, m, m.Episode)
		}
	}
	if q := l.needingMeta(); len(q) != 1 || q[0].title != "Harbor" || q[0].year != 2024 {
		t.Fatalf("only the film should use movie lookup: %+v", q)
	}
	for _, i := range []int{0, 2} {
		if err := os.Remove(filepath.Join(l.root, episodes[i].File)); err != nil {
			t.Fatal(err)
		}
	}
	l.Scan()
	m, ok := l.Get(original.ID)
	if !ok || !m.Episode.First || m.Episode.Count != 1 || m.Position != 60 || episodes[1].Episode.Count != 3 {
		t.Fatal("rescan changed progress or prior response", m)
	}
}
