"""Write the inactive n8n agent reports workflow to stdout: email each finished day, week and month report to the
operator, and record every failed Aviation workflow run (this workflow is their error workflow)."""
import json
from pathlib import Path

directory = Path(__file__).parent
nodes, connections = [], {}


def node(name, kind, version, parameters, **extra):
    nodes.append({"name": name, "id": name.lower().replace(" ", "-"), "type": "n8n-nodes-base." + kind,
                  "typeVersion": version, "position": [len(nodes) * 220, 0], "parameters": parameters, **extra})


def chain(*names):
    for start, end in zip(names, names[1:]):
        connections.setdefault(start, {"main": [[]]})["main"][0].append({"node": end, "type": "main", "index": 0})


# claim_agent_reports returns nothing while agents are paused or no reviewer address is set.
node("Every 15 Minutes", "scheduleTrigger", 1.2, {"rule": {"interval": [{"field": "minutes", "minutesInterval": 15}]}})
node("Claim Reports", "postgres", 2.6, {"operation": "executeQuery", "query": "SELECT * FROM aviation.claim_agent_reports()"})
node("Build Report Email", "code", 2, {"mode": "runOnceForEachItem", "jsCode": (directory / "build_email.js").read_text()})
# Sent, not drafted: the operator chose to receive reports by email (7 December 2026); the only recipient is their own address.
node("Send Report", "httpRequest", 4.2, {
    "method": "POST", "url": "https://gmail.googleapis.com/gmail/v1/users/me/messages/send",
    "authentication": "predefinedCredentialType", "nodeCredentialType": "gmailOAuth2",
    "sendBody": True, "specifyBody": "json", "jsonBody": "={{ JSON.stringify($json.message) }}"}, onError="continueRegularOutput")
node("Record Report", "postgres", 2.6, {"operation": "executeQuery",
     "query": "SELECT aviation.record_agent_report($1, $2::timestamptz, $3, $4) AS recorded",
     "options": {"queryReplacement": "={{ [$('Build Report Email').item.json.period, $('Build Report Email').item.json.period_end, "
                                      "$json.id ?? null, $json.error?.message ?? ($json.id ? null : 'not sent')] }}"}})
chain("Every 15 Minutes", "Claim Reports", "Build Report Email", "Send Report", "Record Report")

node("On Workflow Error", "errorTrigger", 1, {})
node("Record Error", "postgres", 2.6, {"operation": "executeQuery",
     "query": "SELECT aviation.record_agent_error($1, $2, $3, $4) AS id",
     "options": {"queryReplacement": "={{ [$json.workflow?.name ?? null, $json.execution?.lastNodeExecuted ?? null, "
                                      "$json.execution?.error?.message ?? null, $json.execution?.id == null ? null : String($json.execution.id)] }}"}})
chain("On Workflow Error", "Record Error")

workflow = {"name": "Aviation Agent Reports", "active": False, "nodes": nodes, "connections": connections,
            "settings": {"executionOrder": "v1", "saveDataErrorExecution": "all",
                         "saveDataSuccessExecution": "none", "saveManualExecutions": False}}
print(json.dumps(workflow, indent=2))
