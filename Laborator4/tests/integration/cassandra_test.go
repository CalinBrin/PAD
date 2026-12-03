package integration

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"pad-lab4/src/common/model"
	"pad-lab4/src/datawarehouse/dw"
	"pad-lab4/src/datawarehouse/store"
)

// The Cassandra store, against a real Cassandra (docker compose run --rm tests).
// Skipped when CASSANDRA_HOSTS is not set.
func cassandra(t *testing.T) *store.Cassandra { return cassandraMode(t, false) }

// cassandraMode(t, true): the store restricted to the queries Amazon
// Keyspaces supports (store.CassandraConfig.ScanQueries).
func cassandraMode(t *testing.T, scanQueries bool) *store.Cassandra {
	hosts := os.Getenv("CASSANDRA_HOSTS")
	if hosts == "" {
		t.Skip("CASSANDRA_HOSTS not set (runs in docker compose run --rm tests)")
	}
	cfg := store.CassandraConfig{Hosts: strings.Split(hosts, ","), Keyspace: "pad_lab4_test", Timeout: 5 * time.Second, ScanQueries: scanQueries}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	rf := 1
	if os.Getenv("CASSANDRA_RF") == "3" {
		rf = 3
	}
	if err := store.Migrate(ctx, cfg, rf, func(string, ...any) {}); err != nil {
		t.Fatal(err)
	}
	c, err := store.OpenCassandra(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(c.Close)
	return c
}

func TestCassandraStore(t *testing.T) {
	t.Run("cassandra", func(t *testing.T) { testStore(t, cassandraMode(t, false)) })
	t.Run("keyspaces-queries", func(t *testing.T) { testStore(t, cassandraMode(t, true)) })
}

func testStore(t *testing.T, c *store.Cassandra) {
	ctx := context.Background()
	id := fmt.Sprintf("t-%d", time.Now().UnixNano())
	now := time.Now().UTC().Truncate(time.Millisecond)
	e := model.Employee{ID: id, Name: "Ana", Salary: 1, Version: 1, UpdatedAt: now, UpdatedBy: "test"}
	if err := c.CompareAndSet(ctx, e, 0); err != nil {
		t.Fatal(err)
	}
	if err := c.CompareAndSet(ctx, e, 0); !errors.Is(err, store.ErrConflict) {
		t.Fatalf("IF NOT EXISTS must fail the second time: %v", err)
	}
	got, err := c.Get(ctx, id)
	if err != nil || got.Name != "Ana" || got.Version != 1 || !got.UpdatedAt.Equal(now) {
		t.Fatalf("get: %v %+v", err, got)
	}
	e.Version, e.Salary = 2, 2
	if err := c.CompareAndSet(ctx, e, 5); !errors.Is(err, store.ErrConflict) {
		t.Fatalf("IF version = 5 must fail: %v", err)
	}
	if err := c.CompareAndSet(ctx, e, 1); err != nil {
		t.Fatal(err)
	}
	changed, err := c.ChangedSince(ctx, now.Add(-time.Second), 1000)
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, x := range changed {
		found = found || (x.ID == id && x.Version == 2)
	}
	if !found {
		t.Fatalf("ChangedSince must return %s", id)
	}
	for _, x := range changed {
		if !x.UpdatedAt.After(now.Add(-time.Second)) {
			t.Fatalf("ChangedSince returned %s, updated at %v, before the cursor", x.ID, x.UpdatedAt)
		}
	}
	if _, ok, _ := c.GetIdempotent(ctx, "k-"+id); ok {
		t.Fatal("unknown key")
	}
	if err := c.SaveIdempotent(ctx, "k-"+id, store.IdemRecord{RequestHash: "h", Status: 200, Employee: e}); err != nil {
		t.Fatal(err)
	}
	if r, ok, err := c.GetIdempotent(ctx, "k-"+id); err != nil || !ok || r.Employee.Salary != 2 {
		t.Fatalf("idempotency record: %v %v %+v", err, ok, r)
	}
	all, total, err := c.List(ctx, 0, 1000)
	if err != nil || total < 1 || len(all) != min(total, 1000) {
		t.Fatalf("list: %v total %d, %d rows", err, total, len(all))
	}
	if total >= 3 {
		page, total2, err := c.List(ctx, 1, 2)
		if err != nil || total2 != total || len(page) != 2 || page[0].ID != all[1].ID || page[1].ID != all[2].ID {
			t.Fatalf("list offset 1 limit 2: %v total %d, %d rows", err, total2, len(page))
		}
	}
}

// Two services (two warehouse replicas) write the same employee at the same
// time through Cassandra lightweight transactions (RF=3 in compose): no change
// is lost and none is applied twice. Under this much contention a Paxos round
// may time out after it was committed; the store resolves it with a SERIAL
// read, and when even that cannot tell (a newer write followed), it reports
// the outcome as unknown instead of retrying blindly. Hence:
// 1 + changed <= version <= 1 + changed + unknown.
func TestCassandraConcurrentReplicasLoseNoUpdate(t *testing.T) {
	c := cassandra(t)
	ctx := context.Background()
	replicas := []*dw.Service{dw.NewService(c, dw.Config{CASRetries: 100}), dw.NewService(c, dw.Config{CASRetries: 100})}
	id := fmt.Sprintf("cc-%d", time.Now().UnixNano())
	if _, err := replicas[0].Put(ctx, model.Employee{ID: id, Name: "X"}, "t", -1); err != nil {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	var changed, unknown atomic.Int64
	for i := 1; i <= 20; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			s := int64(i)
			res, err := replicas[i%2].Patch(ctx, id, model.EmployeePatch{Salary: &s}, "t", "")
			switch {
			case errors.Is(err, store.ErrUnavailable):
				unknown.Add(1)
			case err != nil:
				t.Error(err)
			case res.Changed:
				changed.Add(1)
			}
		}(i)
	}
	wg.Wait()
	e, err := c.Get(ctx, id)
	if err != nil {
		t.Fatal(err)
	}
	if e.Version < 1+changed.Load() || e.Version > 1+changed.Load()+unknown.Load() {
		t.Fatalf("version %d after %d changes and %d unknown outcomes", e.Version, changed.Load(), unknown.Load())
	}
	t.Logf("version %d, %d changes, %d unknown outcomes", e.Version, changed.Load(), unknown.Load())
}
