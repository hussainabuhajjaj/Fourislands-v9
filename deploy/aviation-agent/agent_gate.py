"""Insert the shared agent-control gate after an n8n trigger. Run as a script to patch the sourcing exports in place."""
import json
import sys
from pathlib import Path


def add_gate(workflow, trigger, allowed, prefix="", blocked=None):
    """Route trigger -> Read Agent Control -> Agents Allowed -> original first nodes. Returns the control node name."""
    read, check, restore = prefix + "Read Agent Control", prefix + "Agents Allowed", prefix + "Restore Trigger Input"
    condition = "={{ " + json.dumps(list(allowed)) + ".includes($json.mode) }}"
    existing = next((node for node in workflow["nodes"] if node["name"] == check), None)
    if existing:
        existing["parameters"]["conditions"]["conditions"][0]["leftValue"] = condition
        return read
    x, y = next(node["position"] for node in workflow["nodes"] if node["name"] == trigger)
    workflow["nodes"] += [
        {"name": read, "id": read.lower().replace(" ", "-"), "type": "n8n-nodes-base.postgres", "typeVersion": 2.6,
         "position": [x, y + 160], "executeOnce": True,
         "parameters": {"operation": "executeQuery", "query": "SELECT mode, reviewer_email FROM aviation.agent_control()"}},
        {"name": check, "id": check.lower().replace(" ", "-"), "type": "n8n-nodes-base.if", "typeVersion": 2.2,
         "position": [x + 250, y + 160],
         "parameters": {"conditions": {"options": {"typeValidation": "strict"}, "combinator": "and", "conditions": [{
             "leftValue": condition, "rightValue": "",
             "operator": {"type": "boolean", "operation": "true", "singleValue": True}}]}}},
        {"name": restore, "id": restore.lower().replace(" ", "-"), "type": "n8n-nodes-base.code", "typeVersion": 2,
         "position": [x + 500, y + 160],
         "parameters": {"mode": "runOnceForAllItems", "jsCode": "return $(" + json.dumps(trigger) + ").all();"}},
    ]
    connections = workflow["connections"]
    downstream = connections.get(trigger, {"main": [[]]})["main"][0]
    connections[trigger] = {"main": [[{"node": read, "type": "main", "index": 0}]]}
    connections[read] = {"main": [[{"node": check, "type": "main", "index": 0}]]}
    connections[check] = {"main": [[{"node": restore, "type": "main", "index": 0}]]
                          + ([[{"node": blocked, "type": "main", "index": 0}]] if blocked else [])}
    connections[restore] = {"main": [downstream]}
    return read


SOURCING = {
    "sourcing/workflow.json": ("Sourcing Request", ["draft", "send"]),
    "sourcing/follow-ups.json": ("Daily Review", ["draft", "send"]),
    "sourcing/verified-reply.json": ("Verified Supplier Reply", ["shadow", "draft", "send"]),
}

if __name__ == "__main__":
    root = Path(__file__).parent
    for path, (trigger, allowed) in SOURCING.items():
        workflow = json.loads((root / path).read_text())
        read = add_gate(workflow, trigger, allowed)
        for node in workflow["nodes"]:
            if node["parameters"].get("operation") == "send":
                node["parameters"]["sendTo"] = "={{ $('" + read + "').first().json.reviewer_email }}"
        (root / path).write_text(json.dumps(workflow, indent=2) + "\n")
        print("gated", path, file=sys.stderr)
