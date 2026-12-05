package proxy

import (
	"crypto/sha256"
	"crypto/subtle"
	"net/http"
	"strings"

	"pad-lab4/src/common/httpx"
)

// RequireToken lets a request through only if it carries
// "Authorization: Bearer <token>". Every route of the public listener is
// protected (reads and writes): the clients, the source nodes and ingest all
// send the token (PROXY_TOKEN). Without it the answer is 401 in the format of
// the contract (contracts/errors.md), before the cache or a replica is touched.
//
// The comparison is in constant time (on SHA-256 digests, so that the length
// of the token does not leak either).
func RequireToken(token string, next http.Handler) http.Handler {
	want := sha256.Sum256([]byte(token))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		scheme, got, ok := strings.Cut(r.Header.Get("Authorization"), " ")
		sum := sha256.Sum256([]byte(strings.TrimSpace(got)))
		if !ok || !strings.EqualFold(scheme, "Bearer") || subtle.ConstantTimeCompare(sum[:], want[:]) != 1 {
			w.Header().Set("WWW-Authenticate", `Bearer realm="pad-lab4"`)
			httpx.WriteError(w, r, http.StatusUnauthorized, "unauthorized", "missing or invalid bearer token")
			return
		}
		next.ServeHTTP(w, r)
	})
}
