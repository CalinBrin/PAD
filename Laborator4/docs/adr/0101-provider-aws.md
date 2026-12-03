# ADR 0101: AWS ca furnizor cloud

Status: acceptat (lab4-v1.0).

## Context

Enunțul cere un furnizor cloud pentru migrarea proiectului (opțiunea 2: instanțe virtuale) și, pentru punctele în plus, CI/CD, IaC, containere și servicii gestionate. Condițiile noastre:

- **gratuit**, fără risc de plată din cont (proiect de facultate);
- **Azure for Students nu a funcționat** pentru noi;
- echipa folosește Windows și macOS, deci uneltele trebuie să meargă pe ambele.

## Decizie

**Amazon Web Services, pe Free plan**: 100 USD credite, 6 luni. Pe Free plan contul **nu poate fi taxat**: când se termină creditele sau perioada, serviciile se opresc, cardul nu e încărcat.

Regiunea e **`eu-north-1` (Stockholm)**. Organizația în care AWS pune conturile Free plan („proiecte”) permite doar regiunea proiectului; celelalte răspund cu *explicit deny in a service control policy*.

## Alternative comparate

| Criteriu | **AWS (ales)** | Google Cloud | Oracle Cloud Always Free | DigitalOcean (Student Pack) | Azure for Students |
|---|---|---|---|---|---|
| Cost pentru noi | 100 USD, fără taxare pe Free plan | 300 USD / 90 zile, apoi plătit | gratuit permanent | 200 USD / 1 an | 100 USD |
| VM-uri gratuite | t4g/t3 micro și small, m7i-flex | e2-micro | ARM A1, redus în 2026 la 2 OCPU / 12 GB, capacitate rară | droplet din credite | B1s |
| Cassandra gestionat | Amazon Keyspaces (dar nu pe Free plan, ADR 0102) | nu | nu | nu | Cosmos DB (API Cassandra) |
| CI/CD fără secrete stocate | OIDC GitHub → IAM | Workload Identity Federation | parțial | token API (secret) | OIDC |
| Terraform | provider matur | matur | matur | matur | matur |
| Folosit în exemplele enunțului | EC2, Beanstalk, Fargate, RDS, DynamoDB, CloudFormation | - | - | droplets | VM |
| Obstacol găsit | verificarea contului (act de identitate, extras bancar, telefon); Free plan limitează serviciile | card | carduri respinse des, capacitate ARM | aprobare GitHub Education | **nu a funcționat** |

## Consecințe

- **Activarea contului a durat.** Contul a fost suspendat până la verificarea identității și a cardului. După reactivare, serviciile au rămas inaccesibile până la verificarea numărului de telefon. Un cont AWS nou trebuie creat din timp.
- **Free plan permite doar o parte din servicii.** EC2, VPC, IAM, EC2 Instance Connect și Budgets merg. S3, DynamoDB, Keyspaces, ElastiCache, RDS, SQS și ECS răspund cu „needs a subscription”. Asta a decis restul arhitecturii (ADR 0102, 0103).
- Totul stă într-o singură regiune. Geo-distribuția din curs (DNS) ar cere mai multe regiuni, deci plan plătit.
- Costul se controlează cu `terraform destroy` când sistemul nu e folosit (~1 USD/zi cât rulează, din credite).
