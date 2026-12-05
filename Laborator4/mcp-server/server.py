"""Server MCP pentru aplicația PAD Lab 4 (angajații din data warehouse).

Claude Desktop (gazda) pornește acest fișier și vorbește cu el prin stdio.
Fiecare instrument trimite o cerere HTTPS, cu tokenul API, la gateway, adică
la proxy-ul smart de pe instanța edge din AWS. Serverul nu știe nimic de replicile DW sau de
Cassandra: tot ce ajunge la ele trece prin proxy (cache, load balancing).
"""
import logging
import os
import ssl
import uuid
from typing import Any

import httpx2
from mcp.server import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

# Pe stdio, ieșirea standard e rezervată protocolului: logurile merg în stderr.
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("pad-mcp")

# Gateway-ul este singura cale de intrare în aplicație. Adresa publică a
# instanței edge se schimbă la fiecare `power.sh on`, deci vine din mediu
# (register.sh o pune în configurația Claude Desktop).
GATEWAY_URL = os.environ.get("GATEWAY_URL", "http://localhost:8080").rstrip("/")
# Gateway-ul cere la fiecare cerere "Authorization: Bearer <token>". Tokenul
# vine din mediu (register.sh îl pune în configurația Claude Desktop), nu din cod.
API_TOKEN = os.environ.get("API_TOKEN")
# Certificatul HTTPS al gateway-ului e semnat de autoritatea (CA) privată a
# proiectului: GATEWAY_CA e calea fișierului ei (.pad/ca.crt, scripts/creds.sh).
# Fără GATEWAY_CA se folosesc autoritățile publice ale sistemului.
GATEWAY_CA = os.environ.get("GATEWAY_CA")
TLS_VERIFY = ssl.create_default_context(cafile=GATEWAY_CA) if GATEWAY_CA else True

mcp = MCPServer("PAD Employees")


async def call_gateway(method: str, path: str, **kwargs: Any) -> Any:
    """Trimite o cerere la gateway și întoarce corpul JSON."""
    headers = {
        "Accept": "application/json",
        "From": "mcp-claude",  # DW îl salvează ca updated_by la scrieri
    }
    if API_TOKEN:
        headers["Authorization"] = f"Bearer {API_TOKEN}"
    headers.update(kwargs.pop("headers", {}))
    log.info("%s %s%s", method, GATEWAY_URL, path)
    try:
        async with httpx2.AsyncClient(base_url=GATEWAY_URL, headers=headers, timeout=30, verify=TLS_VERIFY) as client:
            response = await client.request(method, path, **kwargs)
            response.raise_for_status()
            if not response.content:
                return {"status": response.status_code}
            return response.json()
    except httpx2.HTTPStatusError as error:
        # corpul erorii are forma {"code": ..., "message": ...} (contracts/errors.md)
        raise ToolError(
            f"Gateway-ul a răspuns {error.response.status_code} pentru {method} {path}: {error.response.text.strip()}"
        )
    except httpx2.HTTPError as error:
        raise ToolError(f"Gateway-ul de la {GATEWAY_URL} nu poate fi contactat (sistemul e pornit?): {error}")


@mcp.tool()
async def list_employees(offset: int = 0, limit: int = 10) -> Any:
    """Întoarce o pagină de angajați și numărul total (`total`).

    offset: de la al câtelea angajat începe pagina (0 = primul).
    limit: câți angajați pe pagină, între 1 și 100.
    Ordinea nu e alfabetică; pentru pagina următoare folosește offset + limit.
    """
    return await call_gateway("GET", "/employees", params={"offset": offset, "limit": limit})


@mcp.tool()
async def get_employee(employee_id: str) -> Any:
    """Întoarce toate detaliile unui angajat: nume, departament, funcție,
    email, salariu, versiune, cine și când l-a modificat ultima dată.

    employee_id: de exemplu "emp-j-001"; ia-l din list_employees sau search_employees.
    """
    return await call_gateway("GET", f"/employees/{employee_id}")


@mcp.tool()
async def search_employees(text: str, max_results: int = 20) -> Any:
    """Caută angajați după nume, departament sau funcție (fără diferență
    între litere mari și mici). Folosește-l pentru întrebări ca
    „cine lucrează în IT?” sau „găsește-l pe Popescu”.

    text: textul căutat, de exemplu "IT", "Engineer" sau "Ana".
    max_results: câte rezultate să întoarcă cel mult.
    """
    # API-ul nu are o rută de căutare: citim paginile (câte 100) prin
    # gateway și filtrăm aici.
    needle = text.casefold()
    found: list[Any] = []
    offset = 0
    while len(found) < max_results:
        page = await call_gateway("GET", "/employees", params={"offset": offset, "limit": 100})
        for employee in page["items"]:
            fields = (employee.get("name", ""), employee.get("department", ""), employee.get("position", ""))
            if any(needle in field.casefold() for field in fields):
                found.append(employee)
        offset += 100
        if offset >= page["total"]:
            break
    return {"query": text, "count": len(found[:max_results]), "items": found[:max_results]}


@mcp.tool()
async def add_employee(
    employee_id: str,
    name: str,
    department: str = "",
    position: str = "",
    email: str = "",
    salary: int = 0,
) -> Any:
    """Adaugă un angajat NOU (modifică datele). Apelează doar când
    utilizatorul cere clar să adauge un angajat. Nu suprascrie un angajat
    existent: pentru modificări folosește update_employee.

    employee_id: id unic, doar litere, cifre, - și _ (de exemplu "emp-m-001").
    email: gol sau o adresă cu @. salary: întreg >= 0.
    """
    try:
        await call_gateway("GET", f"/employees/{employee_id}")
    except ToolError as error:
        if " 404 " not in str(error):
            raise
    else:
        raise ToolError(f"Angajatul {employee_id} există deja; folosește update_employee.")
    body = {"id": employee_id, "name": name, "department": department,
            "position": position, "email": email, "salary": salary}
    return await call_gateway("PUT", f"/employees/{employee_id}", json=body)


@mcp.tool()
async def update_employee(
    employee_id: str,
    name: str | None = None,
    department: str | None = None,
    position: str | None = None,
    email: str | None = None,
    salary: int | None = None,
) -> Any:
    """Modifică un angajat existent (modifică datele). Trimite doar câmpurile
    care se schimbă; celelalte rămân cum sunt. Valorile sunt absolute: pentru
    „mărește salariul cu 10%” citește întâi salariul cu get_employee.

    employee_id: id-ul angajatului, de exemplu "emp-j-001".
    """
    changes = {"name": name, "department": department, "position": position,
               "email": email, "salary": salary}
    patch = {field: value for field, value in changes.items() if value is not None}
    if not patch:
        raise ToolError("Nu ai dat niciun câmp de modificat.")
    # Cu Idempotency-Key proxy-ul poate reîncerca în siguranță pe altă replică.
    return await call_gateway("POST", f"/employees/{employee_id}", json=patch,
                              headers={"Idempotency-Key": str(uuid.uuid4())})


if __name__ == "__main__":
    mcp.run()
