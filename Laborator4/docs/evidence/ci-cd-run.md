# CI/CD: rularea care a livrat lab4-v1.0

Rularea: https://github.com/CalinBrin/PAD/actions/runs/47186672470 (push pe `main`, commit `f00fd41`, 2026-12-03 19:35 UTC).

| Job | Rezultat | Durată |
|---|---|---|
| build and test (gofmt, vet, build, `go test -race ./...`, terraform fmt + validate) | success | 34 s |
| integration tests on a real Cassandra (Cassandra 5.0.2, container de serviciu) | success | 2 min 8 s |
| deploy to AWS (doar după ambele de mai sus) | success | 4 min |

## Testele

```
--- PASS: TestCassandraStore (0.76s)
    --- PASS: TestCassandraStore/cassandra (0.67s)
    --- PASS: TestCassandraStore/keyspaces-queries (0.09s)
    cassandra_test.go:153: version 21, 20 changes, 0 unknown outcomes
--- PASS: TestCassandraConcurrentReplicasLoseNoUpdate (0.40s)
ok    pad-lab4/tests/integration	1.169s
ok    pad-lab4/tests/contract	1.092s
ok    pad-lab4/tests/failure	4.664s
ok    pad-lab4/tests/integration	5.230s
ok    pad-lab4/tests/unit	1.022s
```

## Deploy-ul (`scripts/deploy.sh f00fd412404f`, din job-ul `deploy to AWS`)

Rolul IAM a fost preluat prin OIDC, fără secrete. Nodurile au fost actualizate unul câte unul, iar fiecare serviciu doar după ce cel dinainte răspundea cu noua versiune.

```
release f00fd412404f -> pad-lab4 (edge 13.60.5.99)
== dw-a
2026-12-03T19:40:12Z [dw-a] release f00fd412404f unpacked
2026-12-03T19:40:12Z [dw-a] creating / updating the Cassandra schema
2026-12-03T19:40:14Z [dw-a] pad@dw-1 up (release f00fd412404f)
2026-12-03T19:40:15Z [dw-a] pad@dw-2 up (release f00fd412404f)
2026-12-03T19:40:15Z [dw-a] release f00fd412404f deployed
== dw-b
2026-12-03T19:40:50Z [dw-b] release f00fd412404f unpacked
2026-12-03T19:40:52Z [dw-b] pad@dw-3 up (release f00fd412404f)
2026-12-03T19:40:52Z [dw-b] release f00fd412404f deployed
== edge
2026-12-03T19:41:12Z [edge] release f00fd412404f unpacked
2026-12-03T19:41:14Z [edge] pad@broker up (release f00fd412404f)
2026-12-03T19:41:15Z [edge] pad@proxy up (release f00fd412404f)
2026-12-03T19:41:18Z [edge] pad@ingest up (release f00fd412404f)
2026-12-03T19:41:22Z [edge] pad@source-json up (release f00fd412404f)
2026-12-03T19:41:25Z [edge] pad@source-xml up (release f00fd412404f)
2026-12-03T19:41:28Z [edge] pad@source-broker up (release f00fd412404f)
2026-12-03T19:41:28Z [edge] release f00fd412404f deployed
smoke test of http://ec2-13-60-5-99.eu-north-1.compute.amazonaws.com
1. The proxy answers and the source nodes have seeded the warehouse
  [OK]   GET /employees/emp-j-001  HTTP 200
2. Round robin over the 3 replicas (dw-1, dw-2 on dw-a; dw-3 on dw-b)
  [OK]   requests spread over the 3 replicas  dw-1 dw-2 dw-3 
3. Cache in Redis: MISS, then HIT
  [OK]   first GET reaches a replica  X-Cache=MISS
  [OK]   second GET served from the cache  X-Cache=HIT Age=0
4. JSON or XML, chosen by the client
  [OK]   Accept: application/xml gives XML  
  [OK]   GET /employees/?offset=1&limit=4 (list from Cassandra)  "total":60
5. Write to Cassandra (POST with Idempotency-Key), read back
  [OK]   POST applied  salary=39139 upstream=dw-3
  [OK]   same POST again: replayed, no new effect  
  [OK]   GET after POST sees the new value (cache invalidated)  X-Cache=MISS
6. Source node through the broker of Lab 1 (broker -> ingest -> proxy)
  [OK]   emp-b-001 written by source-broker  "updated_by":"source-broker@ip-10-40-0-10.eu-north-1.compute.internal"
All 10 checks passed.
release f00fd412404f deployed: http://ec2-13-60-5-99.eu-north-1.compute.amazonaws.com
```

## Rulările care au eșuat înainte, și de ce

Primele trei rulări de după publicare au găsit două probleme. Pipeline-ul s-a oprit la fiecare fără să lase sistemul într-o stare greșită:

| Rularea | Unde a eșuat | Cauza | Corectura |
|---|---|---|---|
| [47182716621](https://github.com/CalinBrin/PAD/actions/runs/47182716621) | `deploy`, la preluarea rolului: `Not authorized to perform sts:AssumeRoleWithWebIdentity` | repository-ul folosește *immutable subject claims*: tokenul GitHub are subiectul `repo:CalinBrin@204615760/PAD@1409236157:ref:refs/heads/main`, nu `repo:CalinBrin/PAD:...` | rolul acceptă ambele forme (`github_immutable_subject` în `variables.tf`) |
| [47183722755](https://github.com/CalinBrin/PAD/actions/runs/47183722755), [47185022310](https://github.com/CalinBrin/PAD/actions/runs/47185022310) | smoke test, după un deploy reușit: „requests spread over the 3 replicas” a văzut doar 2 replici | sursele interoghează proxy-ul în ritm regulat; cererile testului, tot regulate, s-au sincronizat cu ele și round robin-ul sărea mereu aceeași replică (secvența din logul proxy-ului: `dw-3 dw-1 dw-3 dw-1 ...`), deși toate 3 serveau (65/65/64 de cereri) | pauză aleatoare între cererile testului |

În ambele cazuri CI-ul (build, teste) trecuse, iar deploy-ul a lăsat aceeași versiune funcțională pe toate nodurile. Smoke test-ul doar a refuzat să declare succesul.
