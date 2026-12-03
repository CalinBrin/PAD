# ADR 0102: Cassandra și Redis pe EC2, nu servicii gestionate

Status: acceptat (lab4-v1.0). Păstrează logica din ADR 0001 (Cassandra comună, compare-and-set) și ADR 0002 (cache Redis cu contoare de generație) din Lab 3. Se schimbă doar unde rulează.

## Context

Planul inițial înlocuia dependențele cu servicii AWS gestionate (sarcina adițională „integrarea serviciilor cloud”):

- Cassandra cu 3 noduri → **Amazon Keyspaces** (compatibil CQL, același driver);
- Redis → **ElastiCache for Valkey**.

Codul pentru ele e scris și testat (`src/datawarehouse/store/keyspaces.go`, `cache.WithTLS`, `tests/unit/cloud_test.go`, `TestCassandraStore/keyspaces-queries` pe Cassandra reală în CI).

Verificarea pe contul nostru (AWS CLI, `eu-north-1`, după activarea completă a contului):

| Serviciu | Răspuns |
|---|---|
| EC2, VPC, IAM, EC2 Instance Connect, Budgets | funcționează |
| Keyspaces, DynamoDB, MemoryDB, ECS | `SubscriptionRequiredException` / `AccessDenied: needs a subscription` |
| ElastiCache, RDS, SQS | `OptInRequired` |
| S3 | `NotSignedUp` |

Pagina din consolă spune explicit că accesul e limitat pentru că „your account is currently on free plan”. Trecerea la planul plătit ar debloca serviciile, dar ar permite și taxarea cardului peste credite. Am refuzat-o pentru un proiect de facultate.

## Decizie

- **Cassandra 5 pe instanța `db`** (t4g.small, 2 GB RAM + 2 GB swap): imaginea oficială, un nod, heap 512 MB, rulată de Docker sub systemd (`pad-cassandra.service`). Schema e creată de `datawarehouse -migrate` la fiecare deploy pe `dw-a` (idempotent).
- **Redis (Valkey) pe instanța `edge`**, lângă proxy, ascultând doar pe `127.0.0.1`. Doar proxy-ul îl folosește.
- **Brokerul din Lab 1 pe `edge`**, cu jurnalul pe disc (`/var/lib/pad/broker`).
- **Suportul pentru Keyspaces și ElastiCache rămâne în cod**, nefolosit. Pe un cont cu plan plătit, trecerea înseamnă configurație (`DW_STORE=keyspaces`, `REDIS_ADDR=<endpoint>`, `REDIS_TLS=true`) plus resursele Terraform, fără cod nou.

## Alternative comparate

| Criteriu | **Pe EC2 (ales)** | Keyspaces + ElastiCache | DynamoDB în loc de Cassandra | Plan plătit |
|---|---|---|---|---|
| Disponibil pe Free plan | **da** | nu | nu | - |
| Cod nou | nimic (configurația din Lab 3) | conexiune + 3 interogări (scris) | un store nou | - |
| Administrare | noi: pornire, memorie, backup | AWS | AWS | - |
| Toleranța la căderea DB | **niciuna** (un nod) | 3 copii în 3 AZ | 3 AZ | - |
| Cost | inclus în VM (t4g.small) | cenți + ~12 USD/lună cache | cenți | risc de taxare peste credite |

## Consecințe

- **Cassandra are un singur nod**, deci un punct unic de cădere. Dacă `db` cade, replicile DW răspund 503 la `/readyz`, proxy-ul le scoate din rotație și servește doar din cache (comportamentul din Lab 3, ADR 0001). În Lab 3 clusterul avea 3 noduri cu RF=3. Trei noduri de ~2 GB fiecare ar cere instanțe care nu sunt gratuite.
- **QUORUM pe un nod = acel nod.** Garanțiile de consistență rămân (o singură copie), dar fără redundanță.
- **Redis e local pe `edge`.** Dacă `edge` cade, cade oricum și proxy-ul, singurul punct de intrare. Cache-ul nu adaugă un punct de cădere nou.
- **Sarcinile adiționale „containere” și „servicii gestionate” nu sunt făcute.** Nota rămâne 10 (8 + CI/CD + IaC).
