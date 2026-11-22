# ADR 0007: Nodurile sursă pot publica prin brokerul din Lab 1

Status: acceptat (lab3-v1.1). Răspunde recomandării de după evaluare: „Nodurile sursă pot publica modificările prin brokerul din Lab 1–2, nu doar prin PUT direct.”

## Context

În `lab3-v1.0`, un nod sursă scrie în DW numai cu `PUT` sincron prin proxy. Consecințe:

- sursa depinde de disponibilitatea DW: dacă toate replicile sunt oprite, sursa reîncearcă și, în final, renunță;
- sursa trebuie să cunoască adresa proxy-ului și să trateze singură retry-ul, deadline-ul și rezultatul necunoscut.

Laboratoarele 1 și 2 au construit un message broker cu livrare at-least-once, ACK/NACK, retry cu backoff, DLQ și persistență pe disc. E exact mecanismul care decuplează un producător de un consumator indisponibil.

## Decizie

- Un al treilea nod sursă, **`source-broker`** (`SOURCE_PUBLISH=broker`), publică fiecare stare a unui angajat ca eveniment **`EmployeeUpserted`** pe topicul `employees` al **brokerului din Lab 1**. Brokerul e construit din `../Laborator1` (`docker-compose.yml`, serviciul `broker`), cu coada declarată `employees:warehouse`. Sursa consideră publicarea reușită doar după `puback`, adică după ce brokerul a scris mesajul pe disc. Un `puback` cu `routed=0` (nicio coadă) e tratat ca eroare, nu ca succes.
- Serviciul nou **`ingest`** consumă grupul `warehouse` (prefetch 1) și scrie fiecare eveniment **prin proxy** (`PUT /employees/{id}`). Astfel invalidarea cache-ului rămâne corectă, pentru că nicio scriere nu ocolește proxy-ul (ADR 0002). Răspunsul la broker:

  | Rezultatul PUT | Răspuns la broker | Efect |
  |---|---|---|
  | 2xx (inclusiv `X-Stale`, `X-Changed: false`) | `ack` | mesajul e șters |
  | 4xx (eveniment invalid, respins de DW), tip sau versiune de schemă necunoscute | `nack` permanent | DLQ imediat |
  | fără răspuns, 5xx (DW indisponibil), după 3 încercări locale | `nack` tranzitoriu | brokerul îl relivrează cu backoff (0,5 s, 1 s, 2 s...), DLQ după 8 încercări |

- **Ordinea și duplicatele.** Livrarea e at-least-once, iar un mesaj reîncercat poate ajunge după unul mai nou (contractul brokerului: „nu există ordine garantată pentru mesajele retrimise”). De aceea fiecare stare are o **revizie a sursei** (1, 2, 3... per angajat), trimisă ca `X-Source-Revision`. DW ignoră o revizie care nu e mai nouă decât cea salvată (`X-Stale: true`). Un mesaj duplicat sau întârziat nu suprascrie o stare mai nouă și nici o modificare făcută de un client după el. Reviziile se folosesc și pe calea PUT directă, unde rezolvă același caz pentru un retry întârziat.
- Clientul protocolului (`src/common/brokerx`) e o implementare separată a contractului `Laborator1/contracts/broker-protocol.md`. Lab 3 depinde de protocol, nu de codul Lab 1 (alt modul Go).
- Pull-ul (ADR 0005) rămâne neschimbat: și `source-broker` preia modificările clienților prin `GET /updates/employees`.

## Alternative comparate

| Variantă | Sursa merge cu DW oprit? | Ordine / duplicate | Cache corect? | Cost |
|---|---|---|---|---|
| PUT direct prin proxy (lab3-v1.0, păstrat pentru `source-json`, `source-xml`) | nu (reîncearcă, apoi renunță) | un retry întârziat putea suprascrie o stare nouă; acum rezolvat cu revizia | da | minim |
| **Brokerul din Lab 1 + `ingest` prin proxy** (ales) | da: mesajul rămâne în broker | at-least-once; revizia face efectul unic și ordonat | da | un serviciu în plus, un broker |
| Brokerul din Lab 2 (gRPC) | da | idem | da | codul gRPC se generează din `.proto` cu `protoc`; contractele și generarea ar trebui duplicate în Lab 3 pentru același rezultat |
| `ingest` scrie direct în Cassandra sau direct la o replică DW | da | idem | **nu**: ocolește invalidarea din proxy, deci valoare veche în cache până la TTL | |
| DW consumă direct din broker | da | idem | **nu**, din același motiv; în plus, replicile DW ar avea stare (sesiuni de consum) | |
| Revizie atribuită de DW (`If-Match`) în loc de revizia sursei | | sursa ar trebui să afle versiunea DW înainte de fiecare publicare (o citire sincronă), ceea ce anulează decuplarea | | |

Am ales Lab 1 în locul Lab 2 pentru protocolul JSON pe TCP, care nu cere cod generat. Semantica de livrare (ACK/NACK, retry, DLQ, persistență) e aceeași în ambele.

## Consecințe

- O modificare publicată cât timp toate replicile DW sunt oprite ajunge în DW după revenirea lor, fără ca sursa să mai facă ceva. În `demo-broker-001.log`, brokerul relivrează mesajul de 4 ori, cu backoff de 0,5 s, 1 s, 2 s și 4 s, cât timp replicile sunt oprite; a 5-a livrare, după repornirea lor, e aplicată și confirmată (`ack`).
- Latența unei scrieri prin broker = publicare + livrare + PUT. Nu mai e sincronă: sursa nu primește versiunea DW în răspuns și o află la pull.
- Brokerul din Lab 1 e o singură instanță (punct unic de cădere, ca în Lab 1). Cât timp e oprit, `source-broker` reîncearcă publicarea cu backoff, iar calea PUT directă a celorlalte surse nu e afectată.

## Dovezi

Teste pe brokerul real din Lab 1 (compilat din `../Laborator1`, sau containerul din compose): `TestSourceThroughLab1Broker_ReachesTheWarehouse`, `TestBrokerDuplicateAndLateMessagesDoNotOverwrite`, `TestBrokerKeepsEventsWhileWarehouseIsDown`, `TestPublishWithoutQueueIsAnError`. Fără broker: `TestIngestOutcomes`, `TestSourceRevisionIgnoresOlderAndRedeliveredStates`. Log: `docs/evidence/demo-broker-001.log`.
