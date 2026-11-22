# Dovezi

| Fișier | Ce conține | Produs de |
|---|---|---|
| `results/*.json` | o rulare de încărcare: latențe (p50, p90, p95, p99, max), throughput, statusuri, `X-Cache`, distribuția pe replici, contoarele proxy-ului (cereri la DW, retry, conexiuni noi/reutilizate) | `scripts/bench.sh` → `loadgen` |
| `results/summary.csv` | un rând per rulare | idem |
| `results/summary.md` | tabelul tuturor rulărilor | `loadgen -summarize` |
| `demo-*.log` | un scenariu de eșec (11 scenarii): răspunsurile clientului și logurile tuturor componentelor, filtrate după correlation ID | `scripts/demo.sh` (sau `demo.ps1`) |

Explicația scenariilor: `docs/failure-scenarios.md`.

## Măsurătorile (lab3-v1.1: 3 noduri Cassandra)

Condiții: un MacBook (Apple Silicon, Docker Desktop, 8 GB pentru Docker). Toate containerele rulează pe aceeași mașină: **3 noduri Cassandra** (RF=3, QUORUM), Redis, 3 replici DW, proxy, brokerul din Lab 1, `ingest`, 3 noduri sursă și generatorul de încărcare. `loadgen` rulează în rețeaua Docker (serviciul `tools`), cu 16 clienți concurenți, fiecare cu conexiunea lui keep-alive, timp de 20 s. Workload: 50 de angajați, acces Zipf (câțiva angajați „fierbinți”), 98% `GET /employees/{id}`, 2% `PUT` (care invalidează).

Eșecurile sunt injectate din afară, în timpul rulării: latență pe portul de administrare al lui dw-2, `docker compose stop dw-2`, `docker compose stop redis`.

| Rulare | Scenariu | Cache | req/s | p50 ms | p95 ms | p99 ms | Cereri la DW / cerere | Erori | Pe replici |
|---|---|---|---|---|---|---|---|---|---|
| 01 | sănătos | da | **11 332** | **0,93** | 3,99 | 6,83 | **0,156** | 0 | 11 803 / 11 807 / 11 803 |
| 02 | sănătos | nu | 8 293 | 1,74 | 3,13 | 4,87 | 1,000 | 0 | 55 305 / 55 302 / 55 305 |
| 03 | dw-2 lent (+200 ms) | da | **2 916** | 0,15 | 1,99 | 203,08 | 0,077 | 0 | 1 509 / 1 508 / 1 508 |
| 04 | dw-2 lent (+200 ms) | nu | 230 | 2,02 | 202,96 | 205,34 | 1,006 | 0 | 1 557 / 1 557 / 1 557 |
| 05 | dw-2 lent, `least_conn` | nu | **6 060** | 1,54 | 2,49 | 4,74 | 1,000 | 0 | 59 947 / **588** / 61 357 |
| 06 | dw-2 oprit în timpul rulării | da | 11 626 | 0,95 | 3,79 | 6,12 | 0,152 | **0** (14 retry) | 17 724 / 6 / 17 729 |
| 07 | dw-2 oprit | nu | 8 212 | 1,77 | 3,17 | 4,75 | 1,000 | 0 | 82 145 / 0 / 82 142 |
| 08 | Redis oprit (cache pornit, indisponibil) | — | 9 724 | 1,49 | 2,58 | 3,87 | 1,000 | 0 | 64 848 × 3 |
| 09 | sănătos, 500 de angajați, acces uniform | da | 14 668 | 0,85 | 2,51 | 6,71 | 0,046 | 0 | 4 547 × 3 |

## Ce arată

**Cache vs fără cache, replici sănătoase (01 vs 02).** Cu cache: +37% throughput, p50 de 1,9 ori mai mic. Replicile primesc doar 15,6% din cereri (86% HIT). Coada distribuției (p95/p99) e puțin mai mare cu cache: un MISS face un drum în plus la Redis, iar Redis concurează pe același CPU cu restul. Câștigul principal e **încărcarea DW și Cassandra, de 6,4 ori mai mică**.

**Replică lentă (03, 04, 05).** Cu round-robin și fără cache, o treime din cereri așteaptă 200 ms, iar cei 16 clienți ajung blocați aproape tot timpul în ele: 230 req/s. Cache-ul crește throughput-ul de 12,7 ori (2 916 req/s), fiindcă doar MISS-urile mai ajung la replica lentă. p99 rămâne însă 200 ms. **Least-connections** rezolvă problema la rădăcină chiar fără cache (6 060 req/s, p99 4,7 ms): replica lentă are mereu cereri în curs, așa că nu mai e aleasă (588 din 122 000). Concluzia e în ADR 0003: round-robin pentru replici omogene, `least_conn` când una e degradată.

**Replică oprită în timpul rulării (06, 07).** 0 erori la clienți. Cele 14 cereri trimise la dw-2 înainte ca health check-ul să-l scoată din rotație au fost reîncercate pe altă replică. Restul s-a împărțit egal pe dw-1 și dw-3.

**Redis oprit (08).** Proxy-ul servește fără cache, fără erori și fără latență în plus (p99 3,9 ms): după prima eroare, nicio cerere nu mai așteaptă Redis. Throughput-ul e mai mare decât la 02 (cache oprit, Redis pornit) din cauza registrului de clienți. Cu Redis pornit, fiecare cerere produce 2 scrieri asincrone în Redis (ADR 0004), iar pe o singură mașină asta consumă CPU comun.

**Acces uniform pe 500 de angajați (09).** Scrierile de 2% se împart pe mai multe chei, iar o scriere invalidează doar angajatul ei și listele. Ca urmare: 97% HIT, 4,6% din cereri ajung la DW.

**3 noduri față de 1 nod.** Măsurătorile din `lab3-v1.0` (1 nod, RF=1) dădeau 13 232 req/s cu cache și 10 181 fără. Cu 3 noduri, throughput-ul scade cu 14–19%: o citire QUORUM întreabă 2 replici în loc de una, o scriere LWT face Paxos pe 2 din 3, iar cele 3 JVM-uri Cassandra (~5 GB) concurează pe aceeași mașină cu restul. În schimb, căderea unui nod nu mai oprește datele (`demo-cassandra-node-down-001.log`). Raporturile, adică efectul cache-ului, al lui least-connections și lipsa erorilor, rămân aceleași.

## Ce a schimbat prima rulare

Prima rulare a benchmark-ului (lab3-v1.0, 1 nod Cassandra, codul de dinainte de commit-ul `per-employee cache invalidation`) a găsit trei probleme. Toate au fost reparate, iar istoricul git le păstrează. Cifrele „după reparație” sunt ale lab3-v1.0 (1 nod):

| Problemă | Măsurat atunci | După reparație |
|---|---|---|
| O scriere invalida toată colecția (o singură generație); un HIT făcea 2 apeluri Redis secvențiale | cu cache **7 306** req/s (mai lent decât fără cache: 10 132), 41% HIT | 13 232 req/s, 87% HIT |
| Round-robin dădea cota replicii oprite vecinei ei | 29 189 / 15 / 58 363 | 19 658 / 9 / 19 659 |
| Cu Redis oprit, la fiecare secundă câteva cereri așteptau timeout-ul Redis | p99 163,8 ms | p99 2,66 ms |

## Reproducere

```bash
docker compose up -d --build
./scripts/bench.sh 20s 16      # ~4 minute; rescrie results/ (Windows: scripts\bench.ps1)
./scripts/demo.sh              # ~4 minute; rescrie demo-*.log (Windows: scripts\demo.ps1)
```

Cifrele absolute depind de mașină. Raporturile (cache / fără cache, round-robin / least-conn) și absența erorilor sunt cele care contează.
