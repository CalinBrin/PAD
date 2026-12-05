# Bonus Lab 4: server MCP pentru aplicație

Un program nou, separat de aplicație, prin care **Claude Desktop** folosește datele reale din Lab 4: „Ce angajați avem în IT?”, „Mărește salariul lui emp-j-001 la 12000”. Serverul vorbește **doar cu gateway-ul** (proxy-ul smart de pe `edge`, adresa publică din AWS), prin HTTP. Aplicația rămâne neschimbată.

```
Claude Desktop ──stdio──▶ server.py ──HTTPS + token──▶ proxy (edge, :443) ──▶ dw-1/2/3 ──▶ Cassandra
   (gazda)              (acest folder)        (gateway-ul)
```

| Fișier | Ce e |
|---|---|
| `server.py` | serverul: 5 instrumente, ~150 de linii |
| `test_client.py` | testul fără Claude Desktop: pornește serverul ca gazda și apelează fiecare instrument |
| `register.sh` / `register.ps1` | înregistrează serverul în Claude Desktop cu adresa curentă a gateway-ului, tokenul API și CA-ul (din `../.pad/`) |
| `pyproject.toml`, `uv.lock` | dependența: SDK-ul MCP oficial, versiunea 2 (`mcp[cli]` 2.3.0) |

## Instrumentele

| Instrument | Cererea către gateway | Ce face |
|---|---|---|
| `list_employees(offset, limit)` | `GET /employees?offset=&limit=` | o pagină de angajați + `total` |
| `get_employee(employee_id)` | `GET /employees/{id}` | un angajat, cu toate detaliile |
| `search_employees(text, max_results)` | `GET /employees?offset=&limit=100`, pagină cu pagină | caută în nume, departament, funcție; API-ul nu are rută de căutare, deci filtrarea e în server |
| `add_employee(employee_id, name, ...)` | `GET /employees/{id}` (să nu existe), apoi `PUT /employees/{id}` | adaugă un angajat nou, nu suprascrie unul existent |
| `update_employee(employee_id, salary, ...)` | `POST /employees/{id}` cu `Idempotency-Key` | modifică doar câmpurile date |

Nu există instrument de ștergere: API-ul nu are ștergere.

## Rulare

Necesită [`uv`](https://docs.astral.sh/uv/) (`brew install uv`, pe Windows `winget install astral-sh.uv`) și Claude Desktop deschis cel puțin o dată. Sistemul din AWS trebuie să fie pornit.

```bash
cd Laborator4
./scripts/power.sh on                     # pornește AWS, afișează adresa
cd mcp-server
GATEWAY_URL=https://ec2-....compute.amazonaws.com uv run test_client.py  # test fără Claude Desktop
./register.sh                             # înregistrează serverul cu adresa curentă
```

Apoi **închide complet Claude Desktop** (Cmd+Q; pe Windows din iconița de lângă ceas → Quit) și redeschide-l. Serverul pornește odată cu Claude Desktop (logul: `~/Library/Logs/Claude/mcp-server-PAD Employees.log`). Într-un chat nou întreabă de exemplu „Ce angajați avem în departamentul IT?” și permite apelul (Allow): în conversație apare căsuța instrumentului, cu argumentele și răspunsul gateway-ului. „Ce instrumente MCP ai de la PAD Employees?” arată lista instrumentelor.

**Adresa gateway-ului se schimbă la fiecare `power.sh on`**, deci după fiecare pornire rulează din nou `./register.sh` și redeschide Claude Desktop. `register.sh` scrie în `~/Library/Application Support/Claude/claude_desktop_config.json` (Windows: `%APPDATA%\Claude\claude_desktop_config.json`) intrarea `PAD Employees`. În `env` pune trei variabile:
- `GATEWAY_URL` (`https://...`);
- `API_TOKEN`, tokenul cerut de gateway;
- `GATEWAY_CA`, calea către `../.pad/ca.crt`, autoritatea privată care a semnat certificatul HTTPS.

Claude Desktop pornește serverul în propriul proces, fără variabilele din terminal. Tokenul ajunge doar în acest fișier local, niciodată în Git, cum arată și enunțul (`mcp install -v API_TOKEN=...`). Tokenul și CA-ul vin de pe `edge`, prin `../scripts/creds.sh`, pe care `register.sh` îl rulează singur dacă `.pad/` lipsește.

## Cum funcționează codul (`server.py`)

1. **`mcp = MCPServer("PAD Employees")`**: obiectul serverului; numele e cel afișat în Claude Desktop.
2. **`@mcp.tool()`** deasupra unei funcții o face instrument. Modelul nu vede codul, vede doar:
   - **numele funcției**: numele instrumentului (`get_employee`);
   - **docstring-ul**: descrierea, adică ce face, când să-l folosească și de unde vin argumentele;
   - **adnotările de tip**: formularul de intrare (`salary: int` → modelul trimite un număr; `str | None = None` → parametru opțional).
   SDK-ul construiește din ele schema JSON a instrumentului și validează argumentele înainte de apel.
3. **`call_gateway(method, path, ...)`**: singurul loc care face HTTP. Pune antetele (`Accept: application/json`, `From: mcp-claude`, care ajunge în `updated_by`), trimite cererea cu `httpx2` (clientul HTTP inclus în SDK), întoarce JSON-ul. Un status 4xx/5xx sau un gateway oprit devin `ToolError`. Modelul primește mesajul ca text și îl poate explica utilizatorului, iar serverul nu se oprește.
4. **`mcp.run()`**: pornește serverul pe stdio. Gazda îl lansează ca proces copil și schimbă mesaje JSON-RPC prin stdin/stdout. De aceea nu există `print()`: stdout e al protocolului, iar logurile merg în stderr prin `logging`.
5. **Fără secrete în cod.** Totul vine din mediu:
   - **`GATEWAY_URL`:** adresa gateway-ului.
   - **`API_TOKEN`:** tokenul, trimis ca `Authorization: Bearer <token>` la fiecare cerere. Gateway-ul îl cere din lab4-v1.1; fără el răspunde `401`, iar instrumentul întoarce eroarea.
   - **`GATEWAY_CA`:** fișierul CA cu care `httpx2` verifică certificatul HTTPS (`ssl.create_default_context(cafile=...)`), deci serverul știe că vorbește chiar cu gateway-ul nostru.

Fluxul unei întrebări: utilizatorul întreabă → modelul alege `search_employees` după docstring → Claude Desktop cere permisiunea → trimite `tools/call` prin stdin → funcția face `GET /employees?...` la proxy → proxy-ul răspunde din cache (Redis) sau de la o replică DW → JSON-ul se întoarce prin stdout → modelul formulează răspunsul.

## Cum adaugi un instrument nou

Exemplu: „câți angajați avem?”.

```python
@mcp.tool()
async def count_employees() -> Any:
    """Întoarce numărul total de angajați din aplicație."""
    page = await call_gateway("GET", "/employees", params={"limit": 1})
    return {"total": page["total"]}
```

Pași: o funcție `async` cu `@mcp.tool()`, nume verb + substantiv, docstring pentru model, parametri cu tip, apoi corpul care cheamă `call_gateway` cu ruta potrivită. Apoi închizi și redeschizi Claude Desktop, ca să pornească serverul din nou. `register.sh` nu trebuie rulat iar, pentru că adresa nu s-a schimbat.

Un **parametru nou** pentru un instrument existent: îl adaugi în semnătură cu tip și valoare implicită, de exemplu `department: str = ""` la `list_employees`, și îl folosești în corp.

Verificare rapidă fără Claude Desktop: `uv run mcp dev server.py` deschide MCP Inspector în browser (listă de instrumente, apeluri manuale), sau `uv run test_client.py`.

## Când nu merge

| Ce vezi | Cauza | Ce faci |
|---|---|---|
| „Gateway-ul ... nu poate fi contactat” | AWS e oprit sau adresa e veche | `../scripts/power.sh on`, `./register.sh`, redeschide Claude Desktop |
| `401` la fiecare apel | lipsește tokenul sau e vechi (`edge` recreat) | `../scripts/creds.sh`, `./register.sh`, redeschide Claude Desktop |
| `CERTIFICATE_VERIFY_FAILED` | CA-ul din `.pad/` e vechi sau lipsește | la fel ca mai sus |
| Claude spune că nu are instrumentele | aplicația nu a fost închisă complet după `register.sh` | Cmd+Q / Quit din tray, apoi redeschide; logul de mai sus trebuie să conțină `tools/list` |
| `404` | id inexistent | `search_employees` sau `list_employees` pentru id-uri reale |
| `400` | câmp invalid (de exemplu email fără `@`, salariu negativ) | mesajul din eroare spune câmpul |
| Logurile serverului | | macOS: `~/Library/Logs/Claude/mcp-server-PAD Employees.log` |
