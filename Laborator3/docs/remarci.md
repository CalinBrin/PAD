# Remarcile primite pe o soluție anterioară: cum sunt evitate aici

| Remarca | Ce s-a făcut | Dovada |
|---|---|---|
| Un GET început înainte de un PUT pune valoarea veche în cache; fără contor de generație; fără test | contoare de generație citite **înainte** de cererea la DW și salvate în intrare; intrarea veche nu se mai potrivește | `TestSlowGetStartedBeforePut_DoesNotCacheStaleValue`, `docs/evidence/demo-race-001.log` |
| Un PUT care expiră, dar a fost aplicat, nu invalidează | invalidare după scriere oricare ar fi rezultatul, plus una întârziată (`WRITE_GRACE`) la rezultat necunoscut | `TestPutTimesOutButApplied_*`, `TestWriteCommittedAfterProxyGaveUp_*`, `demo-put-timeout-001.log` |
| Un GET reîncercat care închiriază (are efecte) | niciun GET nu are efecte; pull-ul folosește cursor ținut de cititor, fără lease; retry doar pentru operații idempotente | ADR 0005, ADR 0006, `TestChangeFeedRetryHasNoSideEffect` |
| Fără health check activ; documentația spune altceva decât codul | `HealthChecker` interoghează `/readyz` la 2 s, plus breaker pasiv; funcționează fără trafic | `TestActiveHealthCheckWithoutTraffic`, `demo-health-001.log` |
| Fără ADR, fără tag, un singur commit | 6 ADR-uri cu alternative comparate; commit-uri pe etape; tag `lab3-v1.0` | `docs/adr/`, `git log` |
| Dovezi doar într-un tabel, fără loguri și fișiere, fără comparație cu / fără cache | loguri reale per scenariu, fișiere JSON/CSV per rulare, comparație cu / fără cache × sănătos / lent / oprit / Redis oprit | `docs/evidence/` |
| „Smart proxy” neargumentat; fără Redis; SQLite valabil doar pe același host | ADR 0004 compară interpretările; Redis pentru cache și registru; Cassandra prin rețea | ADR 0001, ADR 0004 |

Fiecare remarcă are un ADR (decizia și alternativele), un test automat și un log de pe sistemul real; detaliile scenariilor sunt în `failure-scenarios.md`.

# Recomandările de după evaluare (lab3-v1.1)

| Recomandarea | Ce s-a făcut | Dovada |
|---|---|---|
| Dacă proxy-ul repornește cât timp Redis este oprit, invalidările din memorie se pierd. Persistați-le sau documentați limita și adăugați un test. | Nici persistență, nici doar documentare: **un proces nou de proxy invalidează tot cache-ul** (`gen:employees:all`) înainte de prima folosire, sau imediat ce Redis revine. Nu contează ce a pierdut procesul vechi. Acoperă și un proxy care cade între commit și invalidare, caz pe care un fișier de invalidări nu l-ar acoperi. Cost: cache gol după repornire. Alternativele sunt comparate în ADR 0002. | `TestProxyRestartWhileRedisDown_OldEntryIsNotServed` (pică fără regulă: valoarea veche e servită cu `HIT`), `demo-proxy-restart-001.log` |
| Nodurile sursă pot publica modificările prin brokerul din Lab 1–2, nu doar prin PUT direct. | Nod sursă nou, `source-broker`, care publică pe **brokerul din Lab 1** (construit din `../Laborator1`). Serviciul `ingest` consumă și scrie prin proxy, deci cache-ul rămâne corect. Revizia sursei (`X-Source-Revision`) face ca mesajele duplicate sau întârziate să nu suprascrie o stare mai nouă. | ADR 0007, `contracts/employee-events.md`, teste pe brokerul real (`TestSourceThroughLab1Broker_*`, `TestBrokerDuplicateAndLateMessagesDoNotOverwrite`, `TestBrokerKeepsEventsWhileWarehouseIsDown`), `demo-broker-001.log` |
| Un singur nod Cassandra (RF=1) înseamnă că QUORUM nu aduce nimic în plus. Documentați asta sau treceți la 3 noduri în compose. | **3 noduri în compose, RF=3**, QUORUM = 2 din 3. `/readyz` citește la QUORUM, deci fără cvorum replicile ies din rotație. Varianta cu un nod rămâne pentru laptopuri cu memorie puțină (`docker-compose.single.yml`), documentată ca fără toleranță la cădere. | ADR 0001, `demo-cassandra-node-down-001.log` (un nod oprit: totul merge; două: doar cache), smoke: „every replica of the keyspace is up” |

Ce au scos la iveală aceste modificări (reparat tot în lab3-v1.1):

- Cu RF=3 și contenție mare, driverul Cassandra **reîncerca automat un LWT expirat** care fusese deja confirmat, iar scrierea se aplica de două ori. Acum LWT-urile nu mai sunt reîncercate de driver: rezultatul se află cu o citire `SERIAL`, iar dacă nici ea nu poate spune, e raportat ca necunoscut (ADR 0001, `TestCassandraConcurrentReplicasLoseNoUpdate`).
- Nodurile Cassandra pornite simultan primeau aceleași token-uri. Acum intră în cluster pe rând.
- Un PUT care **n-a ajuns la nicio replică** primea `X-Outcome: unknown`, deși sigur nu se aplicase (`TestWriteNeverSentIsNotAmbiguous`).
