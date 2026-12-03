// Package ingest consumes the employee events from the broker of
// Laboratory 1 and writes them to the warehouse through the proxy (so the
// cache invalidation stays correct: nothing bypasses the proxy).
//
// Delivery is at-least-once (Lab 1 broker); the effect is applied once
// because the write is an idempotent PUT carrying the source revision.
package ingest

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"math/rand/v2"
	"net/http"
	"strconv"
	"time"

	"pad-lab4/src/common/brokerx"
	"pad-lab4/src/common/httpx"
	"pad-lab4/src/common/logx"
	"pad-lab4/src/common/model"
)

// Config of the consumer.
type Config struct {
	BrokerAddr string
	Topic      string
	Group      string
	Name       string
	Tries      int           // local attempts of the PUT before a transient nack
	Backoff    time.Duration // base of the jittered pause between local attempts
}

// Ingest is the consumer.
type Ingest struct {
	cfg Config
	c   *httpx.Client
	log *slog.Logger
}

func New(cfg Config, proxy *httpx.Client, log *slog.Logger) *Ingest {
	if cfg.Topic == "" {
		cfg.Topic = model.EventsTopic
	}
	if cfg.Group == "" {
		cfg.Group = "warehouse"
	}
	if cfg.Tries <= 0 {
		cfg.Tries = 3
	}
	if cfg.Backoff <= 0 {
		cfg.Backoff = 200 * time.Millisecond
	}
	if log == nil {
		log = logx.Discard()
	}
	return &Ingest{cfg: cfg, c: proxy, log: log}
}

// Outcome of one delivery.
type Outcome string

const (
	Acked           Outcome = "ack"
	NackedTransient Outcome = "nack"
	NackedPermanent Outcome = "nack_permanent"
)

// Run subscribes and processes deliveries until ctx ends, reconnecting with
// backoff when the broker is unreachable. prefetch=1: one message in flight,
// so the deliveries of a queue are processed in order (the source revision
// keeps the result right even when a retried message comes later).
func (in *Ingest) Run(ctx context.Context) {
	wait := 200 * time.Millisecond
	for ctx.Err() == nil {
		sub, err := brokerx.Subscribe(ctx, in.cfg.BrokerAddr, in.cfg.Topic, in.cfg.Group, in.cfg.Name, 1)
		if err != nil {
			in.log.Warn("broker unreachable, retrying", "event", "broker_unreachable", "error", err)
			select {
			case <-ctx.Done():
				return
			case <-time.After(wait):
			}
			if wait < 5*time.Second {
				wait *= 2
			}
			continue
		}
		wait = 200 * time.Millisecond
		in.log.Info("subscribed", "event", "subscribed", "topic", in.cfg.Topic, "group", in.cfg.Group)
		for {
			d, err := sub.Next(ctx)
			if err != nil {
				if ctx.Err() == nil {
					in.log.Warn("connection to the broker lost, reconnecting", "event", "broker_disconnected", "error", err)
				}
				break
			}
			switch in.Handle(ctx, d) {
			case Acked:
				err = sub.Ack(d)
			case NackedPermanent:
				err = sub.Nack(d, "rejected by the warehouse", true)
			default:
				err = sub.Nack(d, "warehouse unavailable", false)
			}
			if err != nil {
				break
			}
		}
		sub.Close()
	}
}

// Handle applies one delivery and says what to answer to the broker.
func (in *Ingest) Handle(ctx context.Context, d brokerx.Delivery) Outcome {
	m := d.Message
	log := in.log.With("message_id", m.ID, "correlation_id", m.CorrelationID, "attempt", d.Attempt)
	if m.Type != model.EmployeeUpsertedType || m.SchemaVersion != 1 {
		log.Warn("unknown message type, dead-lettered", "event", "message_rejected", "type", m.Type, "schema_version", m.SchemaVersion)
		return NackedPermanent
	}
	var ev model.EmployeeUpserted
	if err := json.Unmarshal(m.Payload, &ev); err != nil || ev.Revision <= 0 || !model.ValidID(ev.Employee.ID) {
		log.Warn("invalid payload, dead-lettered", "event", "message_rejected", "error", err)
		return NackedPermanent
	}
	ctx = logx.WithCorrelationID(ctx, m.CorrelationID)
	hdr := map[string]string{"From": ev.Source, "X-Source-Revision": strconv.FormatInt(ev.Revision, 10)}
	body := ev.Employee
	body.Version, body.UpdatedAt, body.UpdatedBy = 0, time.Time{}, ""
	for try := 1; try <= in.cfg.Tries; try++ {
		if try > 1 {
			pause := time.Duration(rand.Int64N(int64(in.cfg.Backoff<<(try-2)) + 1))
			select {
			case <-ctx.Done():
				return NackedTransient
			case <-time.After(pause):
			}
		}
		resp, err := in.c.Do(ctx, http.MethodPut, "/employees/"+ev.Employee.ID, body, hdr)
		switch {
		case err == nil && resp.Status < 300:
			log.Info("event applied to the warehouse", "event", "event_applied", "id", ev.Employee.ID,
				"revision", ev.Revision, "status", resp.Status, "changed", resp.Header.Get("X-Changed"),
				"stale", resp.Header.Get("X-Stale") == "true", "upstream", resp.Header.Get("X-Upstream"))
			return Acked
		case err == nil && resp.Status >= 400 && resp.Status < 500:
			log.Warn("event rejected by the warehouse, dead-lettered", "event", "message_rejected",
				"id", ev.Employee.ID, "status", resp.Status, "body", string(resp.Body))
			return NackedPermanent
		}
		reason := fmt.Sprint(err)
		if err == nil {
			reason = "HTTP " + strconv.Itoa(resp.Status)
		}
		log.Warn("warehouse write failed", "event", "event_retry", "id", ev.Employee.ID, "try", try, "error", reason)
	}
	return NackedTransient
}
