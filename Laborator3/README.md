# PAD Lab 3: Web proxy (transparența în distribuire)

Un nod informativ **data warehouse (DW)** care servește angajați prin HTTP, în **JSON sau XML** la alegerea clientului, cu procesare concurentă a cererilor (etapa 1). În fața lui stă un **reverse proxy** prin care trece orice client (etapa 2):

- **smart proxy**: păstrează conexiunile clienților (keep-alive, limită per client) și ține în Redis registrul conexiunilor și al fiecărei cereri;
- **caching**: în Redis, cu invalidare corectă prin contoare de generație;
- **load balancing**: round-robin (sau least-connections) pe 3 replici DW, cu health check activ și circuit breaker.

Datele sunt într-o singură bază **Cassandra** cu 3 noduri (RF=3, QUORUM), comună replicilor, iar cache-ul și registrul clienților în **Redis** (recomandările din enunț). Nodurile sursă scriu cu PUT sau publică pe **brokerul din Lab 1**. Scris în Go, rulat cu Docker Compose.

## Versiunea evaluată

| Tag | Ce conține |
|---|---|
| `lab3-v1.0` | prima predare |
| `lab3-v1.1` | recomandările de după evaluare (mai jos) |

Corecturi în `lab3-v1.1` (detalii și dovezi: `docs/remarci.md`):

1. **Proxy repornit cât timp Redis e oprit.** Invalidările ținute în memorie se pierdeau. Acum un proces nou de proxy invalidează tot cache-ul înainte de prima folosire (`TestProxyRestartWhileRedisDown_OldEntryIsNotServed`, `demo-proxy-restart-001.log`, ADR 0002).
2. **Sursele pot publica prin brokerul din Lab 1.** `source-broker` publică evenimente `EmployeeUpserted`, iar `ingest` le scrie prin proxy. Revizia sursei (`X-Source-Revision`) face ca mesajele duplicate sau întârziate să nu suprascrie o stare mai nouă (ADR 0007, `contracts/employee-events.md`, `demo-broker-001.log`).
3. **3 noduri Cassandra, RF=3.** QUORUM = 2 din 3, deci un nod căzut nu oprește serviciul. `/readyz` citește la QUORUM. Varianta cu un nod rămâne pentru laptopuri cu memorie puțină (ADR 0001, `demo-cassandra-node-down-001.log`).
4. Găsit pe 3 noduri și reparat: un LWT expirat după commit nu mai e reîncercat orbește de driver (se aplica de două ori); se rezolvă cu o citire `SERIAL` (ADR 0001).

## Arhitectura

```mermaid
flowchart LR
    SJ[source-json] & SX[source-xml] & C[clienți] -->|HTTP :8080| P[proxy]
    SB[source-broker] -->|EmployeeUpserted| B[(broker Lab 1)] --> I[ingest] -->|PUT + revizie| P
    P <-->|cache, registru| R[(Redis)]
    P -->|round-robin, pool keep-alive| D1[dw-1] & D2[dw-2] & D3[dw-3]
    P -.->|GET /readyz la 2 s| D1 & D2 & D3
    D1 & D2 & D3 --> CS[(Cassandra: 3 noduri, RF=3)]
```

Detalii: `docs/diagrams/architecture.md`; diagrame de secvență (MISS/HIT, cursa GET/PUT, PUT expirat, replică oprită, pull, broker, proxy repornit): `docs/diagrams/sequence.md`.

## Structura

```
contracts/      http-api.md, errors.md, versioning.md, employee.schema.json, employee.xsd, employee-events.md
src/
  common/       logx (loguri, correlation ID, config), model (resursele, evenimentele), httpx (JSON/XML, negociere, client),
                brokerx (clientul protocolului brokerului din Lab 1)
  datawarehouse/  dw/ (controller.go = Controller, service.go = Service, faults.go), store/ (Cassandra, Memory)
  proxy/        proxy/ (proxy, registry = smart proxy, admin), balancer/ (pool, health, breaker), cache/ (Redis)
  source-node/  nodul sursă: PUT sau publicare pe broker + pull cu cursor
  ingest/       consumă evenimentele din broker și le scrie prin proxy
  client/       CLI (inclusiv publish pe broker)
  loadgen/      generator de încărcare, rezultate în fișiere
tests/          unit, contract, integration, failure (+ testutil: pornește replici, Redis și proxy reale)
deployment/     Dockerfile (toate serviciile, testele și uneltele)
docs/           adr/ (0001-0007), diagrams/, runbook/, failure-scenarios.md, guarantees-and-limits.md, remarci.md,
                evidence/ (demo-*.log, results/*.json, summary.csv, summary.md)
scripts/        smoke (verificare rapidă), demo (scenariile de eșec), bench (măsurătorile): .sh și .ps1
docker-compose.yml (3 noduri Cassandra), docker-compose.single.yml (varianta cu un nod), .env.example
```

Brokerul e construit din folderul vecin `../Laborator1`, deci proiectul se rulează din repository-ul întreg (cu `Laborator1` lângă `Laborator3`).

## Rulare

Necesită doar **Docker Desktop** (Windows sau macOS), pornit. Cassandra, Redis și brokerul nu se instalează: rulează în containere. Go nu e necesar.

**Memorie:** cele 3 noduri Cassandra iau ~5 GB. În Docker Desktop → Settings → Resources dă cel puțin **6 GB**. Dacă laptopul nu are atât, folosește varianta cu un nod. Setează o dată, în terminalul în care lucrezi, variabila de mai jos; toate comenzile `docker compose` și scripturile o folosesc apoi automat:

```powershell
$env:COMPOSE_FILE = "docker-compose.yml;docker-compose.single.yml"     # Windows (PowerShell)
```
```bash
export COMPOSE_FILE=docker-compose.yml:docker-compose.single.yml      # macOS / Linux
```

Varianta cu un nod pornește în ~1 minut și trece aceleași verificări, dar nu tolerează căderea nodului (ADR 0001). Scenariul 9 din demo (oprirea nodurilor Cassandra) are sens doar cu 3 noduri.

### 1. Pornirea

Din folderul `Laborator3`, în PowerShell (Windows) sau Terminal (macOS):

```
docker compose up --build -d
```

Prima pornire durează 3–5 minute: se descarcă imaginile, se compilează serviciile, apoi nodurile Cassandra pornesc pe rând (~1 minut fiecare). Verificare:

```
docker compose ps
```

`cassandra-1`, `cassandra-2`, `cassandra-3`, `redis`, `broker`, `dw-1`, `dw-2`, `dw-3` și `proxy` trebuie să fie `healthy`, iar `ingest`, `source-json`, `source-xml` și `source-broker` `Up`. `schema` apare doar cu `docker compose ps -a`, ca `Exited (0)`: a creat tabelele și s-a oprit.

### 2. Verificarea rapidă (~20 s)

Windows:
```powershell
powershell -ExecutionPolicy Bypass -File scripts\smoke.ps1
```
macOS / Linux:
```bash
./scripts/smoke.sh
```

Face 17 verificări pe sistemul pornit: proxy și 3 replici în rotație, MISS apoi HIT, JSON și XML, rutele din enunț, round-robin pe dw-1/dw-2/dw-3, POST cu `Idempotency-Key` și preluarea lui de nodul sursă XML, conexiuni reutilizate, registrul din Redis, angajații scriși prin brokerul din Lab 1, toate replicile Cassandra pornite. La final: `All 17 checks passed.`

(`-ExecutionPolicy Bypass` e necesar pentru că Windows blochează implicit scripturile `.ps1`; se aplică doar acestei comenzi.)

### 3. Încercat manual

Windows (în PowerShell scrie `curl.exe`, nu `curl`, care e alt program acolo):

```powershell
curl.exe -i http://localhost:8080/employees/emp-j-001                    # JSON; X-Cache: MISS
curl.exe -i http://localhost:8080/employees/emp-j-001                    # X-Cache: HIT
curl.exe -H "Accept: application/xml" http://localhost:8080/employees/emp-x-002
curl.exe "http://localhost:8080/employees/?offset=1&limit=4"
curl.exe -s http://127.0.0.1:8081/proxy/stats                           # cache, replici, conexiuni
docker compose logs -f proxy                                             # Ctrl+C pentru ieșire
```

macOS: aceleași comenzi, cu `curl` în loc de `curl.exe`. O modificare de la client (macOS):

```bash
curl -X POST localhost:8080/employees/emp-x-003 -H 'Idempotency-Key: k1' \
     -H 'Content-Type: application/json' -d '{"salary":45000}'
docker compose logs source-xml | grep change_applied                    # sursa a preluat-o (pull)
```

Clientul CLI din proiect (oriunde, rulează în Docker):
`docker compose run --rm tools go run ./src/client -url http://proxy:8080 -format xml get emp-x-001`

Un eveniment pe brokerul din Lab 1 (ajunge în DW prin `ingest`):
`docker compose run --rm tools go run ./src/client -broker broker:7000 publish emp-nou 1 name=Ana salary=1000`

### 4. Scenariile de eșec și măsurătorile

| | Windows | macOS / Linux | Durată | Rezultat |
|---|---|---|---|---|
| scenariile de eșec (11) | `powershell -ExecutionPolicy Bypass -File scripts\demo.ps1` | `./scripts/demo.sh` | ~4 min | `docs/evidence/demo-*.log` |
| măsurătorile | `powershell -ExecutionPolicy Bypass -File scripts\bench.ps1` | `./scripts/bench.sh` | ~4 min | `docs/evidence/results/` |

Ambele opresc și repornesc containere (replici DW, noduri Cassandra, redis, proxy) și rescriu fișierele de dovezi din repository. Scripturile PowerShell merg cu Windows PowerShell 5.1 (inclus în Windows) și cu PowerShell 7.

### 5. Testele automate

```
docker compose run --rm tests
```

Toate testele (unit, contract, integrare, eșec), cu detectorul de data race, plus testele pe Cassandra reală (3 noduri) și pe brokerul real din Lab 1. Cu Go 1.24+ instalat: `go test -race ./...` (testele Cassandra se sar; cele cu brokerul îl compilează din `../Laborator1`).

### 6. Oprirea

```
docker compose down       # oprește, păstrează datele
docker compose down -v    # oprește și șterge datele (Cassandra, Redis)
```

Probleme frecvente: `docs/runbook/runbook.md`.

## Cerințele laboratorului

| Cerință | Realizare | Unde |
|---|---|---|
| DW comunică concurent prin HTTP | `net/http`: o goroutine per cerere (thread-per-request), `DW_MAX_INFLIGHT` | `src/datawarehouse`, `guarantees-and-limits.md` |
| GET date, PUT de la nodurile de stocare, POST modificări, pull `GET update/employees` | toate, inclusiv rutele exacte din enunț (`/employee/?id=`, `/employees/?offset=&limit=`, `/update/employees/`) | `contracts/http-api.md` |
| Clientul alege XML / JSON | `Accept` (cu `q`) sau `?format=`; și la cereri (`Content-Type`); `406`/`415` | `httpx.Negotiate`, `TestNegotiate`, `TestContract` |
| Colecții thread-safe / acces exclusiv | compare-and-set în Cassandra (LWT), `RWMutex` în stocarea de test, `atomic`/`Mutex` în proxy; testele cu `-race` | ADR 0001, `TestConcurrent*` |
| Controller | `dw/controller.go` (rute → Service → Data) | schema din enunț |
| Toate cererile prin proxy | porturile DW nu sunt publicate; sursele și clienții folosesc `:8080` | `docker-compose.yml` |
| Smart proxy (conexiunile clienților) | keep-alive gestionat, limită per client, registrul conexiunilor și cererilor în Redis, pool spre DW | ADR 0004, `demo-smart-proxy-001.log` |
| Caching | Redis, invalidare per angajat prin contoare de generație, `ETag`/`304`, `Cache-Control` | ADR 0002, `demo-race-001.log` |
| Load balancing | round-robin / least-conn peste replicile disponibile; health check activ + breaker | ADR 0003, `demo-health-001.log` |
| Recomandare: Cassandra | o bază comună, fără SyncService; 3 noduri, RF=3, QUORUM | ADR 0001 |
| Recomandare: Redis | cache + registrul conexiunilor | ADR 0002, 0004 |
| Opțional: PUSH | nu: pull cu cursor, argumentat | ADR 0005 |
| Sursele prin brokerul din Lab 1–2 (recomandare după evaluare) | `source-broker` → broker Lab 1 → `ingest` → proxy; revizia sursei | ADR 0007 |

## Rezultatul măsurătorilor (pe scurt, 3 noduri Cassandra)

| Scenariu | Fără cache | Cu cache |
|---|---|---|
| 3 replici sănătoase | 8 293 req/s, p50 1,74 ms | **11 332 req/s, p50 0,93 ms**, doar 15,6% din cereri ajung la DW |
| dw-2 lent (+200 ms), round-robin | 230 req/s | 2 916 req/s |
| dw-2 lent, least-connections | **6 060 req/s** | |
| dw-2 oprit în timpul rulării | 0 erori | 0 erori (14 retry) |
| Redis oprit | | 9 724 req/s, p99 3,9 ms, 0 erori |

Analiza completă, inclusiv comparația cu `lab3-v1.0` (1 nod): `docs/evidence/README.md`.

## Livrabile

| Livrabil | Unde |
|---|---|
| contracte | `contracts/` |
| teste automate | `tests/` (`docker compose run --rm tests`) |
| diagrame | `docs/diagrams/` |
| ADR-uri | `docs/adr/0001` – `0007` |
| dovezile scenariilor de eșec | `docs/failure-scenarios.md`, `docs/evidence/demo-*.log` |
| comparația cu / fără cache | `docs/evidence/README.md`, `docs/evidence/results/` |
| instrucțiuni de reproducere | acest README, `docs/runbook/runbook.md`, `scripts/` |
| garanții și limite | `docs/guarantees-and-limits.md` |
| remarcile primite pe o soluție anterioară, recomandările de după evaluare și ce s-a făcut | `docs/remarci.md` |

## Teste

```
tests/unit         negociere JSON/XML, encode/decode, validare, patch idempotent, versiuni concurente,
                   PUT no-op și If-Match, anulare înainte de commit, fereastra feed-ului, breaker,
                   round-robin (și fără o replică), least-conn, health check fall/rise, revizia sursei
tests/contract     API-ul pe o replică și prin proxy: statusuri, câmpuri JSON (golden), XML, erori,
                   ETag/304, If-Match/412, Idempotency-Key, X-Source-Revision/X-Stale, aliasurile din enunț, feed,
                   antetele proxy-ului
tests/integration  distribuție round-robin, MISS/HIT, JSON/XML separat, invalidare per angajat și liste,
                   no-cache, feed necache-uit, surse JSON/XML + pull, pool spre DW, registrul clienților,
                   limita de conexiuni, least-conn cu replică lentă, scrieri concurente; Cassandra reală (RF=3);
                   brokerul real din Lab 1: sursă → broker → ingest → DW, duplicate și mesaje întârziate,
                   DW oprit, publicare fără coadă
tests/failure      cursa GET/PUT, PUT expirat dar aplicat, scriere confirmată după abandon, Redis oprit,
                   retry GET, POST cu/fără cheie, retry PUT no-op, retry feed, health check fără trafic,
                   replică oprită, breaker, 500 nu scoate replici, toate replicile căzute, cache cu replici căzute,
                   proxy repornit cu Redis oprit, scriere netrimisă nu e „necunoscută”, răspunsurile ingest
```
