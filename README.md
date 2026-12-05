# PAD
Programarea Aplicațiilor Distribuite

Laboratoarele la PAD. Toate sunt scrise în Go, se pornesc cu Docker Compose (Lab 4: în AWS, cu Terraform) și au aceeași structură: `src/`, `contracts/`, `tests/` (unit, contract, integration, failure), `docs/` (ADR-uri, diagrame, runbook, dovezi), `scripts/`. Fiecare folder are propriul README cu detaliile.

| Laborator | Tema | Ce conține | Versiunea evaluată |
|---|---|---|---|
| [Laborator1](Laborator1/) | Message broker | producer, broker, consumatori; protocol JSON peste TCP; ACK/NACK, retry limitat, deduplicare, dead-letter queue, persistență pe disc | tag `lab1-v1.1` (prima predare: `lab1-v1.0`) |
| [Laborator2](Laborator2/) | Message broker cu gRPC | același sistem, cu comunicarea pe gRPC + protobuf și un serviciu extern de plăți; versionare, deadline, cancellation, idempotency, fallback (outbox), răspuns pierdut după commit | tag `lab2-v1.0` |
| [Laborator3](Laborator3/) | Web proxy: transparența în distribuire | un data warehouse HTTP (JSON/XML) în 3 replici peste Cassandra cu 3 noduri (RF=3, QUORUM), în spatele unui reverse proxy cu cache în Redis, load balancing (round-robin / least-connections), health check activ, circuit breaker și registrul conexiunilor clienților; noduri sursă cu PUT, pull și publicare prin brokerul din Lab 1 | tag `lab3-v1.1` (prima predare: `lab3-v1.0`) |
| [Laborator4](Laborator4/) | Aplicația în nori | sistemul din Lab 3 pe 4 mașini virtuale Amazon EC2 (proxy, 2 × replici DW, Cassandra), infrastructura în Terraform (IaC), CI/CD în GitHub Actions (teste la fiecare push, deploy automat pe `main`, fără secrete: OIDC + chei SSH de 60 s); API public doar prin HTTPS, cu token la fiecare cerere; SSH fără port deschis spre internet (EC2 Instance Connect Endpoint); demonstrat cu o mașină virtuală oprită sub trafic; bonus: server MCP pentru Claude Desktop | tag `lab4-v1.1` (prima predare: `lab4-v1.0`) |

## Cerințe

- **Docker Desktop** (Windows sau macOS), pornit. Bazele de date, brokerul și celelalte servicii rulează în containere; nu se instalează nimic separat.
- Opțional, **Go 1.24+**, pentru rularea testelor fără Docker.
- Lab 3 pornește 3 noduri Cassandra (~5 GB): în Docker Desktop → Settings → Resources, cel puțin 6 GB. Cu mai puțină memorie are o variantă cu un nod (vezi `Laborator3/README.md`). Lab 3 construiește brokerul din `Laborator1`, deci se rulează din repository-ul întreg.

- Lab 4 rulează în AWS: un cont AWS (Free plan e suficient), **AWS CLI v2**, **Terraform** ≥ 1.6, **Go** 1.24+ și **ssh** (inclus în Windows 10+); serverul MCP mai cere **uv** și Claude Desktop. Pașii: `Laborator4/README.md` și `Laborator4/docs/runbook.md`. CI/CD-ul e în `.github/workflows/lab4.yml`.

Lucrăm pe Windows și pe macOS. Fiecare laborator are scripturile demo atât în bash (`.sh`: macOS, Linux, WSL, Git Bash), cât și în PowerShell (`.ps1`) unde e indicat în README-ul lui.

## Pornire rapidă

Din folderul laboratorului:

| | Pornire | Teste | Demo |
|---|---|---|---|
| Lab 1 | `docker compose up --build` | `go test -race ./...` | `./scripts/demo.sh` |
| Lab 2 | `cp .env.example .env` (PowerShell: `Copy-Item .env.example .env`), apoi `docker compose up --build -d` | `docker compose run --rm tests` | `scripts/demo.ps1` (Windows), `./scripts/demo.sh` |
| Lab 3 | `docker compose up --build -d` | `docker compose run --rm tests` | verificare rapidă: `scripts\smoke.ps1` (Windows) / `./scripts/smoke.sh`; scenarii de eșec: `demo.ps1` / `demo.sh`; măsurători: `bench.ps1` / `bench.sh` |
| Lab 4 | `cd infra/terraform && terraform apply`, apoi `scripts\deploy.ps1` / `./scripts/deploy.sh` | `go test -race ./...` (și automat în GitHub Actions) | `smoke-cloud.ps1` / `smoke-cloud.sh <url>`; mașină virtuală oprită: `demo-cloud.ps1` / `demo-cloud.sh`; oprire: `terraform destroy` |

Pe Windows, scripturile PowerShell se rulează cu `powershell -ExecutionPolicy Bypass -File scripts\<nume>.ps1`, iar pentru cereri manuale se folosește `curl.exe` (în PowerShell, `curl` e un alt program).

Oprire: `docker compose down -v` (șterge și datele).

## Ce livrează fiecare laborator

| Livrabil | Unde (în fiecare folder) |
|---|---|
| contracte (mesaje, API, erori, versionare) | `contracts/` |
| teste automate | `tests/` |
| diagrame | `docs/diagrams/` |
| deciziile, cu alternativele comparate (ADR) | `docs/adr/` |
| dovezile scenariilor de eșec (loguri corelate) | `docs/correlated-log.txt` (Lab 1); `docs/evidence/`, `docs/failure-scenarios.md` (Lab 2, 3) |
| garanții și limite | `docs/delivery-guarantees.md` (Lab 1, 2), `docs/guarantees-and-limits.md` (Lab 3) |
| instrucțiuni de rulare și diagnoză | README-ul laboratorului, `docs/runbook/` |
