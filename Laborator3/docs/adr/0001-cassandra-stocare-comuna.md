# ADR 0001: Cassandra comună tuturor replicilor DW

Status: acceptat (lab3-v1.0); în lab3-v1.1 clusterul are 3 noduri, la recomandarea de după evaluare. Decizia principală privind datele.

## Context

Etapa 2 cere mai multe noduri DW în spatele proxy-ului, iar proxy-ul trimite o cerere la oricare dintre ele. Orice replică trebuie deci să vadă aceleași date, inclusiv imediat după o scriere făcută de altă replică. Diagrama din enunț arată un `SyncService` între warehouse-uri. Recomandarea din enunț e o instanță Cassandra comună, „pentru evitarea sincronizării datelor”.

Remarca primită pe o soluție anterioară: „storage-ul rămâne un SQLite comun, valabil doar pe același host”.

## Decizie

- Toate replicile DW folosesc **același keyspace Cassandra** (`pad_lab3`) prin rețea. Replicile sunt fără stare și interschimbabile; nu există `SyncService`.
- Fiecare scriere este un **compare-and-set** (lightweight transaction, Paxos): `INSERT ... IF NOT EXISTS` pentru creare, `UPDATE ... IF version = ?` pentru modificare. La conflict, replica recitește și reîncearcă (`dw.Service.write`). Două replici care scriu concurent același angajat nu pierd nicio modificare (`TestCassandraConcurrentReplicasLoseNoUpdate`, pe Cassandra reală).
- **3 noduri, factor de replicare 3** (`cassandra-1..3` în `docker-compose.yml`). Citirile și scrierile folosesc consistența `QUORUM` (2 din 3), iar LWT-urile `LOCAL_SERIAL` (Paxos pe 2 din 3). O scriere confirmată e deci pe cel puțin 2 replici, iar o citire QUORUM atinge cel puțin una dintre ele, așa că vede ultima scriere confirmată chiar dacă un nod e oprit. Un nod oprit nu oprește nici citirile, nici scrierile (`demo-cassandra-node-down-001.log`).
- `/readyz` al unei replici DW citește tabelul **la QUORUM**. Când cad 2 din 3 noduri, datele nu mai pot fi citite sau scrise corect, așa că `/readyz` pică, health check-ul proxy-ului scoate replicile din rotație, iar proxy-ul servește doar ce are în cache (în același log). Înainte, `/readyz` citea `system.local`, care răspunde pe orice nod pornit, cu sau fără cvorum.
- Nodurile intră în cluster **pe rând** (`cassandra-3` după `cassandra-2`, după `cassandra-1`). Două noduri pornite simultan primesc aceleași token-uri și al doilea se oprește (`Bootstrap Token collision`, găsit la prima pornire).
- **Un LWT expirat nu e reîncercat orbește.** O rundă Paxos poate expira după ce a fost confirmată. Driverul o reîncerca automat, retry-ul vedea versiunea nouă, condiția `IF version = ?` eșua, iar serviciul aplica scrierea a doua oară (versiuni în plus, găsite de `TestCassandraConcurrentReplicasLoseNoUpdate` cu RF=3 și contenție mare). Acum driverul nu mai reîncearcă LWT-urile. Un LWT expirat se rezolvă cu o citire `SERIAL`, care termină orice rundă Paxos în curs: dacă rândul e al nostru (versiune, `updated_at`, `updated_by`), scrierea s-a aplicat; dacă versiunea e încă cea veche, sigur nu s-a aplicat și se reîncearcă; dacă între timp a scris altcineva, rezultatul e raportat ca **necunoscut** (503, `X-Outcome: unknown` la proxy), nu reîncercat. Același tipar ca la plata din Lab 2 (`GetCharge`).
- Feed-ul de modificări folosește un index SAI pe `updated_at` (Cassandra 5), fără scanarea tabelului.
- Schema e creată o singură dată de serviciul `schema` (`datawarehouse -migrate`), nu concurent de replici: modificările concurente de schemă în Cassandra produc dezacorduri de schemă.

## Alternative comparate

| Criteriu | **Cassandra comună** (ales) | SQLite comun (fișier pe volum) | PostgreSQL comun | O bază per replică + SyncService |
|---|---|---|---|---|
| Replici pe host-uri diferite | da (rețea) | **nu**: un fișier pe un singur host | da | da |
| Sincronizare între replici | nu e nevoie | nu e nevoie | nu e nevoie | da, cod propriu, consistență eventuală |
| Scrieri concurente pe același rând | LWT (`IF version = ?`) | blocare pe fișier, un singur scriitor | `UPDATE ... WHERE version = ?` / tranzacții | conflicte rezolvate de SyncService |
| Scalare orizontală a stocării | da (noduri, RF) | nu | verticală (replici de citire) | da, dar cu divergențe |
| Punct unic de cădere | nu (3 noduri, RF=3: tolerează un nod căzut) | da | da (fără failover) | nu |
| Recomandat în enunț | da | nu | nu | parțial (diagrama) |
| Cost în laborator | 3 noduri: ~5 GB RAM, ~3 min la prima pornire | zero | mic | mare (cod de sincronizare) |
| Interogări flexibile (offset, count) | slabe: fără `OFFSET`, `COUNT(*)` scanează | bune | foarte bune | depinde |

PostgreSQL ar fi fost mai simplu pentru paginare și numărare, dar nu scalează orizontal și nu e recomandarea enunțului. SQLite comun e exclus: nu funcționează cu replici pe host-uri diferite. SyncService adaugă exact problema pe care enunțul cere să o evităm.

## Consecințe

- Replicile DW pot fi adăugate sau oprite fără nicio migrare de date. Proxy-ul le tratează identic.
- Paginarea (`offset`/`limit`) citește și sare rândurile dinaintea `offset`, în ordinea token-urilor (stabilă, dar nu alfabetică). `total` folosește `COUNT(*)`, care scanează. Sunt acceptabile la sute sau mii de angajați, nu la milioane. Pentru volume mari: paginare după `paging state` (token opac) în loc de `offset`.
- LWT costă 4 runde Paxos. Scrierile sunt rare față de citiri (care trec mai ales prin cache), deci costul e acceptabil.

## Câte noduri: 1 sau 3

| | 1 nod (`docker-compose.single.yml`) | 3 noduri (implicit) |
|---|---|---|
| Replici ale fiecărui rând | 1 | 3 |
| `QUORUM` | 1 din 1: identic cu `ONE`, nu aduce nimic | 2 din 3 |
| Un nod oprit | datele sunt indisponibile | serviciul merge (citiri și scrieri) |
| Memorie pentru Docker | ~2 GB | ~5 GB (~1,7 GB per nod, cu heap de 512 MB) |
| Prima pornire | ~1 min | ~3 min (nodurile intră pe rând) |

Varianta cu un nod rămâne pentru laptopurile cu memorie puțină (`docker compose -f docker-compose.yml -f docker-compose.single.yml up -d`). Are volumul ei, pentru că datele clusterului (keyspace cu RF=3) nu pot fi citite la QUORUM de un singur nod.

## Limita cunoscută

Cu 3 noduri, căderea a **două** noduri oprește datele: replicile ies din rotație, iar proxy-ul servește doar ce e în cache. Toate nodurile rulează pe aceeași mașină Docker, deci o cădere a mașinii le oprește pe toate. În producție ar fi pe mașini (și rack-uri) diferite, cu `NetworkTopologyStrategy`.

Cassandra 5.0.2 are un bug în indexul SAI pentru o limită de interval înaintea epocii (anul 1, timpul zero din Go): `NullPointerException`. Prima citire a feed-ului (fără cursor) citește deci tot tabelul, fără `WHERE`. Bug-ul a fost găsit la rularea pe Cassandra reală, nu în testele cu stocarea în memorie.
