# ADR 0104: Terraform pentru infrastructură, GitHub Actions cu OIDC pentru CI/CD

Status: acceptat (lab4-v1.0).

## Context

Sarcinile adiționale cer:

- **IaC**: provizionarea automată a tuturor serviciilor cloud și configurarea automată a instanțelor;
- **CI/CD**: build și teste la fiecare modificare, integrate cu branch-ul principal, și deploy în cloud doar dacă testele au trecut.

## Decizie

### Terraform (`infra/terraform/`)

- **Tot ce există în AWS e declarat:** VPC, subnet, internet gateway, rute, 3 security groups cu 6 reguli, 4 instanțe EC2 cu discurile lor, providerul OIDC și rolul pentru GitHub, bugetul opțional. 27 de resurse; `terraform apply` le creează în ~2 min, `terraform destroy` le șterge pe toate.
- **Configurarea instanțelor e tot cod:** `files/cloud-init.sh.tftpl` (user-data) scrie fișierele de mediu ale fiecărui serviciu, unitățile systemd și scriptul de deploy, apoi instalează Redis pe `edge` și Docker + Cassandra pe `db`. O instanță recreată arată identic, deci fără „snowflakes”.
- Adrese private fixe (`10.40.0.10-13`): configurația fiecărei instanțe le numește pe celelalte fără dependențe între instanțe.
- Starea Terraform (`terraform.tfstate`) e locală, nu în Git (conține identificatorii resurselor). Pentru o echipă, varianta corectă e un backend S3 cu blocare, care nu e disponibil pe Free plan. Deploy-ul nu are nevoie de stare: găsește instanțele după tag-uri (`Project=pad-lab4`, `Node=...`).

### GitHub Actions (`.github/workflows/lab4.yml`)

| Job | Când | Ce face |
|---|---|---|
| `test` | orice push / PR care atinge `Laborator4/`, `Laborator1/` sau workflow-ul | `gofmt`, `go vet`, build, `go test -race ./...` (unit, contract, integrare, eșecuri), `terraform fmt -check` + `validate` |
| `cassandra` | idem | testele de integrare pe **Cassandra 5 reală** (container de serviciu): store-ul în ambele moduri de interogare, două replici concurente care nu pierd nicio modificare |
| `deploy` | doar push pe `main`, doar dacă `test` și `cassandra` au trecut | OIDC → rolul IAM, apoi `scripts/deploy.sh <commit>` (build, livrare nod cu nod, smoke test) |

- **OIDC în loc de chei AWS:** GitHub emite un token semnat pentru job, iar AWS îl schimbă pe credențiale temporare ale rolului `pad-lab4-github-deploy`. Rolul are încredere doar în `repo:CalinBrin/PAD:ref:refs/heads/main` și poate doar `ec2:DescribeInstances` și `ec2-instance-connect:SendSSHPublicKey` pentru `ec2-user` pe cele 4 instanțe.
- `concurrency`: un singur deploy odată; un push nou așteaptă.
- `infra/deploy-enabled` există cât timp există infrastructura. După `terraform destroy` se șterge, iar push-urile rulează doar CI-ul, fără deploy-uri care ar eșua.

## Alternative comparate

| Criteriu | **Terraform (ales)** | AWS CloudFormation | AWS CDK | Click-uri în consolă |
|---|---|---|---|---|
| Repetabil, versionat în Git | da | da | da | **nu** |
| `plan` înainte de modificare | da | change sets | `cdk diff` | nu |
| Merge pe Windows și macOS | un singur executabil | AWS CLI | Node.js + CLI | da |
| Legat de un furnizor | nu (același limbaj pentru orice cloud) | doar AWS | doar AWS | - |
| Disponibil pe Free plan | da (doar API-urile EC2/IAM) | CloudFormation nu a fost verificat; folosește S3 pentru șabloane mari | idem | da |

| Criteriu | **GitHub Actions + OIDC (ales)** | GitHub Actions + chei AWS în secrete | AWS CodePipeline |
|---|---|---|---|
| Unde e codul | același repository | idem | ar trebui conectat |
| Secrete de administrat | niciunul | chei de lungă durată (nu avem drept să adăugăm secrete) | - |
| Disponibil pentru noi | da | nu (fără drept de admin) | nu pe Free plan |

## Consecințe

- Un push pe `main` care atinge Lab 4 ajunge în producție în ~3 minute dacă testele trec, iar dacă un test pică nu ajunge deloc.
- Pull request-urile rulează testele, dar nu fac deploy: rolul IAM nu are încredere în alte ref-uri decât `main`.
- Starea Terraform e pe laptopul celui care a rulat `apply`. Un coleg care vrea să modifice infrastructura are nevoie de ea, sau de `terraform import`.
