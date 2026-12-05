# ADR 0105: Intrările în sistem: HTTPS cu token pe API, SSH doar prin EC2 Instance Connect Endpoint

Status: acceptat (lab4-v1.1). Înlocuiește partea despre portul 22 din ADR 0103.

## Context

Evaluarea lab4-v1.0 a semnalat:

1. **API-ul public nu avea autentificare și rula doar peste HTTP.** Oricine cunoștea adresa putea citi și modifica angajații, iar traficul (inclusiv salariile) circula necriptat.
2. **Planul Terraform `infra/terraform/tfplan` era în Git.** Un plan salvat conține toată configurația și starea resurselor și poate conține valori sensibile.
3. **SSH era deschis din orice adresă pe `edge`** (`ssh_cidrs = 0.0.0.0/0`), pentru că runner-ele GitHub nu au adrese fixe.

Constrângerile rămân cele din ADR 0101–0103:
- AWS Free plan: fără Load Balancer, ACM, API Gateway, Systems Manager, Secrets Manager;
- niciun domeniu propriu, iar adresa publică a lui `edge` se schimbă la fiecare pornire (`power.sh`);
- niciun secret în GitHub.

## Decizie

### 1. API: doar HTTPS, fiecare cerere cu token

- **Proxy-ul ascultă public doar pe 443 (TLS 1.2+).** Portul 80 nu mai e deschis în security group. HTTP simplu rămâne doar pe `127.0.0.1:80`, pentru serviciile de pe aceeași mașină (ingest, nodurile sursă).
- **Fiecare cerere are nevoie de `Authorization: Bearer <token>`**, inclusiv citirile și inclusiv cele de pe `127.0.0.1`.
  - Altfel, proxy-ul răspunde `401` (`code: unauthorized`, `WWW-Authenticate: Bearer`), înainte de cache și de replici. O scriere fără token nu ajunge nicăieri.
  - Comparația e în timp constant, pe rezumatele SHA-256 (`src/proxy/proxy/auth.go`).
  - `PROXY_REQUIRE_TOKEN=true` în AWS: fără token configurat, proxy-ul refuză să pornească, deci o greșeală de configurare nu poate expune API-ul.
- **Secretele se generează pe `edge`**, de `pad-secrets` (`infra/terraform/files/pad-secrets.sh`), la fiecare pornire:
  - **tokenul** (32 de octeți aleatori) în `/etc/pad/security.env` (root:pad, 0640), creat o singură dată;
  - **o autoritate de certificare privată** (ECDSA P-256), creată o singură dată;
  - **certificatul serverului**, emis din nou la fiecare pornire pentru numele și adresa publică de atunci (din metadatele instanței, IMDSv2), valabil 90 de zile.

  Tokenul și cheile nu trec prin Terraform, prin starea lui sau prin Git.
- **Clienții** primesc certificatul CA și tokenul prin SSH (`scripts/creds.sh` → `.pad/`, ignorat de Git), deci doar o identitate AWS cu drepturi le poate obține.
  - Cine folosește `.pad/`: scripturile (smoke, demo, power), clientul Go (`PROXY_TOKEN`, `PROXY_CA_FILE`) și serverul MCP (`API_TOKEN`, `GATEWAY_CA`).
  - CD-ul le citește la fel, prin rolul OIDC. În GitHub nu există niciun secret.

### 2. `tfplan` scos din Git

`git rm --cached`, iar `*.tfplan` / `tfplan` au intrat în `.gitignore`.

Fișierul publicat în lab4-v1.0 conținea configurația și starea de atunci: ID-uri de resurse, contul AWS. Nu conținea parole, chei sau tokenuri (verificat), deci istoricul Git nu a fost rescris.

### 3. SSH: niciun port deschis spre internet

- **EC2 Instance Connect Endpoint** (`aws_ec2_instance_connect_endpoint`, gratuit, disponibil pe Free plan) deschide un tunel prin API-ul AWS până la portul 22 al unei instanțe.
- Security group-urile acceptă portul 22 **doar de la endpoint**, pe toate cele 4 mașini. Nu mai există jump host.
- Pentru un tunel trebuie îndeplinite trei condiții:
  - **IAM:** `ec2-instance-connect:OpenTunnel` pe endpointul proiectului, doar spre portul 22 (rolul CD-ului are exact acest drept);
  - **o cheie SSH valabilă 60 s**, ca până acum;
  - **utilizatorul `ec2-user`.**
- Comanda: `ssh -o ProxyCommand='aws ec2-instance-connect open-tunnel --instance-id %h' ec2-user@<instance-id>` (`scripts/ssh-lib.sh`).

## Alternative comparate

**Pentru HTTPS:**

| Criteriu | **CA privată pe edge (ales)** | Let's Encrypt | ACM + Application Load Balancer | Certificat autosemnat |
|---|---|---|---|---|
| Disponibil pe Free plan | da | da | **nu** (ELB) | da |
| Cere domeniu propriu | nu | da (nu emite pentru `*.compute.amazonaws.com`); certificatele pe IP sunt de 6 zile și cer IP fix (Elastic IP, cost și când e oprit) | da | nu |
| Adresa se schimbă la pornire | certificat nou la fiecare boot | trebuie IP/domeniu fix | DNS fix al ALB | certificat nou, clienții trebuie să-l re-accepte |
| Clientul verifică serverul | da, cu `ca.crt` (stabil) | da, fără nimic în plus | da | doar cu `-k` (fără verificare) |
| Cost | 0 | 0 (+ domeniu) | ~18 $/lună | 0 |

**Pentru autentificare:**

| Criteriu | **Token bearer verificat de proxy (ales)** | OAuth2 / JWT (Cognito) | mTLS (certificat client) | API Gateway cu cheie API |
|---|---|---|---|---|
| Disponibil pe Free plan | da | **nu** | da | **nu** |
| Complexitate pentru clienți (curl, surse, MCP) | un antet | flux OAuth | certificat per client | un antet |
| Revocare | token nou (`pad-secrets`), clienții rulează `creds.sh` | da, per utilizator | CA / listă de revocare | da |
| Granularitate | un singur token pentru toți clienții | per utilizator, cu roluri | per client | per cheie |

**Pentru SSH:**

| Criteriu | **EC2 Instance Connect Endpoint (ales)** | `ssh_cidrs` restrâns | Systems Manager Session Manager |
|---|---|---|---|
| Disponibil pe Free plan | da | da | **nu** |
| Port 22 spre internet | **închis** | deschis pentru câteva adrese | închis |
| Merge din GitHub Actions | da (IAM) | nu: runner-ele au adrese variabile (1000+ intervale publicate) | da |
| Control | IAM + cheie de 60 s | adresa IP + cheie de 60 s | IAM |

## Consecințe

- `curl` simplu nu mai merge. Fiecare client are nevoie de `ca.crt` și de token:
  ```bash
  curl --cacert .pad/ca.crt -H "Authorization: Bearer $(cat .pad/token)" https://<edge>/employees/emp-j-001
  ```
  În browser, adresa dă `401`.
- **Un singur token pentru toți clienții.** Nu există utilizatori sau roluri (citire separat de scriere). E suficient pentru laborator; un sistem real ar folosi un furnizor de identitate.
- Cine primește `ca.crt` poate verifica serverul, dar nu se poate da drept el: cheia CA rămâne pe `edge` (0600, root).
- Dacă `edge` e recreat (`terraform apply -replace`), se generează un CA și un token noi. Clienții rulează din nou `creds.sh`, iar MCP-ul rulează `register.sh`.
- Certificatul serverului e valabil 90 de zile și se reemite la fiecare pornire. O mașină care rulează continuu peste 90 de zile ar avea nevoie de `systemctl restart pad-secrets pad@proxy`.
- Trecerea de la lab4-v1.0 a cerut recrearea lui `edge` (`terraform apply -replace='aws_instance.node["edge"]'`). Configurația proxy-ului vine din cloud-init, la prima pornire. `dw-a`, `dw-b` și `db` au rămas neschimbate, cu datele lor.
- Testul de fum are 13 verificări, cu 3 noi:
  - fără token → `401`;
  - o scriere cu token greșit → `401`;
  - portul 80 nu răspunde din internet.

  Testele unitare noi: `tests/unit/security_test.go`.
