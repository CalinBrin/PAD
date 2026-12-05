# Runbook (AWS)

## Contul și uneltele (o singură dată)

1. **Cont AWS** pe Free plan. Contul nou poate cere verificarea identității (act, extras bancar cu numele, adresa și ultimele cifre ale cardului) și a telefonului. Serviciile sunt inaccesibile până atunci.
2. **Un utilizator IAM pentru unelte:** IAM → Users → Create user (fără consolă) → Attach policies directly → `AdministratorAccess` → Security credentials → Create access key (CLI).
3. **Pe laptop:**
   - macOS: `brew install awscli hashicorp/tap/terraform go`
   - Windows: `winget install Amazon.AWSCLI Hashicorp.Terraform GoLang.Go`
   - apoi `aws configure`, cu regiunea **`eu-north-1`**
   - Verificare: `aws sts get-caller-identity` trebuie să se termine cu `user/<nume>`.

Pe Free plan e permisă doar regiunea proiectului (la noi `eu-north-1`). Dacă e alta, schimb-o în `infra/terraform/variables.tf` și în `AWS_REGION` din workflow și scripturi.

## Ridicarea sistemului

```bash
cd infra/terraform
terraform init
terraform plan        # ce se va crea: 29 de resurse
terraform apply       # ~5 min (endpointul SSH ~3,5 min)
terraform output      # url, edge_public_ip, instances, instance_connect_endpoint, github_deploy_role_arn
cd ../..
./scripts/deploy.sh   # sau scripts\deploy.ps1 pe Windows
```

- La prima pornire `db` instalează Docker și descarcă imaginea Cassandra (~2 min). `deploy.sh` așteaptă `cloud-init` pe toate instanțele. Migrarea schemei mai așteaptă Cassandra până la 5 min.
- Pentru CD: pune `github_deploy_role_arn` în `AWS_ROLE_ARN` din `.github/workflows/lab4.yml` (numele rolului e fix, deci se schimbă doar id-ul contului) și asigură-te că există `Laborator4/infra/deploy-enabled`.

## Verificări

| Ce vrei să știi | Comandă |
|---|---|
| Tokenul API și CA-ul (în `.pad/`) | `./scripts/creds.sh` |
| Totul, prin URL-ul public | `./scripts/smoke-cloud.sh https://<edge>` (adresa din `./scripts/power.sh status`; `terraform output url` e adresa de la creare și se schimbă după `power.sh`) |
| O cerere de mână | `curl --cacert .pad/ca.crt -H "Authorization: Bearer $(cat .pad/token)" https://<edge>/employees/emp-j-001` |
| Ce versiune rulează un serviciu | pe instanță: `curl -s localhost:8000/version` (dw), `curl -s localhost:8081/version` (proxy) |
| Starea serviciilor unui nod | pe instanță: `systemctl list-units 'pad@*'` |
| Logurile unui serviciu (JSON) | `journalctl -u pad@proxy -f`, `journalctl -u pad@dw-1 --since '10 min ago'` |
| O cerere anume (correlation ID) | pe `edge`: `journalctl -u 'pad@*' \| grep <id>`; pe `dw-a`/`dw-b` la fel |
| Statisticile proxy-ului | pe `edge`: `curl -s localhost:8081/proxy/stats` |
| Cassandra | pe `db`: `sudo docker exec cassandra nodetool status`, `journalctl -u pad-cassandra` |

**Un shell pe o instanță.** Nu există chei permanente și nici port 22 deschis spre internet. Totul trece prin EC2 Instance Connect Endpoint:

```bash
aws ec2-instance-connect ssh --instance-id <id> --connection-type eice    # id: terraform output instances
```

Comanda generează o cheie, o pune pe instanță pentru 60 s și deschide tunelul prin endpoint. Echivalentul manual e în `scripts/ssh-lib.sh`. Sesiunea deschisă rămâne activă după cele 60 s.

**Tokenul API:**
- stă pe `edge`, în `/etc/pad/security.env`;
- CA-ul și certificatul serverului sunt în `/etc/pad/tls/`;
- le generează `pad-secrets` (`systemctl status pad-secrets`).

Token nou: `sudo rm /etc/pad/security.env && sudo systemctl restart pad-secrets 'pad@*'`, apoi `./scripts/creds.sh` și `mcp-server/register.sh` pe laptop.

## Probleme întâlnite

| Simptom | Cauza | Rezolvare |
|---|---|---|
| `explicit deny in a service control policy` | regiunea nu e cea a proiectului Free plan | `eu-north-1` (sau regiunea din consolă) |
| `needs a subscription` / `NotSignedUp` pentru S3, DynamoDB, ElastiCache... | Free plan, sau contul încă se activează | pe Free plan rămân indisponibile (ADR 0102); activarea poate dura până la 24 h după verificarea telefonului |
| `Invalid rule description` la `terraform apply` | caracterul `>` în descrierea unei reguli de security group | doar `a-zA-Z0-9. _-:/()#,@[]+=&;{}!$*` |
| dw nu ajunge la Cassandra (`i/o timeout`) | lipsea regula 9042 (eroarea de mai sus a oprit apply-ul) | `terraform apply` din nou |
| `pad@... status=203/EXEC` | systemd nu expandează variabile în calea programului | `ExecStart=/bin/sh -c 'exec .../$${PAD_BIN} ...'` (repartizat cu fiecare release) |
| CD: `Not authorized to perform sts:AssumeRoleWithWebIdentity` | repository-ul folosește *immutable subject claims* (subiect `repo:owner@id/repo@id:...`) | `gh api repos/<owner>/<repo>/actions/oidc/customization/sub` → `github_immutable_subject` în `variables.tf`, `terraform apply` |
| smoke test: doar 2 din 3 replici, deși toate sunt sănătoase | cereri regulate sincronizate cu interogările surselor (round robin-ul sare mereu aceeași replică) | pauza aleatoare din `smoke-cloud.sh` (`docs/evidence/ci-cd-run.md`) |
| `curl: (60) SSL certificate problem` | clientul nu are CA-ul proiectului sau are unul vechi (`edge` recreat) | `./scripts/creds.sh`, apoi `--cacert .pad/ca.crt` |
| `401 unauthorized` | lipsește `Authorization: Bearer <token>` sau tokenul e vechi | `./scripts/creds.sh` |
| `user_data` > 16384 la `terraform apply` | configurația lui `edge` (fișierele scrise de cloud-init) a depășit limita AWS de 16 KB | `user_data_base64 = base64gzip(...)`; cloud-init o decomprimă |
| deploy-ul se oprește la un nod | serviciul nu a pornit cu noua versiune în 90 s; nodul a revenit la release-ul anterior | ieșirea comenzii arată ultimele 20 de linii din jurnalul serviciului |

## Costuri

| Resursă | Bucăți | Cost aproximativ cât rulează |
|---|---|---|
| t4g.micro (edge, dw-a, dw-b) | 3 | ~0,0084 USD/h fiecare |
| t4g.small (db) | 1 | ~0,017 USD/h |
| IPv4 public | 4 | 0,005 USD/h fiecare |
| disc gp3 (8 + 8 + 8 + 16 GB) | 40 GB | ~0,09 USD/GB-lună |
| **Total** | | **~1 USD/zi** (din cele 100 USD credite Free plan) |

Instanțele de tip free tier pot fi acoperite de free tier, nu de credite. Valoarea exactă se vede în Billing → Free plan / Credits.

## Oprirea

```bash
cd infra/terraform
terraform destroy           # șterge cele 29 de resurse (și tokenul, CA-ul: erau doar pe edge)
git rm ../deploy-enabled    # push-urile următoare rulează doar CI-ul
```

`terraform apply` + `scripts/deploy.sh` reface totul identic, inclusiv datele inițiale: sursele le trimit din nou la pornire.
