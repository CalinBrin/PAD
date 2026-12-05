"""Testează server.py fără Claude Desktop: îl pornește exact ca gazda (proces
copil, protocol pe stdio), cere lista instrumentelor și apelează fiecare
instrument prin gateway.

    GATEWAY_URL=https://<edge> uv run test_client.py

Tokenul și CA-ul vin din API_TOKEN / GATEWAY_CA sau din ../.pad/
(../scripts/creds.sh).
"""
import asyncio
import json
import os
import sys
from pathlib import Path

from mcp import Client
from mcp.client.stdio import StdioServerParameters

SERVER = Path(__file__).with_name("server.py")
PAD = Path(__file__).resolve().parent.parent / ".pad"
TEST_ID = "emp-mcp-test"


def show(title: str, result) -> None:
    status = "EROARE" if result.is_error else "ok"
    text = "".join(getattr(block, "text", "") for block in result.content)
    print(f"\n== {title}: {status}\n{text[:600]}")


async def main() -> int:
    if not os.environ.get("GATEWAY_URL"):
        print("setează GATEWAY_URL, de exemplu GATEWAY_URL=https://ec2-....compute.amazonaws.com", file=sys.stderr)
        return 2
    token = os.environ.get("API_TOKEN") or (PAD / "token").read_text().strip()
    env = {"GATEWAY_URL": os.environ["GATEWAY_URL"],
           "GATEWAY_CA": os.environ.get("GATEWAY_CA") or str(PAD / "ca.crt")}
    params = StdioServerParameters(command=sys.executable, args=[str(SERVER)], env=env | {"API_TOKEN": token})
    failures = 0
    async with Client(params) as client:
        tools = await client.list_tools()
        print("instrumente:", ", ".join(tool.name for tool in tools.tools))

        calls = [
            ("list_employees", {"offset": 0, "limit": 3}),
            ("get_employee", {"employee_id": "emp-j-001"}),
            ("search_employees", {"text": "it", "max_results": 3}),
            ("add_employee", {"employee_id": TEST_ID, "name": "Test MCP", "department": "QA",
                              "position": "Tester", "email": "mcp@example.com", "salary": 1000}),
            ("update_employee", {"employee_id": TEST_ID, "salary": 1500}),
            ("get_employee", {"employee_id": TEST_ID}),
        ]
        for name, arguments in calls:
            result = await client.call_tool(name, arguments)
            show(f"{name}({json.dumps(arguments, ensure_ascii=False)})", result)
            # la a doua rulare add_employee refuză corect: angajatul există deja
            if result.is_error and not (name == "add_employee" and "există deja" in str(result.content)):
                failures += 1

        # erorile ajung la model ca text, nu opresc serverul
        result = await client.call_tool("get_employee", {"employee_id": "nu-exista"})
        show("get_employee(nu-exista), trebuie 404", result)
        if not result.is_error or "404" not in str(result.content):
            failures += 1

    # fără token, gateway-ul refuză orice cerere
    async with Client(StdioServerParameters(command=sys.executable, args=[str(SERVER)], env=env)) as client:
        result = await client.call_tool("get_employee", {"employee_id": "emp-j-001"})
        show("get_employee fără API_TOKEN, trebuie 401", result)
        if not result.is_error or "401" not in str(result.content):
            failures += 1

    print(f"\n{'toate apelurile au mers' if failures == 0 else f'{failures} apeluri au eșuat'}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
