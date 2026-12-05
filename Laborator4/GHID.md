# Ghid Lab 4: pornire, oprire, testare și ce am construit

Toate comenzile se rulează din folderul `Laborator4`:

```bash
cd ~/Documents/UTM/ANUL_IV/PAD/PAD-main/Laborator4
```

Pe Windows, varianta fiecărui script e `powershell -ExecutionPolicy Bypass -File scripts\<nume>.ps1 ...`.

**Docker nu e necesar** pentru varianta din cloud. Ai nevoie de `aws` (AWS CLI v2, configurat cu `aws configure`) și `ssh` pentru pornire, oprire și pentru token. Pentru deploy și recreare mai trebuie `terraform` și `go`, toate instalate deja pe Mac.

---

## 1. Pornire și oprire (ON / OFF)

| Vreau să... | Comandă | Durează |
|---|---|---|
| **opresc tot** (pauză) | `./scripts/power.sh off` | ~30 s |
| **pornesc tot** | `./scripts/power.sh on` | ~2–3 min (uneori mai mult, vezi mai jos) |
| **văd dacă e pornit** și la ce adresă | `./scripts/power.sh status` | câteva secunde |

**`off`** oprește cele 4 mașini virtuale. Discurile rămân, deci datele și aplicația instalată se păstrează.

**`on`** le pornește la loc, aduce tokenul și certificatul CA în `.pad/` (`scripts/creds.sh`), așteaptă până aplicația răspunde și afișează adresa:

```
ON: https://ec2-51-20-105-82.eu-north-1.compute.amazonaws.com/employees/emp-j-001
```

**Adresa se schimbă la fiecare pornire.** Ia-o mereu din `power.sh on` sau `power.sh status`.

**Dacă vezi `AWS has no free capacity now for: ...`**: AWS nu are în acel moment mașini libere de tipul nostru în zonă. Scriptul reîncearcă singur la 15 secunde, până la 10 minute; la testul nostru a durat ~4 minute. Dacă tot nu merge, reîncearcă mai târziu.

### Cât costă

| Stare | Cost aproximativ (din cele 100 $ credite, nu de pe card) |
|---|---|
| pornit | ~1 $ / zi |
| oprit (`power.sh off`) | ~0,10 $ / zi (doar discurile) |
| șters complet (`terraform destroy`) | 0 |

Pe Free plan AWS nu poate lua bani de pe card. Creditele rămase se văd în consolă: meniul cu numele tău (sus-dreapta) → Credits remaining.

### Ștergere completă (după ce laboratorul e notat)

```bash
cd infra/terraform
terraform destroy        # scrii "yes"; șterge cele 29 de resurse
```

Apoi, ca push-urile pe GitHub să nu mai încerce deploy-ul, șterge marcajul din repo:

```bash
git rm Laborator4/infra/deploy-enabled    # în clona repository-ului, apoi commit + push
```

**Recrearea** de la zero, identic (~5 min):

```bash
cd infra/terraform && terraform apply      # "yes"
cd ../.. && ./scripts/deploy.sh
```

**Nu șterge folderul `infra/terraform/`** de pe laptop. Fișierul `terraform.tfstate` din el ține evidența a ce s-a creat în AWS. Fără el, `terraform destroy` nu mai știe ce să șteargă și ar trebui șters manual din consolă.

---

## 2. Cum testezi aplicația

Ia adresa cu `./scripts/power.sh status`. Mai jos `$URL` e adresa respectivă, de exemplu `https://ec2-51-20-105-82.eu-north-1.compute.amazonaws.com`.

**Din lab4-v1.1 API-ul e protejat** (ADR 0105):
- merge **doar prin HTTPS**; portul 80 e închis;
- **fiecare cerere** trebuie să trimită tokenul: `Authorization: Bearer <token>`. Fără el, răspunsul e `401`.

Tokenul și certificatul autorității private (CA) stau în `.pad/`. Le aduce `power.sh on` sau, separat, `./scripts/creds.sh`. Nu le pune pe GitHub: `.pad/` e ignorat de Git.

### În browser

Browserul nu trimite tokenul, deci adresa îți dă `401 unauthorized`. Așa arăți că API-ul nu mai e deschis oricui. Browserul va avertiza și despre certificat, pentru că nu cunoaște CA-ul privat.

### În terminal

```bash
URL=https://ec2-....eu-north-1.compute.amazonaws.com     # adresa ta
alias api='curl --cacert .pad/ca.crt -H "Authorization: Bearer $(cat .pad/token)"'

# fără token: 401
curl --cacert .pad/ca.crt -i $URL/employees/emp-j-001 | head -1

# load balancing: rulează de câteva ori; X-Upstream se schimbă (dw-1, dw-2, dw-3)
api -si -H 'Cache-Control: no-cache' $URL/employees/emp-j-001 | grep X-Upstream

# cache-ul Redis: de două ori la rând, FĂRĂ antetul de mai sus -> MISS, apoi HIT
api -si $URL/employees/emp-j-001 | grep -E 'X-Cache|Age'
api -si $URL/employees/emp-j-001 | grep -E 'X-Cache|Age'

# XML în loc de JSON
api -H 'Accept: application/xml' $URL/employees/emp-j-001

# o modificare (scrisă în Cassandra), apoi citită înapoi
api -X POST -H 'Content-Type: application/json' --data '{"salary":12345}' $URL/employees/emp-j-001
api $URL/employees/emp-j-001
```

`Cache-Control: no-cache` ocolește cache-ul intenționat, deci cu el vei vedea mereu `MISS`. Fără el, a doua cerere vine din Redis (`HIT`).

### Testul automat (13 verificări, ~20 s)

```bash
./scripts/smoke-cloud.sh $URL
```

Trebuie să se termine cu `All 13 checks passed.` Trei verificări sunt de securitate:
- fără token → 401;
- o scriere cu token greșit → 401;
- portul 80 nu răspunde.

### Demonstrația pentru prezentare (~2 min)

```bash
./scripts/demo-cloud.sh
```

Oprește o mașină întreagă (`dw-b`, cu replica `dw-3`) în timp ce trimite cereri continuu, apoi o pornește la loc. Rezultatul așteptat: **toate cererile primesc 200**, iar `dw-3` revine singur. Logul se scrie în `docs/evidence/cloud-instance-down.log`. Poți urmări în consola AWS (EC2 → Instances) cum `pad-lab4-dw-b` trece prin `stopping` → `stopped` → `running`.

---

## 3. Ce am construit

### Pe scurt

Sistemul din **Lab 3** rulează acum **în cloud, pe Amazon Web Services (AWS)**, pe 4 mașini virtuale. Infrastructura e descrisă în cod (**Terraform**). La fiecare modificare pe GitHub, testele rulează automat, iar dacă trec, noua versiune se instalează singură în AWS (**CI/CD**).

| Cerința din enunț | Puncte | Ce am făcut |
|---|---|---|
| Opțiunea 2: proiectul pe mașini virtuale în cloud, reverse proxy, diagramă | 8 | 4 mașini EC2; proxy-ul din Lab 3 e reverse proxy-ul public; diagramele în `README.md` și `docs/diagrams.md` |
| CI/CD | +1 | GitHub Actions: teste la fiecare push, deploy automat pe `main` |
| Infrastructure as Code | +1 | Terraform: o comandă creează tot, una șterge tot |
| **Total** | **10** | |

Containerele (ECS) și serviciile gestionate (baze de date AWS) nu sunt disponibile pe AWS Free plan, deci nu le-am putut face. Explicația e în `docs/adr/0102`.

### Cele 4 mașini

```
                        internet
                           │  HTTPS :443 + token
                ┌──────────▼──────────┐
                │ edge                │  proxy-ul (punctul de intrare), Redis (cache),
                │ 10.40.0.10          │  brokerul din Lab 1, ingest, 3 surse de date
                └───┬─────────────┬───┘
         ┌──────────▼───┐   ┌─────▼────────┐
         │ dw-a          │   │ dw-b          │  replicile data warehouse
         │ dw-1, dw-2    │   │ dw-3          │  (2 mașini: cade una, merge cealaltă)
         └──────┬────────┘   └──────┬────────┘
                └────────┬──────────┘
                  ┌──────▼──────┐
                  │ db          │  Cassandra (baza de date)
                  │ 10.40.0.13  │
                  └─────────────┘
```

- **edge** (t4g.micro): singura accesibilă din internet, doar pe portul 443 (HTTPS, cu token). Aici rulează proxy-ul smart din Lab 3 (cache, load balancing, health check, circuit breaker), Redis pentru cache, brokerul de mesaje din Lab 1, serviciul `ingest` și cele 3 surse care trimit angajații.
- **dw-a** și **dw-b** (t4g.micro): cele 3 replici ale data warehouse-ului, pe două mașini diferite, ca sistemul să meargă și dacă una cade (demonstrat).
- **db** (t4g.small, 2 GB): Cassandra, baza de date comună.

Toate tipurile sunt gratuite (free tier). Mașinile dw și db nu se pot accesa din internet: totul trece prin edge.

### Ce face Terraform (`infra/terraform/`)

`terraform apply` creează **29 de resurse**:
- rețeaua privată (VPC);
- firewall-ul (security groups): din internet e deschis doar portul 443 pe edge;
- **EC2 Instance Connect Endpoint**, singura cale SSH, fără port 22 deschis spre internet;
- cele 4 mașini;
- rolul prin care GitHub are voie să facă deploy.

Fiecare mașină se configurează singură la prima pornire (cloud-init): utilizatorul serviciilor, configurația fiecărui serviciu, Redis pe edge, Docker + Cassandra pe db. `terraform destroy` le șterge pe toate.

### Ce face CI/CD (`.github/workflows/lab4.yml` din rădăcina repo-ului)

La fiecare push care modifică `Laborator4/` (sau `Laborator1/`):

1. **build and test:** formatare, `go vet`, compilare, toate testele (unit, contract, integrare, eșecuri), validarea Terraform.
2. **integration tests on a real Cassandra:** testele pe o bază Cassandra adevărată.
3. **deploy to AWS:** doar pe `main` și doar dacă 1 și 2 au trecut.
   - GitHub primește de la AWS acces temporar (OIDC), fără parole salvate în GitHub.
   - Compilează aplicația pentru serverele ARM.
   - O copiază prin SSH, cu o cheie valabilă 60 de secunde, printr-un tunel al endpointului (portul 22 nu e deschis spre internet).
   - O instalează mașină cu mașină: dw-a, dw-b, edge.
   - La final rulează testul automat pe adresa publică.

Instalarea e **fără întrerupere**: serviciile se repornesc pe rând, iar proxy-ul servește între timp din celelalte replici. Dacă ceva nu pornește, mașina revine automat la versiunea anterioară.

**Când sistemul e oprit (`power.sh off`), un push pe GitHub va eșua la pasul de deploy**, pentru că nu are unde instala. Testele (pașii 1–2) trec oricum. Pornește-l înainte de push dacă vrei deploy-ul.

### Ce s-a schimbat față de Lab 3

Codul e același: același proxy, aceleași replici, aceleași garanții. Diferențele:

- rulează pe mașini virtuale AWS, nu în containere Docker pe laptop;
- Cassandra are 1 nod, nu 3, pentru că 3 noduri nu încap pe mașinile gratuite (`docs/adr/0102`);
- s-a adăugat `GET /version` (ce versiune rulează fiecare serviciu) și suportul pentru serviciile AWS gestionate (Keyspaces, ElastiCache), gata de folosit pe un cont plătit;
- **lab4-v1.1 (după evaluare):** API-ul public e doar HTTPS și cere un token la fiecare cerere, iar SSH-ul nu mai e deschis spre internet (`docs/adr/0105`).

### Unde găsești restul

| Ce | Unde |
|---|---|
| descrierea completă, diagrama | `README.md` |
| deciziile și alternativele comparate | `docs/adr/0101`–`0104` |
| diagramele (rețea, cerere, deploy, cădere) | `docs/diagrams.md` |
| comenzi de diagnoză, probleme întâlnite, costuri | `docs/runbook.md` |
| dovezile (teste, cădere, CI/CD) | `docs/evidence/` |
| GitHub: codul, tag-ul `lab4-v1.0` | https://github.com/CalinBrin/PAD/tree/main/Laborator4 |
| GitHub: rulările CI/CD | https://github.com/CalinBrin/PAD/actions |
