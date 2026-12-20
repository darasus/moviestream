package main

import (
	"slices"
	"strings"
	"testing"
	"time"
)

func TestParseTitle(t *testing.T) {
	cases := []struct {
		file  string
		title string
		year  int
	}{
		{"The.Matrix.1999.1080p.BluRay.x264.mkv", "The Matrix", 1999},
		{"Old Movie (1985).avi", "Old Movie", 1985},
		{"2001.A.Space.Odyssey.1968.mkv", "2001 A Space Odyssey", 1968},
		{"1917.2019.2160p.mkv", "1917", 2019},
		{"1917.mkv", "1917", 0},
		{"Some_Home_Video.mp4", "Some Home Video", 0},
		{"Movie.Without.Year.1080p.WEB-DL.mkv", "Movie Without Year", 0},
	}
	for _, c := range cases {
		title, year := parseTitle(c.file)
		if title != c.title || year != c.year {
			t.Errorf("parseTitle(%q) = (%q, %d), want (%q, %d)", c.file, title, year, c.title, c.year)
		}
	}
}

func TestLang3(t *testing.T) {
	for in, want := range map[string]string{"en": "eng", "EN": "eng", "eng": "eng", "pt": "por", "": "und", "english": "und"} {
		if got := lang3(in); got != want {
			t.Errorf("lang3(%q) = %q, want %q", in, got, want)
		}
	}
}

func probe(format string, streams ...Stream) *Probe {
	p := &Probe{Streams: streams}
	p.Format.FormatName = format
	return p
}

const mp4Format = "mov,mp4,m4a,3gp,3g2,mj2"

var (
	h264  = Stream{Index: 0, CodecType: "video", CodecName: "h264", PixFmt: "yuv420p"}
	aac   = Stream{Index: 1, CodecType: "audio", CodecName: "aac", Channels: 2}
	dts   = Stream{Index: 1, CodecType: "audio", CodecName: "dts", Channels: 6}
	cover = Stream{Index: 0, CodecType: "video", CodecName: "mjpeg", Disposition: map[string]int{"attached_pic": 1}}
)

func TestPlaysAsIs(t *testing.T) {
	hvc1 := Stream{CodecType: "video", CodecName: "hevc", CodecTag: "hvc1"}
	hev1 := Stream{CodecType: "video", CodecName: "hevc", CodecTag: "hev1"}
	h264hi10 := Stream{CodecType: "video", CodecName: "h264", PixFmt: "yuv420p10le"}
	cases := []struct {
		name string
		p    *Probe
		ext  string
		want bool
	}{
		{"h264+aac mp4", probe(mp4Format, h264, aac), ".mp4", true},
		{"same streams in mkv", probe("matroska,webm", h264, aac), ".mkv", false},
		{"dts audio", probe(mp4Format, h264, dts), ".mp4", false},
		{"hevc tagged hvc1", probe(mp4Format, hvc1, aac), ".m4v", true},
		{"hevc tagged hev1", probe(mp4Format, hev1, aac), ".mp4", false},
		{"10-bit h264", probe(mp4Format, h264hi10, aac), ".mp4", false},
		{"cover art only", probe(mp4Format, cover, aac), ".mp4", false},
	}
	for _, c := range cases {
		if got := c.p.playsAsIs(c.ext); got != c.want {
			t.Errorf("%s: playsAsIs = %v, want %v", c.name, got, c.want)
		}
	}
}

func TestVideoSkipsCoverArt(t *testing.T) {
	v := Stream{Index: 1, CodecType: "video", CodecName: "h264"}
	if got := probe(mp4Format, cover, v).video(); got == nil || got.Index != 1 {
		t.Fatalf("video() = %+v, want stream 1", got)
	}
}

func TestPrepareArgs(t *testing.T) {
	m := &Movie{
		AbsPath:  "/movies/film.mkv",
		Probe:    probe("matroska,webm", Stream{Index: 0, CodecType: "video", CodecName: "hevc"}, dts, Stream{Index: 2, CodecType: "subtitle", CodecName: "hdmv_pgs_subtitle"}),
		Sidecars: []Sidecar{{Path: "/movies/film.en.srt", Lang: "en"}},
	}
	args := prepareArgs(m, "/cache/out.mp4", false)
	for _, want := range [][]string{
		{"-c:v", "copy"},
		{"-tag:v", "hvc1"},
		{"-c:a:0", "eac3"}, // DTS 5.1 becomes Dolby Digital Plus
		{"-map", "1:0"},    // the .srt file
		{"-metadata:s:s:0", "language=eng"},
		{"-c:s", "mov_text"},
		{"-movflags", "+faststart"},
	} {
		if !containsSeq(args, want) {
			t.Errorf("args missing %v:\n%v", want, args)
		}
	}
	if containsSeq(args, []string{"-map", "0:2"}) {
		t.Errorf("picture-based subtitles should be skipped: %v", args)
	}
}

func containsSeq(args, seq []string) bool {
	for i := range args {
		if i+len(seq) <= len(args) && slices.Equal(args[i:i+len(seq)], seq) {
			return true
		}
	}
	return false
}

func TestFormatSummary(t *testing.T) {
	m := &Movie{
		AbsPath:  "/movies/film.mkv",
		Probe:    probe("matroska,webm", Stream{Index: 0, CodecType: "video", CodecName: "hevc"}, dts, Stream{Index: 2, CodecType: "audio", CodecName: "ac3", Channels: 2}),
		Sidecars: []Sidecar{{Path: "/movies/film.en.srt", Lang: "en"}},
	}
	if got, want := formatSummary(m), "MKV · HEVC · DTS 5.1, AC-3 · 1 subtitle"; got != want {
		t.Errorf("formatSummary = %q, want %q", got, want)
	}
}

func TestQueueSettledWaitsForFilesToStopChanging(t *testing.T) {
	l := NewLibrary(t.TempDir(), t.TempDir(), t.TempDir(), true, NewTMDB("", t.TempDir()))
	old := time.Now().Add(-2 * settleTime)
	l.movies = map[string]*Movie{
		"b":    {ID: "b", RelPath: "b.mkv", Status: StatusNeedsPrep, Found: old},
		"a":    {ID: "a", RelPath: "a.mkv", Status: StatusNeedsPrep, Found: old},
		"new":  {ID: "new", RelPath: "new.mkv", Status: StatusNeedsPrep, Found: time.Now()},
		"done": {ID: "done", RelPath: "done.mkv", Status: StatusReady, Found: old},
		"bad":  {ID: "bad", RelPath: "bad.mkv", Status: StatusFailed, Found: old},
	}
	l.queueSettled()
	if got := strings.Join(l.queue, ","); got != "a,b" {
		t.Fatalf("queued %q, want a,b (settled files that need converting, in folder order)", got)
	}
	if l.movies["new"].Status != StatusNeedsPrep {
		t.Fatalf("a file that just appeared was queued before it settled")
	}
}
