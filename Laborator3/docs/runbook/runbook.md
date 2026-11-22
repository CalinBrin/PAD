# Runbook

## Pornire

```bash
docker compose up --build -d     # prima pornire: ~3 minute (3 noduri Cassandra, pe rând)
docker compose ps                # cassandra-1..3, redis, dw-1..3, proxy, broker: healthy
```

Ordinea: `cassandra-1` → `cassandra-2` → `cassandra-3` (pe rând: împreună ar primi aceleași token-uri) → `schema` (creează keyspace-ul cu RF=3, se oprește cu 0) → `dw-1..3` → `redis`, `proxy`, `broker` (Lab 1) → `ingest`, `source-json`, `source-xml`, `source-broker` (câte 20 de angajați fiecare).

**Memorie.** 3 noduri Cassandra iau ~5 GB (în Docker Desktop: Settings → Resources, cel puțin 6 GB). Cu mai puțin, folosește varianta cu un nod (fără toleranță la căderea unui nod, ADR 0001):

```bash
export COMPOSE_FILE=docker-compose.yml:docker-compose.single.yml      # macOS / Linux
$env:COMPOSE_FILE = "docker-compose.yml;docker-compose.single.yml"     # Windows (PowerShell)
docker compose up --build -d
```

Cu `COMPOSE_FILE` setat, toate comenzile `docker compose` și scripturile (`smoke`, `demo`, `bench`) folosesc varianta cu un nod. Varianta are volumul ei (datele clusterului, cu RF=3, nu pot fi citite la QUORUM de un singur nod). Revenirea la 3 noduri: închide terminalul sau `unset COMPOSE_FILE` (PowerShell: `Remove-Item Env:COMPOSE_FILE`).

## Verificări

| Ce vrei să știi | Comandă |
|---|---|
| Replicile în rotație, breaker-e, cereri per replică | `curl -s localhost:8081/proxy/stats` |
| Rata de HIT, invalidări, erori Redis | idem, secțiunea `cache` |
| Conexiuni spre DW reutilizate | idem, `upstream.conns_new` / `conns_reused` |
| Clienții și conexiunile lor | `curl -s localhost:8081/proxy/clients` |
| O cerere anume | `curl -s localhost:8081/proxy/requests/<correlation-id>` |
| Fluxul unei cereri prin toate componentele | `docker compose logs \| grep <correlation-id>` |
| Un angajat (JSON / XML) | `curl -s localhost:8080/employees/emp-j-001`, `curl -s -H 'Accept: application/xml' localhost:8080/employees/emp-x-001` |
| Starea unei replici | `curl -s localhost:9101/admin/faults` (9102, 9103) |
| Datele din Cassandra | `docker compose exec cassandra-1 cqlsh -e "SELECT id, version, updated_by FROM pad_lab3.employees"` |
| Cheile din Redis | `docker compose exec redis redis-cli --scan --pattern 'gen:*'` |
| Nodurile Cassandra (UN = up, normal) | `docker compose exec cassandra-1 nodetool status` |
| Coada brokerului (Lab 1): în așteptare, în curs, retry, DLQ | `curl -s 127.0.0.1:8091/stats` |
| Mesajele din DLQ | `curl -s '127.0.0.1:8091/dlq?queue=employees.warehouse'` |
| Ce a aplicat `ingest` | `docker compose logs ingest \| grep event_applied` |

## Situații și acțiuni

**`/proxy/stats` arată o replică `healthy: false`.** Health check-ul activ o consideră indisponibilă (`/readyz` eșuează: proces oprit sau Cassandra inaccesibilă din acea replică). Traficul merge la celelalte. Verifică `docker compose logs dw-N`. Revine singură după 2 verificări reușite.

**O replică are `breaker: open`.** Replica a răspuns cu 502/503/504 sau n-a răspuns la 3 cereri la rând, deși `/readyz` poate fi OK. După 5 s trece o cerere de probă. Verifică logurile replicii (`storage_error`, `timeout`).

**Clienții primesc `503 no_backend`.** Nicio replică în rotație. Cel mai des, Cassandra e căzută (toate `/readyz` pică): `docker compose ps`, `docker compose exec cassandra-1 nodetool status`. Ce e în cache se servește în continuare.

**Clienții primesc `504` cu `X-Outcome: unknown` la o scriere.** Replicile nu au răspuns în 2 s. Scrierea **poate fi aplicată**. Repetă un PUT (e idempotent) sau un POST cu aceeași `Idempotency-Key`, ori citește cu `Cache-Control: no-cache`.

**`cache.available: false`, `X-Cache: BYPASS`.** Redis e inaccesibil. Serviciul merge fără cache. La revenire, logul arată `redis_up`, iar invalidările pierdute se scriu automat. Verifică `docker compose ps redis`.

**Hit ratio mic.** Scrierile frecvente pe aceiași angajați îi invalidează (corect). Fiecare scriere invalidează și listele. Verifică `cache.invalidations` față de `requests`.

**Un nod sursă logează `pull failed`.** Proxy-ul sau replicile nu răspund. Sursa reîncearcă la următorul poll, cu același cursor, și nu pierde nimic.

**Un nod Cassandra e oprit (`nodetool status` arată `DN`).** Cu 3 noduri, serviciul merge (QUORUM = 2 din 3). Pornește nodul (`docker compose start cassandra-N`); scrierile pierdute de el îi sunt trimise automat (hinted handoff).

**Două noduri Cassandra oprite: toate replicile DW `healthy: false`.** Cvorumul e pierdut, iar `/readyz` pică intenționat. Clienții primesc `503 no_backend`, sau `HIT` din cache. Pornește nodurile; replicile revin în rotație după 2 verificări reușite.

**Coada `employees.warehouse` crește (`pending`, `retrying`).** `ingest` nu poate scrie: verifică `docker compose logs ingest` (`event_retry`) și starea replicilor. Mesajele așteaptă în broker; după revenire sunt aplicate în ordine, iar duplicatele sunt ignorate (`X-Stale`).

**Mesaje în DLQ.** Evenimentul a fost respins (4xx: date invalide, tip necunoscut) sau a eșuat de 8 ori. Le vezi la `/dlq?queue=employees.warehouse`. Republicarea se face cu o revizie mai mare (`client publish <id> <revizie> ...`).

**Proxy-ul a repornit.** Cache-ul e gol intenționat: tot ce era cache-uit înainte de pornire e invalidat (`startup_invalidation`). Hit ratio-ul revine după primele cereri.

## Injectarea eșecurilor (demo)

```bash
curl -X POST 'localhost:9102/admin/faults?latency=200ms'     # dw-2 lent
curl -X POST 'localhost:9101/admin/faults?fail=true'         # dw-1 răspunde 503 (readyz OK)
curl -X POST 'localhost:9103/admin/faults?ready=false'       # dw-3 pică /readyz
curl -X POST 'localhost:9101/admin/faults?write_delay=3s'    # scrierea se aplică, răspunsul întârzie
curl -X POST 'localhost:9101/admin/faults?read_delay=1500ms' # citirea se face, răspunsul întârzie
curl -X POST 'localhost:9101/admin/faults?reset=1'
docker compose stop dw-2 ; docker compose start dw-2
docker compose stop redis ; docker compose start redis
docker compose stop cassandra-3 ; docker compose start cassandra-3
docker compose restart proxy
docker compose run --rm tools go run ./src/client -broker broker:7000 publish emp-x 1 name=X salary=100
curl -X POST 'localhost:8081/proxy/cache?enabled=false'
curl -X POST 'localhost:8081/proxy/balancer?algorithm=least_conn'
```

## Oprire

```bash
docker compose down        # păstrează datele (volume)
docker compose down -v     # șterge și datele Cassandra, Redis, ale surselor
```
