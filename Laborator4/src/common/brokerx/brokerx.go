// Package brokerx is a client of the message broker of Laboratory 1
// (Laborator1/contracts/broker-protocol.md): one JSON object per line over
// TCP. Frames: publish/puback, subscribe/suback, deliver, ack/nack, error.
//
// It is a separate implementation of the contract (the broker is another Go
// module), so Laboratory 3 depends on the protocol, not on the code of Lab 1.
package brokerx

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"sync"
	"time"
)

// Message is the envelope of Lab 1 (message-envelope.v1.schema.json).
type Message struct {
	ID            string          `json:"id"`
	Type          string          `json:"type"`
	Timestamp     time.Time       `json:"timestamp"`
	CorrelationID string          `json:"correlation_id"`
	SchemaVersion int             `json:"schema_version"`
	Payload       json.RawMessage `json:"payload"`
}

// Frame is one line of the protocol.
type Frame struct {
	Type        string   `json:"type"`
	Topic       string   `json:"topic,omitempty"`
	Group       string   `json:"group,omitempty"`
	Name        string   `json:"name,omitempty"`
	Prefetch    int      `json:"prefetch,omitempty"`
	ID          string   `json:"id,omitempty"`
	Tag         uint64   `json:"tag,omitempty"`
	Message     *Message `json:"message,omitempty"`
	Attempt     int      `json:"attempt,omitempty"`
	Redelivered bool     `json:"redelivered,omitempty"`
	Routed      int      `json:"routed,omitempty"`
	Reason      string   `json:"reason,omitempty"`
	Permanent   bool     `json:"permanent,omitempty"`
}

var (
	// ErrNotRouted: the broker accepted the message but no queue is bound to
	// the topic, so it was dropped. The message is NOT stored.
	ErrNotRouted = errors.New("no queue bound to the topic: message not stored")
	// ErrBroker: the broker answered with an error frame.
	ErrBroker = errors.New("broker error")
)

type conn struct {
	nc  net.Conn
	enc *json.Encoder
	dec *json.Decoder
}

func dial(ctx context.Context, addr string) (*conn, error) {
	d := net.Dialer{Timeout: 2 * time.Second}
	nc, err := d.DialContext(ctx, "tcp", addr)
	if err != nil {
		return nil, err
	}
	return &conn{nc: nc, enc: json.NewEncoder(nc), dec: json.NewDecoder(bufio.NewReader(nc))}, nil
}

// Publisher publishes messages and waits for the puback (the broker wrote
// the message to disk). It keeps one connection and dials again after an
// error. Safe for concurrent use (one publish at a time).
type Publisher struct {
	Addr    string
	Timeout time.Duration // deadline of one publish (default 5 s)

	mu sync.Mutex
	c  *conn
}

// Publish sends m on topic and returns once the broker stored it.
// An error means the outcome may be unknown (the connection broke after the
// broker stored the message): the caller publishes again with the same id;
// the consumer must be idempotent.
func (p *Publisher) Publish(ctx context.Context, topic string, m Message) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	timeout := p.Timeout
	if timeout <= 0 {
		timeout = 5 * time.Second
	}
	if p.c == nil {
		c, err := dial(ctx, p.Addr)
		if err != nil {
			return fmt.Errorf("dial broker: %w", err)
		}
		p.c = c
	}
	fail := func(err error) error {
		_ = p.c.nc.Close()
		p.c = nil
		return err
	}
	deadline := time.Now().Add(timeout)
	if d, ok := ctx.Deadline(); ok && d.Before(deadline) {
		deadline = d
	}
	_ = p.c.nc.SetDeadline(deadline)
	if err := p.c.enc.Encode(Frame{Type: "publish", Topic: topic, Message: &m}); err != nil {
		return fail(err)
	}
	for {
		var f Frame
		if err := p.c.dec.Decode(&f); err != nil {
			return fail(err)
		}
		switch {
		case f.Type == "puback" && f.ID == m.ID:
			if f.Routed == 0 {
				return ErrNotRouted
			}
			return nil
		case f.Type == "error":
			return fmt.Errorf("%w: %s", ErrBroker, f.Reason)
		}
	}
}

// Close closes the connection.
func (p *Publisher) Close() {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.c != nil {
		_ = p.c.nc.Close()
		p.c = nil
	}
}

// Delivery is one message delivered to a consumer. It stays in flight in the
// broker until Ack or Nack (or until the connection closes: then it is
// delivered again).
type Delivery struct {
	Tag         uint64
	Message     Message
	Attempt     int
	Redelivered bool
}

// Consumer is a subscription to topic.group.
type Consumer struct {
	c  *conn
	mu sync.Mutex // serialises the writes (ack/nack)
}

// Subscribe joins the group (the broker declares the queue topic.group).
func Subscribe(ctx context.Context, addr, topic, group, name string, prefetch int) (*Consumer, error) {
	c, err := dial(ctx, addr)
	if err != nil {
		return nil, fmt.Errorf("dial broker: %w", err)
	}
	_ = c.nc.SetDeadline(time.Now().Add(5 * time.Second))
	if err := c.enc.Encode(Frame{Type: "subscribe", Topic: topic, Group: group, Name: name, Prefetch: prefetch}); err != nil {
		_ = c.nc.Close()
		return nil, err
	}
	var f Frame
	if err := c.dec.Decode(&f); err != nil {
		_ = c.nc.Close()
		return nil, err
	}
	if f.Type != "suback" {
		_ = c.nc.Close()
		return nil, fmt.Errorf("%w: %s", ErrBroker, f.Reason)
	}
	_ = c.nc.SetDeadline(time.Time{})
	return &Consumer{c: c}, nil
}

// Next waits for the next delivery (or an error: the connection is gone).
func (c *Consumer) Next(ctx context.Context) (Delivery, error) {
	stop := context.AfterFunc(ctx, func() { _ = c.c.nc.SetReadDeadline(time.Now()) })
	defer stop()
	for {
		var f Frame
		if err := c.c.dec.Decode(&f); err != nil {
			if ctx.Err() != nil {
				return Delivery{}, ctx.Err()
			}
			return Delivery{}, err
		}
		if f.Type == "deliver" && f.Message != nil {
			return Delivery{Tag: f.Tag, Message: *f.Message, Attempt: f.Attempt, Redelivered: f.Redelivered}, nil
		}
	}
}

func (c *Consumer) send(f Frame) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	_ = c.c.nc.SetWriteDeadline(time.Now().Add(5 * time.Second))
	return c.c.enc.Encode(f)
}

// Ack confirms the processing: the broker removes the message.
func (c *Consumer) Ack(d Delivery) error {
	return c.send(Frame{Type: "ack", Tag: d.Tag, ID: d.Message.ID})
}

// Nack reports a failure. permanent=true sends the message to the DLQ at
// once; otherwise the broker retries it (with backoff, then DLQ).
func (c *Consumer) Nack(d Delivery, reason string, permanent bool) error {
	return c.send(Frame{Type: "nack", Tag: d.Tag, ID: d.Message.ID, Reason: reason, Permanent: permanent})
}

// Close leaves the group; deliveries not acked go back to the queue.
func (c *Consumer) Close() { _ = c.c.nc.Close() }
