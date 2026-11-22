# Evenimentele angajaților (brokerul din Lab 1)

Transportul e protocolul brokerului din Laboratorul 1: `Laborator1/contracts/broker-protocol.md` (un obiect JSON pe linie, peste TCP). Plicul e `Laborator1/contracts/message-envelope.v1.schema.json`. Decizia: ADR 0007.

| | |
|---|---|
| Topic | `employees` |
| Grup (coadă) | `warehouse` → coada `employees.warehouse`, declarată la pornirea brokerului (`-queues employees:warehouse`) |
| Producător | nodul sursă cu `SOURCE_PUBLISH=broker` (`source-broker`); CLI: `client -broker broker:7000 publish <id> <revizie> câmp=valoare...` |
| Consumator | `ingest` (prefetch 1), care scrie prin proxy |

## EmployeeUpserted, schema_version 1

Plicul:

```json
{
  "id": "source-broker-emp-b-007-r2",
  "type": "EmployeeUpserted",
  "timestamp": "2026-11-22T14:01:44.252Z",
  "correlation_id": "source-broker-pub-emp-b-007-r2",
  "schema_version": 1,
  "payload": {
    "source": "source-broker@host",
    "revision": 2,
    "employee": {"id": "emp-b-007", "name": "Irina Cojocaru", "department": "Finance",
                 "position": "Analyst", "email": "irina@example.md", "salary": 15350}
  }
}
```

| Câmp | Sens |
|---|---|
| `id` | `<nod>-<angajat>-r<revizie>`: aceeași stare are același id. Un retry după un `puback` pierdut republică același id. Brokerul din Lab 1 nu deduplică după id, așa că idempotența o asigură consumatorul, prin revizie |
| `correlation_id` | apare în logurile sursei, brokerului, `ingest`, proxy-ului și replicilor |
| `payload.source` | numele sursei (devine `From` la PUT, deci `updated_by`) |
| `payload.revision` | revizia stării la sursă, strict crescătoare per angajat (1, 2, 3...), persistată de sursă |
| `payload.employee` | starea completă (câmpurile scrise de client din `http-api.md`; `version`, `updated_at`, `updated_by` sunt ignorate) |

## Aplicarea

`ingest` face `PUT /employees/{id}` prin proxy, cu `From: <source>` și `X-Source-Revision: <revision>`:

- revizia e mai nouă decât cea salvată → scrierea se aplică (`X-Changed: true`, versiune nouă);
- revizia nu e mai nouă (duplicat, mesaj întârziat, deja aplicat) → nicio schimbare, `X-Stale: true`, iar mesajul primește `ack`;
- conținut identic, cu o revizie mai nouă → se reține doar revizia (fără versiune nouă).

| Rezultat | Răspuns la broker |
|---|---|
| 2xx | `ack` |
| 4xx; `type` ≠ `EmployeeUpserted`; `schema_version` ≠ 1; payload ilizibil; `revision` ≤ 0; `id` invalid | `nack` cu `permanent=true` → DLQ |
| fără răspuns, 5xx, după 3 încercări locale | `nack` tranzitoriu → relivrare cu backoff, DLQ după `-max-attempts` (8) |

## Versionare

Un câmp nou în `payload` se poate adăuga: consumatorul ignoră câmpurile necunoscute. O schimbare incompatibilă primește `schema_version: 2`. Consumatorul de azi o trimite în DLQ (permanent), deci nu o aplică greșit.
