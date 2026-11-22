# Scenariile de eșec și dovezile lor

Fiecare scenariu are:
- un **test automat** (`go test -race ./...`, cu replici HTTP reale, Redis real prin protocol (miniredis) și stocarea comună în memorie);
- un **log real** de pe sistemul pornit cu Docker Compose (Cassandra cu 3 noduri, Redis, 3 replici DW, proxy, brokerul din Lab 1, `ingest`), produs de `scripts/demo.sh` (lab3-v1.1) și filtrat după correlation ID: `docs/evidence/demo-*.log`. Fișierele conțin răspunsurile clientului (status, `X-Cache`, `X-Upstream`, `X-Attempts`, salariul) și logurile tuturor componentelor.

Comparația cantitativă (cu cache / fără cache × sănătos / replică lentă / replică oprită / Redis oprit) e în `docs/evidence/README.md`, cu fișierele de rezultat în `docs/evidence/results/`.

Extrasele de mai jos păstrează doar câmpurile relevante (ora UTC, componenta, evenimentul).

## 1. Un GET lent, început înainte de un PUT, nu pune valoarea veche în cache

| | |
|---|---|
| Stare inițială | `emp-j-005` cu salariul 31000, în cache |
| Injectarea eșecului | `read_delay=1500ms` pe toate replicile: replica citește valoarea, apoi așteaptă 1,5 s înainte să răspundă. GET-ul trimis cu `Cache-Control: no-cache` ajunge la replică și apoi scrie în cache |
| Desfășurare | GET pornește (citește 31000) → după 0,4 s un PUT cu 32000 se termină și invalidează → GET-ul răspunde cu 31000 și **scrie** în Redis |
| Comportament observat | intrarea din Redis are contoarele citite înainte de PUT, `[6,55]`; contoarele curente sunt `[6,57]` |
| Recuperare | nu e nevoie: intrarea nu se potrivește, următorul GET e `MISS` și aduce 32000 |
| Garanția | o valoare calculată înaintea unei scrieri nu e servită după acea scriere, indiferent când ajunge în cache |
| Nu acoperă | o scriere făcută ocolind proxy-ul |

Test: `TestSlowGetStartedBeforePut_DoesNotCacheStaleValue`. Log: `docs/evidence/demo-race-001.log`.

```
client 14:17:29.25  GET (no-cache) pornește                       -> ajunge la dw-1, citește 31000
proxy  14:17:29.661 cache invalidated  keys=[gen:employees:item:emp-j-005 gen:employees:lists] reason=before_write  demo-race-001-2
dw-2   14:17:29.667 employee written   method=PUT version=28 changed=true                                        demo-race-001-2
proxy  14:17:29.667 cache invalidated  reason=after_write                                                         demo-race-001-2
proxy  14:17:30.756 proxied GET status=200 cache=MISS backend=dw-1 duration_ms=1503  (salary 31000, scris în Redis cu gens [6,55])  demo-race-001-1
proxy  14:17:31.046 proxied GET status=200 cache=MISS backend=dw-3  (salary 32000)                                demo-race-001-3
client 14:17:31.093 GET -> X-Cache: HIT (salary 32000)                                                            demo-race-001-4
```

## 2. Un PUT care expiră, dar a fost aplicat, invalidează

| | |
|---|---|
| Stare inițială | `emp-j-005` = 32000, în cache (`HIT`) |
| Injectarea eșecului | `write_delay=3s` pe toate replicile: scrierea e confirmată în Cassandra, răspunsul vine după 3 s; `UPSTREAM_TIMEOUT` = 2 s |
| Comportament observat | prima încercare (dw-2) **aplică** scrierea (`version=29 changed=true`) și expiră; retry pe dw-3 și dw-1: `changed=false` (PUT idempotent); clientul primește `504`, `X-Outcome: unknown` |
| Recuperare | invalidare înainte, **după** (oricare ar fi rezultatul) și încă o dată după `WRITE_GRACE` = 3 s (rezultat necunoscut) |
| Stare finală | GET imediat după: `MISS`, 33000; o singură versiune nouă |
| Garanția | o scriere cu rezultat necunoscut nu lasă în cache valoarea dinainte; retry-ul unui PUT nu creează versiuni în plus |

Teste: `TestPutTimesOutButApplied_CacheStillInvalidated`, `TestWriteCommittedAfterProxyGaveUp_DelayedInvalidationBoundsStaleness` (scrierea ajunge în bază **după** ce proxy-ul a renunțat și a invalidat; valoarea veche e servită cel mult `WRITE_GRACE`), `TestPutRetryAfterLostAnswerIsNoOp`. Log: `docs/evidence/demo-put-timeout-001.log`.

```
proxy 14:17:32.347 cache invalidated  reason=before_write
dw-2  14:17:32.352 employee written   method=PUT version=29 changed=true
proxy 14:17:34.348 upstream attempt failed backend=dw-2 attempt=1 error="context deadline exceeded" will_retry=true
dw-3  14:17:34.368 employee written   method=PUT version=29 changed=false
proxy 14:17:36.365 upstream attempt failed backend=dw-3 attempt=2 ... will_retry=true
dw-1  14:17:36.442 employee written   method=PUT version=29 changed=false
proxy 14:17:38.347 upstream attempt failed backend=dw-1 attempt=3 ... will_retry=false
proxy 14:17:38.348 cache invalidated  reason=after_write
proxy 14:17:38.348 proxied PUT status=504 attempts=3 duration_ms=6001
proxy 14:17:38.424 proxied GET status=200 cache=MISS backend=dw-2      (salary 33000)
proxy 14:17:41.350 cache invalidated  reason=delayed_after_ambiguous_write
```

## 3. Retry-ul unui GET nu are efecte (feed-ul de modificări)

| | |
|---|---|
| Injectarea eșecului | o replică răspunde la feed după 400 ms, peste `UPSTREAM_TIMEOUT` din test (150 ms) |
| Comportament observat | proxy-ul reîncearcă pe altă replică (`X-Attempts: 2`) și primește aceleași 3 modificări |
| Garanția | feed-ul e o citire pură cu cursor ținut de cititor: nicio închiriere, nicio încercare consumată, nicio DLQ. Un răspuns pierdut se recere la următorul poll |

Test: `TestChangeFeedRetryHasNoSideEffect`. Decizia: ADR 0005.

## 4. Modificarea unui client ajunge la nodul sursă (pull)

| | |
|---|---|
| Acțiune | `POST /employees/emp-x-003 {"salary":46000}` cu `Idempotency-Key`, apoi același POST cu aceeași cheie |
| Comportament observat | POST-ul cu cheia nouă: `version=11 changed=true`; repetarea cu aceeași cheie: `changed=false replayed=true`, `Idempotent-Replayed: true`; `source-xml` aplică versiunea 11 la următorul poll |
| Garanția | o modificare apare o singură dată, oricâte repetări; sursa aplică doar versiuni mai mari decât cea locală |

Test: `TestSourceNodesPublishAndPullClientModification`. Log: `docs/evidence/demo-pull-001.log`.

```
dw-3       14:17:42.708 employee written  method=POST id=emp-x-003 version=11 changed=true                  demo-pull-001-2
dw-1       14:17:42.742 employee written  method=POST id=emp-x-003 version=11 changed=false replayed=true   demo-pull-001-3
source-xml 14:17:44.598 modification pulled from the warehouse  id=emp-x-003 version=11 updated_by=demo-client salary=46000
```

## 5. O replică oprită, fără trafic: health check activ

| | |
|---|---|
| Injectarea eșecului | `docker compose stop dw-3`, **fără nicio cerere de la clienți** |
| Comportament observat | după 2 verificări eșuate (~4 s), `backend_down`; `/proxy/stats` arată `healthy: false` |
| Recuperare | `docker compose start dw-3` → după 2 verificări reușite, `backend_up` |
| Garanția | o replică indisponibilă iese din rotație chiar dacă nimeni nu-i trimite cereri |

Teste: `TestActiveHealthCheckWithoutTraffic` (verifică explicit că replica nu primește cereri de date), `TestActiveHealthCheckDetectsStoppedReplica`, `TestHealthCheckerFallAndRise`. Log: `docs/evidence/demo-health-001.log`.

```
proxy 14:17:51.085 backend removed from rotation (active health check) backend=dw-3 consecutive_failures=2 error="... dial tcp: lookup dw-3 ..."
proxy 14:17:57.087 backend back in rotation (active health check)     backend=dw-3 consecutive_successes=2
```

## 6. O replică trece `/readyz`, dar eșuează la cereri: circuit breaker

| | |
|---|---|
| Injectarea eșecului | `fail=true` pe dw-1: cererile de date primesc `503`, `/readyz` rămâne OK |
| Comportament observat | cererile trimise la dw-1 sunt reîncercate pe altă replică (`X-Attempts: 2`, clientul primește `200`); după 3 eșecuri, `breaker_open`, iar cererile nu mai ajung la dw-1 (`X-Attempts: 1`) |
| Recuperare | după `BREAKER_COOLDOWN` (5 s), o cerere de probă reușește: `breaker_closed` |

Teste: `TestBreakerOpensBetweenHealthChecks`, `TestBreakerTransitions`, `TestRequestErrorDoesNotTakeReplicasOutOfRotation` (un `500` nu deschide breaker-ul). Log: `docs/evidence/demo-breaker-001.log`.

## 7. Redis oprit

| | |
|---|---|
| Injectarea eșecului | `docker compose stop redis`, apoi un PUT |
| Comportament observat | GET-urile trec direct la replici (`X-Cache: BYPASS`); PUT-ul reușește, invalidarea nu se poate scrie (`invalidation_failed`) și e reținută |
| Recuperare | `docker compose start redis` → `redis_up`; invalidările reținute se scriu **înainte** de prima folosire a cache-ului; GET: `MISS` cu valoarea nouă |
| Garanția | Redis căzut nu oprește serviciul și nu-l încetinește: în benchmark, p99 = 3,9 ms, 0 erori; nicio valoare veche după revenire |
| Nu acoperă | mai multe replici de proxy, dintre care doar una e izolată de Redis (ADR 0002); repornirea proxy-ului cât timp Redis e oprit e scenariul 11 |

Test: `TestRedisDown_ProxyServesWithoutCache_AndLostInvalidationIsReplayed`. Log: `docs/evidence/demo-redis-down-001.log`.

## 8. Toate replicile indisponibile

| | |
|---|---|
| Injectarea eșecului | baza de date căzută (toate `/readyz` pică) sau toate replicile oprite |
| Comportament observat | `503 no_backend`; ce era în cache se servește în continuare (`HIT`) |

Teste: `TestAllReplicasDownGives503`, `TestCachedAnswersSurviveWhenEveryReplicaIsDown`.

## 9. Scrieri concurente pe replici diferite

| | |
|---|---|
| Acțiune | 30 de POST-uri concurente pe același angajat, prin proxy, împărțite round-robin pe 3 replici; 20 de patch-uri concurente prin 2 servicii pe Cassandra reală |
| Garanția | nicio modificare pierdută și niciuna aplicată de două ori (compare-and-set `IF version = ?`): `version` = 1 + numărul de modificări reale. Pe Cassandra cu RF=3, sub contenție mare, o rundă Paxos poate expira după ce a fost confirmată; dacă nici citirea `SERIAL` nu poate spune ce s-a întâmplat (a scris altcineva între timp), rezultatul e raportat ca necunoscut (503), nu reîncercat orbește, deci `1 + modificări ≤ version ≤ 1 + modificări + necunoscute` |
| Găsit | în prima rulare pe 3 noduri, driverul reîncerca automat LWT-ul expirat, iar scrierea se aplica de două ori (versiuni în plus). Reparat în lab3-v1.1 (ADR 0001) |

Teste: `TestConcurrentWritesThroughDifferentReplicasLoseNothing`, `TestConcurrentWritesGetConsecutiveVersions`, `TestCassandraConcurrentReplicasLoseNoUpdate` (pe 3 noduri, RF=3).

## 10. Un nod Cassandra oprit, apoi două (RF=3, QUORUM)

| | |
|---|---|
| Stare inițială | 3 noduri Cassandra, keyspace cu RF=3, citiri și scrieri `QUORUM` (2 din 3) |
| Injectarea eșecului | `docker compose stop cassandra-3`; apoi `docker compose stop cassandra-2` |
| Comportament observat cu un nod oprit | GET (`no-cache`) și PUT reușesc pe toate replicile DW; toate rămân în rotație |
| Comportament observat cu două noduri oprite | `/readyz` (citire la QUORUM) pică pe toate replicile DW → scoase din rotație → `503 no_backend` pentru ce nu e în cache, `HIT` pentru ce e; PUT-ul primește `503 no_backend` **fără** `X-Outcome: unknown` (n-a ajuns la nicio replică, deci sigur nu s-a aplicat) |
| Recuperare | `docker compose start cassandra-2 cassandra-3` → `/readyz` trece → replicile revin în rotație; GET întoarce ultima valoare confirmată |
| Garanția | un nod Cassandra căzut nu afectează serviciul; fără cvorum, nu se servesc date citite incorect, doar cache-ul |

Log: `docs/evidence/demo-cassandra-node-down-001.log`. Decizia: ADR 0001.

```
14:18:16  PUT  /employees/emp-j-005 -> 200 X-Changed: true (salary 35000)     3 noduri sus
          docker compose stop cassandra-3
14:18:19  GET  (no-cache)           -> 200 MISS dw-1 (salary 35000)
14:18:19  PUT                       -> 200 X-Changed: true dw-2 (salary 36000)
14:18:19  replici în rotație: dw-1, dw-2, dw-3 healthy
          docker compose stop cassandra-2
14:18:29  replici în rotație: dw-1, dw-2, dw-3 healthy:false
14:18:30  GET  (no-cache)           -> 503 no_backend
14:18:30  GET                       -> 200 HIT Age: 10 (salary 36000)
14:18:30  PUT                       -> 503 no_backend (fără X-Outcome)
          docker compose start cassandra-2 cassandra-3
14:18:48  replici în rotație: toate healthy
14:18:48  GET  (no-cache)           -> 200 MISS dw-1 (salary 36000)
```

## 11. Proxy-ul repornește cât timp Redis e oprit

| | |
|---|---|
| Stare inițială | `emp-j-005` în cache (`HIT`) |
| Injectarea eșecului | `docker compose stop redis` → PUT (invalidarea nu se poate scrie, e reținută **în memoria procesului**) → `docker compose restart proxy` (invalidarea reținută se pierde) → `docker compose start redis` (intrarea veche e încă în Redis, iar contoarele ei încă se potrivesc) |
| Comportament observat | procesul nou anunță la pornire `startup_invalidation`; la prima cerere după revenirea Redis scrie `gen:employees:all` (`pending_invalidations_written`); GET: `MISS`, valoarea nouă |
| Garanția | nicio valoare veche după repornirea proxy-ului, indiferent ce invalidări a pierdut procesul vechi; acoperă și un proxy care cade între commit și invalidare |
| Cost | cache gol după fiecare repornire a proxy-ului |

Test: `TestProxyRestartWhileRedisDown_OldEntryIsNotServed` (pică fără regula de pornire: valoarea veche e servită cu `HIT`). Log: `docs/evidence/demo-proxy-restart-001.log`. Decizia: ADR 0002.

```
proxy 14:18:49.459 cache invalidation failed, will be written before the cache is used again  reason=before_write
proxy 14:18:49.474 cache invalidation failed, ...                                             reason=after_write
      (docker compose restart proxy)
proxy 14:18:49.811 every entry cached before this start will be invalidated before the first use of the cache  keys=[gen:employees:all]
      (docker compose start redis)
proxy 14:19:00.453 pending invalidations written to Redis  keys=[gen:employees:all]
proxy 14:19:00.459 proxied GET status=200 cache=MISS backend=dw-2   (salary 38000, valoarea nouă)
```

## 12. Nod sursă prin brokerul din Lab 1

| | |
|---|---|
| Stare inițială | brokerul din Lab 1 (coada `employees.warehouse`), `ingest` abonat |
| Injectarea eșecului | `docker compose stop dw-1 dw-2 dw-3`, apoi publicarea unui eveniment (revizia 1); după repornirea replicilor: revizia 3, **același** eveniment cu revizia 3 (duplicat), revizia 2 (întârziată) |
| Comportament observat | publicarea reușește cu replicile oprite (`puback`); `ingest` primește 502/503, trimite `nack` tranzitoriu; brokerul relivrează cu backoff 0,5 s, 1 s, 2 s, 4 s; a 5-a livrare, după repornire, e aplicată (`201`) și confirmată; revizia 3 e aplicată; duplicatul și revizia 2 primesc `X-Stale` și `ack`, fără efect |
| Stare finală | salariul din revizia 3 (3000), coada goală, DLQ 0 |
| Garanția | o modificare publicată nu se pierde cât timp DW e oprit; un mesaj duplicat sau întârziat nu suprascrie o stare mai nouă |

Teste: `TestSourceThroughLab1Broker_ReachesTheWarehouse`, `TestBrokerDuplicateAndLateMessagesDoNotOverwrite`, `TestBrokerKeepsEventsWhileWarehouseIsDown`, `TestPublishWithoutQueueIsAnError` (pe brokerul real din Lab 1), `TestIngestOutcomes`. Log: `docs/evidence/demo-broker-001.log`. Decizia: ADR 0007.

```
broker 14:19:01.391 message accepted          message_id=cli-emp-demo-...-r1 correlation_id=demo-broker-001-1
broker 14:19:01.974 message will be retried   attempt=1 reason="warehouse unavailable" retry_in=500ms
broker 14:19:03.066 message will be retried   attempt=2 retry_in=1s
broker 14:19:04.894 message will be retried   attempt=3 retry_in=2s
broker 14:19:07.365 message will be retried   attempt=4 retry_in=4s
ingest 14:19:11.379 event applied to the warehouse  attempt=5 revision=1 status=201 changed=true stale=false
broker 14:19:11.382 message acked             attempt=5
ingest 14:19:18.435 event applied to the warehouse  revision=3 status=200 changed=true  stale=false   demo-broker-001-3
ingest 14:19:18.869 event applied to the warehouse  revision=3 status=200 changed=false stale=true    demo-broker-001-4 (duplicat)
ingest 14:19:19.319 event applied to the warehouse  revision=2 status=200 changed=false stale=true    demo-broker-001-5 (întârziat)
```
