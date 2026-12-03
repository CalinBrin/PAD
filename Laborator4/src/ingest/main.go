// Command ingest moves the employee events from the broker of Laboratory 1
// into the warehouse (through the proxy).
package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"
	"time"

	"pad-lab4/src/common/httpx"
	"pad-lab4/src/common/logx"
	"pad-lab4/src/ingest/ingest"
)

func main() {
	host, _ := os.Hostname()
	log := logx.New("ingest")
	c := httpx.NewClient(logx.Env("PROXY_URL", "http://localhost:8080"), httpx.JSON, logx.EnvDuration("INGEST_TIMEOUT", 8*time.Second))
	in := ingest.New(ingest.Config{
		BrokerAddr: logx.Env("BROKER_ADDR", "localhost:7000"),
		Topic:      logx.Env("BROKER_TOPIC", "employees"),
		Group:      logx.Env("BROKER_GROUP", "warehouse"),
		Name:       logx.Env("INGEST_NAME", "ingest@"+host),
		Tries:      logx.EnvInt("INGEST_TRIES", 3),
	}, c, log)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	log.Info("ingest starting", "event", "started")
	in.Run(ctx)
}
