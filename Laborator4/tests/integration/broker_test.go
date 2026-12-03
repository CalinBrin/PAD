package integration

import (
	"context"
	"encoding/json"
	"fmt"
	"testing"
	"time"

	"pad-lab4/src/common/brokerx"
	"pad-lab4/src/common/httpx"
	"pad-lab4/src/common/logx"
	"pad-lab4/src/common/model"
	"pad-lab4/src/ingest/ingest"
	"pad-lab4/src/source-node/source"
	"pad-lab4/tests/testutil"
)

// brokerSetup: the system, the real broker of Lab 1, an ingest consumer on a
// topic of its own (so tests never mix with the compose flow).
func brokerSetup(t *testing.T) (*testutil.Cluster, string, string) {
	t.Helper()
	c := testutil.Start(t, testutil.Options{Replicas: 3})
	addr := testutil.Lab1Broker(t)
	topic := "employees-test-" + logx.NewID()[:8]
	// declare the queue before anything is published (in compose the broker
	// declares employees:warehouse at start, with -queues)
	setup, err := brokerx.Subscribe(context.Background(), addr, topic, "warehouse", "setup", 1)
	if err != nil {
		t.Fatal(err)
	}
	setup.Close()
	in := ingest.New(ingest.Config{BrokerAddr: addr, Topic: topic, Group: "warehouse", Name: "ingest-test",
		Backoff: 20 * time.Millisecond}, httpx.NewClient(c.Server.URL, httpx.JSON, 5*time.Second), logx.Discard())
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { in.Run(ctx); close(done) }()
	t.Cleanup(func() { cancel(); <-done })
	return c, addr, topic
}

// waitFor polls GET /employees/{id} (no-cache) until ok returns true.
func waitFor(t *testing.T, c *testutil.Cluster, id string, ok func(model.Employee) bool) model.Employee {
	t.Helper()
	var e model.Employee
	for i := 0; i < 100; i++ {
		r := c.Do(t, "GET", "/employees/"+id, nil, map[string]string{"Cache-Control": "no-cache"})
		if r.Status == 200 {
			e = testutil.Employee(t, r)
			if ok(e) {
				return e
			}
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Fatalf("%s never reached the expected state, last %+v", id, e)
	return e
}

// A source node publishes on the broker of Lab 1; the ingest service writes
// to the warehouse through the proxy; a later change follows the same path.
func TestSourceThroughLab1Broker_ReachesTheWarehouse(t *testing.T) {
	c, addr, topic := brokerSetup(t)
	pub := &brokerx.Publisher{Addr: addr}
	defer pub.Close()
	src := source.New(source.Config{Name: "src-broker", IDPrefix: "b", Seed: 3, Poll: time.Second, Broker: pub, Topic: topic},
		httpx.NewClient(c.Server.URL, httpx.JSON, 5*time.Second), logx.Discard())
	if err := src.Publish(context.Background()); err != nil {
		t.Fatal(err)
	}
	e := waitFor(t, c, "b-003", func(model.Employee) bool { return true })
	if e.UpdatedBy != src.From() || e.Version != 1 {
		t.Fatalf("written through the broker: %+v", e)
	}
	if err := src.MutateOnce(context.Background()); err != nil {
		t.Fatal(err)
	}
	// one of the three changed (+100): it reaches version 2
	changed := false
	for i := 0; i < 100 && !changed; i++ {
		for _, id := range []string{"b-001", "b-002", "b-003"} {
			r := c.Do(t, "GET", "/employees/"+id, nil, map[string]string{"Cache-Control": "no-cache"})
			changed = changed || testutil.Employee(t, r).Version == 2
		}
		time.Sleep(50 * time.Millisecond)
	}
	if !changed {
		t.Fatal("the change published on the broker never reached the warehouse")
	}
	// the pull path still works for a broker source: it sees its own change
	if _, err := src.PullOnce(context.Background()); err != nil {
		t.Fatal(err)
	}
}

func event(t *testing.T, id string, rev, salary int64) brokerx.Message {
	payload, _ := json.Marshal(model.EmployeeUpserted{Source: "src-test@host", Revision: rev,
		Employee: model.Employee{ID: id, Name: "Emp " + id, Salary: salary}})
	return brokerx.Message{ID: fmt.Sprintf("test-%s-r%d-%s", id, rev, logx.NewID()[:4]), Type: model.EmployeeUpsertedType,
		Timestamp: time.Now().UTC(), CorrelationID: fmt.Sprintf("test-%s-r%d", id, rev), SchemaVersion: 1, Payload: payload}
}

// At-least-once delivery: a duplicated message and an old state that arrives
// after a newer one change nothing (source revision).
func TestBrokerDuplicateAndLateMessagesDoNotOverwrite(t *testing.T) {
	c, addr, topic := brokerSetup(t)
	pub := &brokerx.Publisher{Addr: addr}
	defer pub.Close()
	ctx := context.Background()
	for _, m := range []brokerx.Message{event(t, "x", 2, 200), event(t, "x", 2, 200), event(t, "x", 1, 100)} {
		if err := pub.Publish(ctx, topic, m); err != nil {
			t.Fatal(err)
		}
	}
	// a marker published last: once it is applied, the three before it were processed (FIFO, prefetch 1)
	if err := pub.Publish(ctx, topic, event(t, "marker", 1, 1)); err != nil {
		t.Fatal(err)
	}
	waitFor(t, c, "marker", func(model.Employee) bool { return true })
	e := waitFor(t, c, "x", func(model.Employee) bool { return true })
	if e.Salary != 200 || e.Version != 1 {
		t.Fatalf("expected rev 2 applied once (salary 200, version 1), got %+v", e)
	}
}

// The warehouse is unavailable when the event arrives: the event stays in
// the broker (transient nack, redelivery with backoff) and is applied when
// the warehouse is back. The source does not wait for the warehouse.
func TestBrokerKeepsEventsWhileWarehouseIsDown(t *testing.T) {
	c, addr, topic := brokerSetup(t)
	pub := &brokerx.Publisher{Addr: addr}
	defer pub.Close()
	c.Mem.SetFail(true)
	if err := pub.Publish(context.Background(), topic, event(t, "late", 1, 42)); err != nil {
		t.Fatalf("publishing must work while the warehouse is down: %v", err)
	}
	time.Sleep(700 * time.Millisecond)
	c.Mem.SetFail(false)
	c.Health.CheckAll(t.Context())
	c.Health.CheckAll(t.Context())
	if e := waitFor(t, c, "late", func(model.Employee) bool { return true }); e.Salary != 42 {
		t.Fatalf("event applied after the recovery: %+v", e)
	}
}

// Publishing to a topic without any queue: the Lab 1 broker drops the
// message (routed=0); the publisher reports it as an error, never as success.
func TestPublishWithoutQueueIsAnError(t *testing.T) {
	addr := testutil.Lab1Broker(t)
	pub := &brokerx.Publisher{Addr: addr}
	defer pub.Close()
	err := pub.Publish(context.Background(), "no-queue-"+logx.NewID()[:6], event(t, "z", 1, 1))
	if err != brokerx.ErrNotRouted {
		t.Fatalf("expected ErrNotRouted, got %v", err)
	}
}
