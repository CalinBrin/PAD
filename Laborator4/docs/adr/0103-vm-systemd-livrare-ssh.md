# ADR 0103: Servicii ca binare sub systemd, livrate prin SSH cu chei de 60 de secunde

Status: acceptat (lab4-v1.0). Modificat de ADR 0105 (lab4-v1.1): proxy-ul public e pe 443 (HTTPS, token), iar SSH-ul trece doar prin EC2 Instance Connect Endpoint, fără port 22 deschis spre internet.

## Context

Opțiunea 2 din enunț cere: instanțe virtuale, aplicațiile copiate pe ele, pornite, reverse proxy. Pe Free plan nu avem S3 (depozit pentru build-uri), nici Systems Manager Run Command pentru comenzi la distanță fără SSH. Echipa nu are drept de admin pe repository, deci nu poate adăuga secrete în GitHub, de exemplu o cheie SSH privată.

## Decizie

### Cum rulează serviciile

- **Binare Go statice pentru linux/arm64** (instanțe Graviton t4g), câte o **unitate systemd** pe serviciu: `pad@proxy`, `pad@dw-1`, `pad@source-json`, ... (`infra/terraform/files/pad@.service`).
- Mediul fiecărui serviciu e în `/etc/pad/<serviciu>.env`, generat de Terraform (adresele replicilor, Cassandra, Redis). Codul nu știe că rulează în AWS.
- **Utilizator fără privilegii** (`pad`), `ProtectSystem=strict`, `NoNewPrivileges`. Proxy-ul ascultă pe porturile 443 și 80 cu `CAP_NET_BIND_SERVICE`, nu ca root.
- `Restart=always`: un proces căzut e repornit în 2 s, iar după repornirea mașinii serviciile pornesc singure (demonstrat cu dw-b oprit și pornit).

### Reverse proxy

**Proxy-ul smart din Lab 3 e reverse proxy-ul public** (portul 443 din lab4-v1.1, înainte 80), fără nginx în față; TLS-ul îl termină tot el. Proxy-ul identifică clienții după IP-ul conexiunii (limita de conexiuni per client, registrul din Redis). Cu nginx în față, toți clienții ar apărea ca `127.0.0.1` și limita de 100 de conexiuni per client s-ar aplica întregului trafic.

### Livrarea (`scripts/deploy.sh`, același script în CD)

1. Build `linux/arm64` cu versiunea înscrisă (`-X logx.Version=<commit>`), arhivă + SHA-256. Arhiva conține și unitatea systemd și `pad-deploy`, deci schimbările lor ajung pe mașini cu deploy-ul, fără recrearea instanțelor.
2. O **cheie SSH nouă la fiecare rulare**. **EC2 Instance Connect** pune partea ei publică pe instanță pentru **60 de secunde**, înaintea fiecărei conexiuni. Nu există cheie permanentă nicăieri.
3. lab4-v1.0: doar `edge` accepta SSH din internet, iar celelalte erau atinse prin el (jump host). **lab4-v1.1 (ADR 0105):** niciun port 22 spre internet; fiecare instanță e atinsă printr-un tunel al EC2 Instance Connect Endpoint (`aws ec2-instance-connect open-tunnel`, `scripts/ssh-lib.sh`).
4. Pe fiecare nod, `sudo pad-deploy <commit>` verifică SHA-256, despachetează și repornește serviciile **unul câte unul**. Trece la următorul doar după ce serviciul repornit răspunde la `GET /version` cu noul commit. Dacă un serviciu nu pornește în 90 s, revine la release-ul anterior și oprește deploy-ul.
5. Ordinea nodurilor: `dw-a` → `dw-b` → `edge`. Smoke test pe URL-ul public la final.

## Alternative comparate

| Criteriu | **Binare + systemd (ales)** | Docker Compose pe fiecare VM | ECS / Fargate (containere gestionate) |
|---|---|---|---|
| Disponibil pe Free plan | da | da | **nu** |
| Memorie pe t4g.micro (1 GB) | ~20 MB / serviciu | + daemon Docker (~100 MB) | - |
| Corespunde opțiunii 2 („copiați aplicațiile, porniți-le”) | direct | da | e altă sarcină (+1 containere) |
| Rollback | symlink `/opt/pad/current` | tag de imagine | revizia task-ului |
| Registru de imagini | nu trebuie | da (ECR nu e pe Free plan, Docker Hub e public) | ECR |

| Criteriu | **SSH + Instance Connect (ales)** | SSH cu cheie permanentă | S3 + SSM Run Command |
|---|---|---|---|
| Disponibil pe Free plan | da | da | **nu** |
| Secret în GitHub | **niciunul** (OIDC) | cheia privată (nu avem drept să o adăugăm) | niciunul |
| Cheie compromisă | valabilă 60 s | valabilă până e schimbată | - |
| Port 22 deschis | doar pe `edge` (v1.0); niciunul, prin Instance Connect Endpoint (v1.1) | pe toate sau prin bastion | niciunul |

## Consecințe

- lab4-v1.0: portul 22 al `edge` era deschis spre internet (runner-ele GitHub nu au adrese fixe). Semnalat la evaluare; închis în lab4-v1.1 (ADR 0105).
- **Fără agent de configurare** (Ansible, Chef). Configurația mașinii o face cloud-init la prima pornire, iar restul (binare, unitate, script) vine cu fiecare release.
- Un deploy durează ~1 minut (build + 3 noduri), dintre care cele mai multe secunde sunt așteptarea serviciilor.
