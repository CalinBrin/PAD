package failure

import (
	"context"
	"encoding/json"
	"testing"
	"time"

	"pad-lab4/src/common/brokerx"
	"pad-lab4/src/common/httpx"
	"pad-lab4/src/common/logx"
	"pad-lab4/src/common/model"
	"pad-lab4/src/ingest/ingest"
	"pad-lab4/tests/testutil"
)

func delivery(typ string, payload any) brokerx.Delivery {
	b, _ := json.Marshal(payload)
	return brokerx.Delivery{Tag: 1, Attempt: 1, Message: brokerx.Message{ID: "m1", Type: typ, SchemaVersion: 1,
		CorrelationID: "ingest-test", Timestamp: time.Now().UTC(), Payload: b}}
}

// What the ingest consumer answers to the broker for each kind of event.
func TestIngestOutcomes(t *testing.T) {
	c := testutil.Start(t, testutil.Options{Replicas: 2})
	in := ingest.New(ingest.Config{Tries: 2, Backoff: 10 * time.Millisecond},
		httpx.NewClient(c.Server.URL, httpx.JSON, 3*time.Second), logx.Discard())
	ctx := context.Background()
	ok := model.EmployeeUpserted{Source: "s@h", Revision: 1, Employee: model.Employee{ID: "a", Name: "A"}}

	if got := in.Handle(ctx, delivery(model.EmployeeUpsertedType, ok)); got != ingest.Acked {
		t.Fatalf("valid event: %s", got)
	}
	if got := in.Handle(ctx, delivery(model.EmployeeUpsertedType, ok)); got != ingest.Acked {
		t.Fatalf("the same event again (redelivery) is acked, without effect: %s", got)
	}
	if e := testutil.Employee(t, c.Do(t, "GET", "/employees/a", nil, nil)); e.Version != 1 || e.UpdatedBy != "s@h" {
		t.Fatalf("applied once, by the source: %+v", e)
	}
	if got := in.Handle(ctx, delivery("OrderCreated", ok)); got != ingest.NackedPermanent {
		t.Fatalf("unknown type must go to the DLQ: %s", got)
	}
	if got := in.Handle(ctx, delivery(model.EmployeeUpsertedType, map[string]any{"revision": "x"})); got != ingest.NackedPermanent {
		t.Fatalf("unreadable payload must go to the DLQ: %s", got)
	}
	bad := model.EmployeeUpserted{Source: "s@h", Revision: 1, Employee: model.Employee{ID: "b"}} // no name
	if got := in.Handle(ctx, delivery(model.EmployeeUpsertedType, bad)); got != ingest.NackedPermanent {
		t.Fatalf("rejected by the warehouse (400) must go to the DLQ: %s", got)
	}
	c.Mem.SetFail(true) // the warehouse cannot store: 503
	ok.Revision = 2
	if got := in.Handle(ctx, delivery(model.EmployeeUpsertedType, ok)); got != ingest.NackedTransient {
		t.Fatalf("warehouse unavailable: transient nack (the broker retries), got %s", got)
	}
}
