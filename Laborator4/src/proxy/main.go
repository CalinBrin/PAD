// Command proxy is the reverse proxy in front of the data warehouse replicas.
package main

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"pad-lab4/src/common/httpx"
	"pad-lab4/src/common/logx"
	"pad-lab4/src/proxy/balancer"
	"pad-lab4/src/proxy/cache"
	"pad-lab4/src/proxy/proxy"
)

func main() {
	host, _ := os.Hostname()
	id := logx.Env("PROXY_ID", host)
	log := logx.New("proxy").With("proxy", id)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	threshold := logx.EnvInt("BREAKER_THRESHOLD", 3)
	cooldown := logx.EnvDuration("BREAKER_COOLDOWN", 5*time.Second)
	backends, err := balancer.ParseBackends(logx.EnvList("PROXY_BACKENDS", "dw-1=http://localhost:8000"),
		func() *balancer.Breaker { return balancer.NewBreaker(threshold, cooldown) })
	if err != nil {
		log.Error("configuration", "error", err)
		os.Exit(1)
	}
	pool := balancer.NewPool(backends, logx.Env("PROXY_ALGORITHM", balancer.RoundRobin))

	var c *cache.Redis
	var reg *proxy.Registry
	if addr := logx.Env("REDIS_ADDR", ""); addr != "" {
		var opts []cache.Option
		if logx.EnvBool("REDIS_TLS", false) {
			opts = append(opts, cache.WithTLS()) // Amazon ElastiCache, encryption in transit
		}
		c = cache.NewRedis(addr, logx.EnvDuration("REDIS_TIMEOUT", 200*time.Millisecond), opts...)
		defer c.Close()
		reg = proxy.NewRegistry(id, c.Client(), log)
		go reg.Run(ctx)
		c.OnUp = func() { log.Info("redis reachable again, cache back in use", "event", "redis_up") }
	} else {
		log.Warn("REDIS_ADDR not set: no cache, no shared client registry")
		reg = proxy.NewRegistry(id, nil, log)
	}

	p := proxy.New(proxy.Config{
		UpstreamTimeout: logx.EnvDuration("UPSTREAM_TIMEOUT", 2*time.Second),
		RequestTimeout:  logx.EnvDuration("REQUEST_TIMEOUT", 6*time.Second),
		MaxAttempts:     logx.EnvInt("MAX_ATTEMPTS", 3),
		RetryBackoff:    logx.EnvDuration("RETRY_BACKOFF", 50*time.Millisecond),
		CacheTTL:        logx.EnvDuration("CACHE_TTL", 30*time.Second),
		WriteGrace:      logx.EnvDuration("WRITE_GRACE", 3*time.Second),
		CacheEnabled:    logx.EnvBool("CACHE_ENABLED", true),
	}, pool, c, reg, log)

	hc := &balancer.HealthChecker{
		Pool:     pool,
		Interval: logx.EnvDuration("HEALTH_INTERVAL", 2*time.Second),
		Timeout:  logx.EnvDuration("HEALTH_TIMEOUT", time.Second),
		Fall:     logx.EnvInt("HEALTH_FALL", 2),
		Rise:     logx.EnvInt("HEALTH_RISE", 2),
		Client:   &http.Client{Transport: proxy.NewTransport()},
		Log:      log,
	}
	go hc.Run(ctx)

	// Authentication: with PROXY_TOKEN set, every request needs
	// "Authorization: Bearer <token>" (in AWS the token is generated on the
	// edge instance, /etc/pad/security.env). PROXY_REQUIRE_TOKEN makes the
	// proxy refuse to start without a token, so that a configuration error
	// cannot expose the API.
	var handler http.Handler = p
	token := logx.Env("PROXY_TOKEN", "")
	if token != "" {
		handler = proxy.RequireToken(token, p)
	} else if logx.EnvBool("PROXY_REQUIRE_TOKEN", false) {
		log.Error("PROXY_REQUIRE_TOKEN is set but PROXY_TOKEN is empty")
		os.Exit(1)
	} else {
		log.Warn("PROXY_TOKEN not set: the API accepts requests without authentication (local runs only)")
	}

	maxPerClient := logx.EnvInt("MAX_CONNS_PER_CLIENT", 100)
	listen := func(addr string) *proxy.LimitListener {
		ln, err := net.Listen("tcp", addr)
		if err != nil {
			log.Error("listen", "addr", addr, "error", err)
			os.Exit(1)
		}
		return &proxy.LimitListener{Listener: ln, MaxPerClient: maxPerClient, Reg: reg}
	}
	lim := listen(logx.Env("PROXY_LISTEN", ":8080"))
	public := lim // the listener of the clients (shown by GET /proxy/clients)

	// TLS: PROXY_TLS_LISTEN (the public port 443 in AWS) serves the same
	// handler over HTTPS with the certificate PROXY_TLS_CERT / PROXY_TLS_KEY.
	// PROXY_LISTEN then serves the services on the same instance only
	// (127.0.0.1:80), still with the token.
	var tlsLn net.Listener
	if addr := logx.Env("PROXY_TLS_LISTEN", ""); addr != "" {
		cert, err := tls.LoadX509KeyPair(logx.Env("PROXY_TLS_CERT", ""), logx.Env("PROXY_TLS_KEY", ""))
		if err != nil {
			log.Error("TLS certificate", "error", err)
			os.Exit(1)
		}
		public = listen(addr) // the per-client connection limit applies before the handshake
		tlsLn = tls.NewListener(public, &tls.Config{Certificates: []tls.Certificate{cert}, MinVersion: tls.VersionTLS12})
	}
	srv := &http.Server{
		Handler:           httpx.Middleware(log, handler),
		ReadHeaderTimeout: 5 * time.Second,
		// client connections are kept open (HTTP/1.1 keep-alive) between requests
		IdleTimeout:    logx.EnvDuration("CLIENT_IDLE_TIMEOUT", 120*time.Second),
		MaxHeaderBytes: 64 << 10,
	}
	admin := &http.Server{Addr: logx.Env("PROXY_ADMIN_LISTEN", ":8081"), Handler: p.AdminHandler(public), ReadHeaderTimeout: 5 * time.Second}
	go func() { _ = admin.ListenAndServe() }()
	go func() {
		<-ctx.Done()
		sctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(sctx)
		_ = admin.Shutdown(sctx)
	}()
	names := make([]string, 0, len(backends))
	for _, b := range backends {
		names = append(names, b.Name+"="+b.URL.String())
	}
	tlsAddr := ""
	if tlsLn != nil {
		tlsAddr = tlsLn.Addr().String()
		go func() {
			if err := srv.Serve(tlsLn); err != nil && !errors.Is(err, http.ErrServerClosed) {
				log.Error("TLS server failed", "error", err)
				os.Exit(1)
			}
		}()
	}
	log.Info("proxy listening", "event", "started", "addr", lim.Addr().String(), "tls_addr", tlsAddr, "admin", admin.Addr,
		"backends", names, "algorithm", pool.Algorithm(), "cache", p.CacheEnabled(), "auth", token != "")
	if err := srv.Serve(lim); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Error("server failed", "error", err)
		os.Exit(1)
	}
}
