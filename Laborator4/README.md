# PAD Lab 4: aplicația în nori (AWS)

Sistemul din **Lab 3** (proxy smart + 3 replici data warehouse + Cassandra + Redis + brokerul din Lab 1) mutat pe **mașini virtuale Amazon EC2**, cu infrastructura descrisă ca cod (**Terraform**) și livrat automat de **GitHub Actions** (CI/CD) la fiecare push pe `main`.

## Ce cere enunțul și ce am făcut

| Sarcina (enunț „Proiectul Nr. 3”) | Punctaj | Ce am făcut |
|---|---|---|
| **Opțiunea 2:** migrarea proiectului în Cloud: instanțe virtuale, aplicațiile copiate și pornite, reverse proxy, diagramă | 8 | 4 instanțe EC2 în `eu-north-1`; serviciile rulează ca unități systemd; proxy-ul smart din Lab 3 e reverse proxy-ul public (HTTPS pe 443, cu token); diagramele mai jos |
| **CI/CD** | +1 | `.github/workflows/lab4.yml` (în rădăcina repo-ului): build + toate testele (inclusiv pe Cassandra reală) la fiecare push/PR; pe `main`, doar dacă au trecut, deploy pe EC2 + smoke test. Fără secrete în GitHub (OIDC) |
| **IaC** (automatizarea provizionării) | +1 | `infra/terraform/`: rețea, firewall, 4 instanțe configurate complet la prima pornire (cloud-init), rolul pentru GitHub. `terraform apply` ridică totul, `terraform destroy` șterge totul |
| Înlocuirea VM-urilor cu containere (ECS) | +1 | nu: ECS nu e disponibil pe AWS Free plan (ADR 0102) |
| Servicii gestionate în locul SGBD/cache/broker | +1 | nu: Keyspaces, ElastiCache, DynamoDB, RDS, SQS nu sunt disponibile pe Free plan (verificat, ADR 0102). Codul are deja suportul pentru Keyspaces și ElastiCache (`DW_STORE=keyspaces`, `REDIS_TLS`), testat |
| **Bonus: server MCP** | +1 | `mcp-server/`: Claude Desktop folosește aplicația prin 5 instrumente (listare, detalii, căutare, adăugare, modificare), doar prin gateway (proxy). Detalii: `mcp-server/README.md` |

Precondiția „Executați proiectul Nr. 2” = Lab 3 din acest repository (`../Laborator3`, tag `lab3-v1.1`).

## Arhitectura în AWS

```mermaid
flowchart LR
    C[clienți: curl, client CLI, loadgen, MCP] -->|HTTPS :443<br/>Authorization: Bearer| P
    GH[GitHub Actions<br/>job deploy] -.->|tunel SSH prin API, cheie de 60 s<br/>EC2 Instance Connect Endpoint| EICE

    subgraph AWS["AWS eu-north-1, VPC 10.40.0.0/16, subnet public 10.40.0.0/24"]
        EICE[EC2 Instance Connect Endpoint<br/>singura cale SSH] -.->|:22| EDGE & DWA & DWB & DB
        subgraph EDGE["edge 10.40.0.10 (t4g.micro)"]
            P[proxy smart :443 TLS + token<br/>cache, LB, health check,<br/>breaker, registru]
            R[(Redis / Valkey<br/>127.0.0.1:6379)]
            B[(broker Lab 1<br/>127.0.0.1:7000)]
            I[ingest]
            S[source-json<br/>source-xml<br/>source-broker]
        end
        subgraph DWA["dw-a 10.40.0.11 (t4g.micro)"]
            D1[dw-1 :8000]
            D2[dw-2 :8001]
        end
        subgraph DWB["dw-b 10.40.0.12 (t4g.micro)"]
            D3[dw-3 :8000]
        end
        subgraph DB["db 10.40.0.13 (t4g.small)"]
            CS[(Cassandra 5<br/>:9042)]
        end
    end

    P <--> R
    P -->|round robin, keep-alive| D1 & D2 & D3
    S -->|PUT, pull| P
    S -->|publish| B --> I -->|PUT| P
    D1 & D2 & D3 -->|CQL| CS
```

| Instanța | Tip | Ce rulează | Accesibilă din |
|---|---|---|---|
| `edge` | t4g.micro (1 GB) | proxy (`:443` public, HTTPS + token), Redis local, broker Lab 1, ingest, cele 3 noduri sursă | internet: **doar 443**; SSH doar prin Instance Connect Endpoint |
| `dw-a` | t4g.micro | `dw-1` (:8000), `dw-2` (:8001) | doar `edge` (security group); SSH prin endpoint |
| `dw-b` | t4g.micro | `dw-3` (:8000) | doar `edge`; SSH prin endpoint |
| `db` | t4g.small (2 GB + 2 GB swap) | Cassandra 5, un nod, container Docker sub systemd | doar `dw-a`, `dw-b` (CQL); SSH prin endpoint |

Enunțul permite între 2 și M instanțe (M = numărul instanțelor serviciilor; la noi ~12). Am ales 4: replicile DW stau pe **două** mașini diferite, ca sistemul să supraviețuiască opririi unei mașini întregi (demonstrat, `docs/evidence/cloud-instance-down.log`), iar Cassandra are mașina ei, cu memorie mai multă. Toate tipurile sunt eligibile free tier.

**Securitatea intrărilor (lab4-v1.1, ADR 0105).**
- **API-ul:** doar HTTPS, iar fiecare cerere are nevoie de `Authorization: Bearer <token>`; altfel răspunsul e `401`. Tokenul, o autoritate de certificare privată și certificatul serverului sunt generate pe `edge` (`pad-secrets`); certificatul se reemite la fiecare pornire, pentru noua adresă.
- **SSH:** niciun port 22 deschis spre internet. Accesul trece printr-un EC2 Instance Connect Endpoint (tunel prin API-ul AWS, drept IAM `OpenTunnel` + cheie de 60 s).
- **Clienții:** `scripts/creds.sh` aduce `ca.crt` și tokenul în `.pad/` (ignorat de Git).

**Față de Lab 3** codul e același (același proxy, aceleași replici, aceleași garanții); se schimbă doar unde și cum rulează. Diferențe: Cassandra are **un nod** (3 noduri nu încap pe instanțele gratuite; ADR 0102), iar serviciile sunt binare Linux/arm64 sub systemd, nu containere (ADR 0103). Detalii și diagrama livrării: `docs/diagrams.md`.

## Structura

```
src/, tests/, contracts/   codul și testele din Lab 3 (modul pad-lab4), plus:
  src/datawarehouse/store/keyspaces.go   conexiunea la Amazon Keyspaces (pentru un cont care o permite)
  src/proxy/cache (WithTLS)              Redis prin TLS (ElastiCache)
  GET /version                           build-ul fiecărui proces (deploy-ul îl verifică)
  src/proxy/proxy/auth.go                tokenul bearer verificat de proxy; TLS în src/proxy/main.go
  tests/unit/cloud_test.go, security_test.go   testele pentru cele de mai sus
infra/terraform/           IaC: main, network, compute, iam, budget, outputs
  files/                   cloud-init, unitatea systemd pad@.service, pad-deploy, pad-cassandra.service,
                           pad-secrets (token, CA, certificat HTTPS pe edge)
scripts/                   build, deploy, smoke-cloud, demo-cloud, power, creds, ssh-lib (.sh și .ps1)
mcp-server/                bonus: server MCP (Python) pentru Claude Desktop
docs/                      adr/ (0101-0105), diagrams.md, runbook.md, evidence/
../.github/workflows/lab4.yml   CI/CD (GitHub îl citește doar din rădăcina repository-ului)
docker-compose*.yml        rularea locală, ca în Lab 3
```

Brokerul e construit din `../Laborator1`, deci scripturile se rulează din repository-ul întreg.

## Rulare

### În AWS (prima dată)

Necesită: un cont AWS (Free plan e suficient), **AWS CLI v2**, **Terraform** ≥ 1.6, **Go** ≥ 1.24, **ssh**. Pe Windows: `winget install Amazon.AWSCLI Hashicorp.Terraform GoLang.Go`; OpenSSH e inclus în Windows 10+.

```bash
aws configure                        # cheile unui utilizator IAM, regiunea eu-north-1
cd infra/terraform
terraform init
terraform apply                      # ~5 min: rețea, firewall, endpoint SSH, 4 instanțe, rol GitHub
cd ../..
./scripts/deploy.sh                  # build, copiere prin SSH, instalare nod cu nod, token + CA în .pad/, smoke test
```
```powershell
powershell -ExecutionPolicy Bypass -File scripts\deploy.ps1     # Windows
```

La final `deploy.sh` afișează URL-ul public (`https://...`); tokenul și CA-ul sunt în `.pad/`. Pași detaliați, verificări, depanare și costuri: `docs/runbook.md`.

### Verificări și demonstrații

```bash
./scripts/creds.sh                         # .pad/ca.crt și .pad/token (o dată, sau după recrearea lui edge)
./scripts/smoke-cloud.sh https://<edge>    # 13 verificări prin URL-ul public (~20 s)
./scripts/demo-cloud.sh                    # oprește instanța dw-b sub trafic, apoi o pornește (~2 min)
```

| Ce arată | Dovada |
|---|---|
| Sistemul din Lab 3 funcționează în cloud: round robin pe 3 replici, cache MISS/HIT, JSON/XML, scriere cu idempotență, sursa prin brokerul Lab 1; doar HTTPS cu token (fără token: 401; portul 80 închis) | `docs/evidence/cloud-smoke.log` (13/13) |
| O **mașină virtuală întreagă** oprită (`aws ec2 stop-instances dw-b`) sub trafic, prin HTTPS cu token: 102 cereri, **toate 200**; 2 reîncercate automat pe altă replică în momentul opririi; `dw-3` revine singur după pornire (lab4-v1.0: 146 de cereri, toate 200) | `docs/evidence/cloud-instance-down.log` |
| Deploy-ul automat la push pe `main` (CI verde → CD) | `docs/evidence/ci-cd-run.md` |
| Intrările protejate: din internet doar 443; 22 și 80 închise; certificat verificat cu CA-ul proiectului; fără token 401; regulile security group-urilor | `docs/evidence/security-v1.1.log` |

### Local (fără cloud)

Exact ca în Lab 3: `docker compose up --build -d` (detalii în `../Laborator3/README.md`).

### Pornire și oprire (costuri)

```bash
./scripts/power.sh off       # oprește cele 4 instanțe, păstrează discurile (~0,10 USD/zi)
./scripts/power.sh on        # le pornește, așteaptă aplicația, afișează noua adresă publică
./scripts/power.sh status
cd infra/terraform && terraform destroy     # șterge tot; costul devine 0
```

`power.ps1 on|off|status` pe Windows. Ghidul pas cu pas (pornire, oprire, testare, ce am construit): `GHID.md`.

Cât rulează: ~1 USD/zi din creditele Free plan (3 × t4g.micro + t4g.small + IPv4 publice + discuri). Pe Free plan contul nu poate fi taxat. Când infrastructura e ștearsă, șterge și `infra/deploy-enabled`, ca push-urile următoare să ruleze doar CI-ul (`docs/runbook.md`).

## CI/CD

```mermaid
flowchart LR
    PUSH[push / pull request] --> T[test: gofmt, vet, build,<br/>go test -race, terraform validate]
    PUSH --> CQ[cassandra: teste de integrare<br/>pe Cassandra 5 reală]
    T & CQ -->|ambele verzi, doar pe main| D[deploy]
    D --> OIDC[token OIDC GitHub → rol IAM<br/>pad-lab4-github-deploy]
    OIDC --> BUILD[build linux/arm64 + SHA-256]
    BUILD --> ROLL[dw-a → dw-b → edge<br/>pad-deploy pe fiecare]
    ROLL --> SMOKE[smoke test pe URL-ul public]
```

- **Fără secrete în GitHub.** Rolul IAM are încredere doar în `repo:CalinBrin/PAD:ref:refs/heads/main`. Poate doar:
  - să găsească instanțele proiectului;
  - să pună o cheie SSH publică valabilă **60 de secunde** pentru `ec2-user`;
  - să deschidă un tunel spre portul 22 prin endpointul proiectului (EC2 Instance Connect).

  Cheia e generată la fiecare rulare. Tokenul API și CA-ul sunt citite de pe `edge` prin același tunel, doar pentru smoke test.
- **Livrare fără întrerupere.** `pad-deploy` repornește serviciile unui nod **unul câte unul** și trece la următorul doar după ce cel repornit răspunde cu noua versiune (`GET /version`). Proxy-ul servește între timp din celelalte replici.
- **Rollback automat.** Dacă un serviciu nu pornește, nodul revine la versiunea anterioară, iar deploy-ul se oprește înainte de nodurile următoare.

Decizii, cu alternativele comparate: `docs/adr/0101` (AWS), `0102` (servicii gestionate pe Free plan), `0103` (VM-uri cu systemd, livrare prin SSH), `0104` (Terraform + CI/CD), `0105` (HTTPS cu token, SSH fără port deschis).
