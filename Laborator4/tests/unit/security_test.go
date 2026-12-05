package unit

// Tests of the protection of the public API (evaluation of Lab 4): the bearer
// token checked by the proxy and the clients talking HTTPS with the token.

import (
	"context"
	"encoding/json"
	"encoding/pem"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"pad-lab4/src/common/httpx"
	"pad-lab4/src/proxy/proxy"
)

func TestRequireToken(t *testing.T) {
	reached := 0
	h := proxy.RequireToken("s3cret-token", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reached++
		w.WriteHeader(http.StatusOK)
	}))
	cases := []struct {
		name, auth string
		want       int
	}{
		{"no header", "", http.StatusUnauthorized},
		{"wrong token", "Bearer nope", http.StatusUnauthorized},
		{"prefix of the token", "Bearer s3cret", http.StatusUnauthorized},
		{"other scheme", "Basic s3cret-token", http.StatusUnauthorized},
		{"token without scheme", "s3cret-token", http.StatusUnauthorized},
		{"right token", "Bearer s3cret-token", http.StatusOK},
		{"scheme is case-insensitive", "bearer s3cret-token", http.StatusOK},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			before := reached
			req := httptest.NewRequest(http.MethodPost, "/employees/emp-1", nil)
			if c.auth != "" {
				req.Header.Set("Authorization", c.auth)
			}
			rec := httptest.NewRecorder()
			h.ServeHTTP(rec, req)
			if rec.Code != c.want {
				t.Fatalf("status = %d, want %d", rec.Code, c.want)
			}
			if c.want != http.StatusUnauthorized {
				return
			}
			if reached != before {
				t.Error("a request without a valid token reached the proxy")
			}
			if got := rec.Header().Get("WWW-Authenticate"); got == "" {
				t.Error("401 without WWW-Authenticate")
			}
			var e struct {
				Code string `json:"code"`
			}
			if err := json.Unmarshal(rec.Body.Bytes(), &e); err != nil || e.Code != "unauthorized" {
				t.Errorf("body = %q, want the contract error with code unauthorized", rec.Body.String())
			}
		})
	}
}

// The clients (source nodes, ingest, CLI, load generator) reach a proxy that
// serves HTTPS with a private CA: they trust PROXY_CA_FILE and send
// PROXY_TOKEN.
func TestClientHTTPSWithTokenAndCA(t *testing.T) {
	srv := httptest.NewTLSServer(proxy.RequireToken("tok-123", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		httpx.Write(w, httpx.JSON, http.StatusOK, map[string]string{"ok": "yes"})
	})))
	defer srv.Close()
	ca := filepath.Join(t.TempDir(), "ca.crt")
	if err := os.WriteFile(ca, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: srv.Certificate().Raw}), 0o600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	t.Setenv("PROXY_CA_FILE", ca)
	t.Setenv("PROXY_TOKEN", "tok-123")
	resp, err := httpx.NewClient(srv.URL, httpx.JSON, 5*time.Second).Do(ctx, http.MethodGet, "/employees", nil, nil)
	if err != nil {
		t.Fatalf("HTTPS with the CA: %v", err)
	}
	if resp.Status != http.StatusOK {
		t.Fatalf("status = %d, want 200 (token sent)", resp.Status)
	}

	t.Setenv("PROXY_TOKEN", "")
	resp, err = httpx.NewClient(srv.URL, httpx.JSON, 5*time.Second).Do(ctx, http.MethodGet, "/employees", nil, nil)
	if err != nil || resp.Status != http.StatusUnauthorized {
		t.Fatalf("without token: status %v, err %v; want 401", resp, err)
	}

	t.Setenv("PROXY_CA_FILE", "")
	t.Setenv("PROXY_TOKEN", "tok-123")
	if _, err := httpx.NewClient(srv.URL, httpx.JSON, 5*time.Second).Do(ctx, http.MethodGet, "/employees", nil, nil); err == nil {
		t.Fatal("a certificate of an unknown CA was accepted")
	}
}
