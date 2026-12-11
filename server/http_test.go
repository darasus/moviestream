package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestEmbeddedBrowser(t *testing.T) {
	handler := newHandler(&Library{}, "Living Room <TV>")
	for path, contentType := range map[string]string{
		"/":                   "text/html",
		"/web/library.css":    "text/css",
		"/web/library.js":     "javascript",
		"/web/mark.svg":       "image/svg+xml",
		"/web/touch-icon.png": "image/png",
		"/web/horizon.jpg":    "image/jpeg",
		"/api/movies":         "application/json",
	} {
		t.Run(path, func(t *testing.T) {
			w := httptest.NewRecorder()
			handler.ServeHTTP(w, httptest.NewRequest(http.MethodGet, path, nil))
			if w.Code != http.StatusOK || w.Body.Len() == 0 {
				t.Fatalf("got status %d and %d bytes", w.Code, w.Body.Len())
			}
			if got := w.Header().Get("Content-Type"); !strings.Contains(got, contentType) {
				t.Fatalf("expected %q in Content-Type, got %q", contentType, got)
			}
			if path == "/" && !strings.Contains(w.Body.String(), "Living Room &lt;TV&gt;") {
				t.Error("missing or unescaped server name")
			}
		})
	}
}
