"""Write the inactive n8n StockMarket feed workflow to stdout: turn clear Parts Wanted feed posts into live deals."""
import json
import sys
from pathlib import Path

directory = Path(__file__).parent
sys.path.insert(0, str(directory.parent))
from agent_gate import add_gate  # noqa: E402

nodes, connections = [], {}


def node(name, kind, version, parameters, **extra):
    nodes.append({"name": name, "id": name.lower().replace(" ", "-"), "type": "n8n-nodes-base." + kind,
                  "typeVersion": version, "position": [len(nodes) * 220, 0], "parameters": parameters, **extra})


node("Every 30 Minutes", "scheduleTrigger", 1.2, {"rule": {"interval": [{"field": "minutes", "minutesInterval": 30}]}})
# The public feed only: StockMarket's participation agreement bans robots on its pages. No login is used.
node("Read Parts Wanted Feed", "rssFeedRead", 1.2,
     {"url": "https://www.stockmarket.aero/StockMarket/2/rssGenerator.do", "options": {}})
node("Pick Requests", "code", 2, {"mode": "runOnceForAllItems", "jsCode": (directory / "pick_requests.js").read_text()})
# The digest function (053) drops unclear lines and repeats, creates the deal and queues its supplier search.
node("Record Deals", "postgres", 2.6, {"operation": "executeQuery",
     "query": "SELECT aviation.record_stockmarket_digest($1, $2::jsonb) AS deal_ids",
     "options": {"queryReplacement": "={{ [$json.event_key, JSON.stringify($json.items)] }}"}})
names = [n["name"] for n in nodes]
for start, end in zip(names, names[1:]):
    connections[start] = {"main": [[{"node": end, "type": "main", "index": 0}]]}

workflow = {"name": "Aviation StockMarket Feed", "active": False, "nodes": nodes, "connections": connections,
            "settings": {"executionOrder": "v1", "saveDataErrorExecution": "all",
                         "saveDataSuccessExecution": "none", "saveManualExecutions": False}}
add_gate(workflow, "Every 30 Minutes", ["draft", "send"])
print(json.dumps(workflow, indent=2))
