# Diagrame

## Rețeaua și instanțele (ce creează Terraform)

```mermaid
flowchart TB
    NET((internet))
    subgraph VPC["VPC pad-lab4 10.40.0.0/16 (eu-north-1)"]
        IGW[internet gateway]
        subgraph SUB["subnet public 10.40.0.0/24"]
            EICE["EC2 Instance Connect Endpoint<br/>(security group eice)"]
            subgraph SGE["security group edge: 443 din internet, 22 doar din endpoint"]
                E["edge 10.40.0.10<br/>proxy :443 HTTPS + token, Redis, broker,<br/>ingest, 3 surse"]
            end
            subgraph SGD["security group dw: 8000-9002 din edge, 22 din endpoint"]
                A["dw-a 10.40.0.11<br/>dw-1 :8000, dw-2 :8001"]
                B["dw-b 10.40.0.12<br/>dw-3 :8000"]
            end
            subgraph SGB["security group db: 9042 din dw, 22 din endpoint"]
                C["db 10.40.0.13<br/>Cassandra :9042"]
            end
        end
    end
    NET <-->|HTTPS :443| IGW <--> E
    E -->|HTTP| A & B
    A & B -->|CQL| C
    API[API-ul AWS<br/>OpenTunnel, IAM] -.-> EICE
    EICE -.->|SSH :22| E & A & B & C
```

Fiecare instanță are și o adresă IPv4 publică, folosită doar pentru ieșire (pachete, imaginea Cassandra). Intrările sunt închise de security groups, cu excepția portului 443 de pe `edge` (HTTPS, fiecare cerere cu token). SSH-ul nu are port deschis spre internet: trece printr-un tunel al EC2 Instance Connect Endpoint, deschis prin API-ul AWS cu drept IAM (ADR 0105). Fără NAT gateway (~35 USD/lună).

## O cerere a unui client (ca în Lab 3, plus TLS și token)

```mermaid
sequenceDiagram
    participant C as client
    participant P as proxy (edge :443)
    participant R as Redis (edge)
    participant D as dw-1/2/3 (dw-a, dw-b)
    participant DB as Cassandra (db)
    C->>P: TLS, GET /employees/emp-j-001, Authorization: Bearer
    alt token lipsă sau greșit
        P-->>C: 401 unauthorized (nimic din cache, nicio replică)
    end
    P->>R: MGET intrare + contoare de generație
    alt HIT (contoare neschimbate)
        R-->>P: intrarea
        P-->>C: 200, X-Cache: HIT
    else MISS
        P->>D: GET (replica următoare, round robin, conexiune keep-alive)
        D->>DB: SELECT ... (QUORUM)
        DB-->>D: rândul
        D-->>P: 200
        P->>R: SET intrare (cu contoarele citite înainte)
        P-->>C: 200, X-Cache: MISS, X-Upstream: dw-n
    end
```

## Livrarea (CD, `scripts/deploy.sh`)

```mermaid
sequenceDiagram
    participant GH as GitHub Actions (main)
    participant STS as AWS STS + IAM
    participant EIC as EC2 Instance Connect (+ Endpoint)
    participant N as dw-a / dw-b / edge
    GH->>GH: CI verde: gofmt, vet, go test -race, Cassandra reală
    GH->>STS: token OIDC (repo CalinBrin/PAD, ref main)
    STS-->>GH: credențiale temporare, rol pad-lab4-github-deploy
    GH->>GH: build linux/arm64, versiunea = commit, SHA-256, cheie SSH nouă
    loop dw-a, apoi dw-b, apoi edge
        GH->>EIC: SendSSHPublicKey (nodul), valabil 60 s
        GH->>EIC: OpenTunnel spre nod:22 (fără port 22 deschis spre internet)
        GH->>N: scp release + SHA-256 (prin tunel)
        GH->>N: sudo pad-deploy <commit>
        N->>N: verifică SHA-256, despachetează, (dw-a) schema Cassandra
        loop fiecare serviciu al nodului
            N->>N: systemctl restart pad@serviciu
            N->>N: așteaptă GET /version = commit (max 90 s)
        end
        alt un serviciu nu pornește
            N->>N: înapoi la release-ul anterior
            N-->>GH: exit 1: deploy-ul se oprește aici
        end
    end
    GH->>N: (edge) citește token + CA prin tunel
    GH->>N: smoke test prin URL-ul public HTTPS (13 verificări)
```

## O mașină virtuală oprită (`docs/evidence/cloud-instance-down.log`)

```mermaid
sequenceDiagram
    participant C as client (0,5 s între cereri)
    participant P as proxy
    participant A as dw-1, dw-2 (dw-a)
    participant B as dw-3 (dw-b)
    Note over B: aws ec2 stop-instances dw-b (19:07:27)
    C->>P: GET
    P->>B: conexiune închisă / timeout
    P->>A: reîncercare pe dw-1 (X-Attempts: 2)
    A-->>P: 200
    P-->>C: 200
    Note over P: health check: dw-3 eșuează de 2 ori, iese din rotație
    C->>P: GET (87 de cereri cât dw-b e oprit)
    P->>A: doar dw-1 și dw-2
    Note over B: aws ec2 start-instances (19:08:29), systemd pornește dw-3
    Note over P: health check: dw-3 răspunde de 2 ori, revine în rotație (19:08:46)
    P->>B: GET
```
