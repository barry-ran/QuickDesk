package signaling_test

import (
	"bytes"
	"io/fs"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/gin-gonic/gin"
	signaling "quickdesk/signaling"
	"quickdesk/signaling/internal/handler"
)

// Compare every production file against what the actual Go admin route
// serves. Vite preview alone cannot catch omitted shared or lazy chunks.
func TestAdminBundle(t *testing.T) {
	engine := gin.New()
	handler.RegisterAdminUI(engine, signaling.WebDistFS)
	request := func(path string) *httptest.ResponseRecorder {
		res := httptest.NewRecorder()
		engine.ServeHTTP(res, httptest.NewRequest(http.MethodGet, "/admin/"+path, nil))
		return res
	}
	files := 0
	err := filepath.WalkDir("web/dist", func(path string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if entry.IsDir() {
			return nil
		}
		name := strings.TrimPrefix(filepath.ToSlash(path), "web/dist/")
		src, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		res := request(name)
		if res.Code != http.StatusOK || !bytes.Equal(res.Body.Bytes(), src) {
			t.Errorf("incomplete admin bundle: %s returned %d", name, res.Code)
		}
		mime := res.Header().Get("Content-Type")
		if strings.HasSuffix(name, ".js") && !strings.Contains(mime, "javascript") {
			t.Errorf("script MIME: %s, %s", name, mime)
		}
		if strings.HasSuffix(name, ".css") && !strings.Contains(mime, "text/css") {
			t.Errorf("style MIME: %s, %s", name, mime)
		}
		files++
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if files < 2 {
		t.Fatal("build the admin web before running tests")
	}
	index := request("")
	if index.Code != 200 || index.Header().Get("Cache-Control") != "no-cache" || !bytes.Equal(index.Body.Bytes(), request("devices").Body.Bytes()) {
		t.Error("SPA fallback must serve a revalidated index")
	}
	if res := request("assets/removed.js"); res.Code != 404 {
		t.Error("missing resource was served as HTML")
	}
	t.Logf("verified %d production files", files)
}
