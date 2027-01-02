"""Write the inactive n8n sender workflow to stdout: every minute, send approved Gmail drafts in send mode."""
import json
from pathlib import Path

directory = Path(__file__).parent
nodes, connections = [], {}


def node(name, kind, version, parameters, **extra):
    nodes.append({"name": name, "id": name.lower().replace(" ", "-"), "type": "n8n-nodes-base." + kind,
                  "typeVersion": version, "position": [len(nodes) * 220, 0], "parameters": parameters, **extra})


def sql(name, query, replacement=None):
    options = {"queryReplacement": replacement} if replacement else {}
    node(name, "postgres", 2.6, {"operation": "executeQuery", "query": query, "options": options})


def gmail(name, url, body=None):
    parameters = {"url": url, "authentication": "predefinedCredentialType", "nodeCredentialType": "gmailOAuth2"}
    if body:
        parameters.update(method="POST", sendBody=True, specifyBody="json", jsonBody=body)
    # Gmail errors (a draft already sent or deleted) flow on as data so they are recorded, not lost.
    node(name, "httpRequest", 4.2, parameters, onError="continueRegularOutput")


def connect(source, target, output=0):
    branches = connections.setdefault(source, {"main": []})["main"]
    while len(branches) <= output:
        branches.append([])
    branches[output].append({"node": target, "type": "main", "index": 0})


node("Every Minute", "scheduleTrigger", 1.2, {"rule": {"interval": [{"field": "minutes", "minutesInterval": 1}]}})
sql("Claim Approved Sends", "SELECT * FROM aviation.claim_approved_sends(10)")
gmail("Get Draft", "={{ 'https://gmail.googleapis.com/gmail/v1/users/me/drafts/' + encodeURIComponent($json.gmail_draft_id)"
      " + '?format=metadata&metadataHeaders=To&metadataHeaders=Cc&metadataHeaders=Bcc' }}")
node("Read Recipients", "code", 2, {"mode": "runOnceForEachItem", "jsCode": (directory / "recipients.js").read_text()})
sql("Check Recipients", "SELECT aviation.send_recipients_allowed($1::text[]) AS allowed",
    "={{ ['{' + $json.addresses.join(',') + '}'] }}")
node("Allowed", "if", 2.2, {"conditions": {"options": {"typeValidation": "strict"}, "combinator": "and", "conditions": [{
    "leftValue": "={{ $('Read Recipients').item.json.failure === null && $json.allowed === true }}", "rightValue": "",
    "operator": {"type": "boolean", "operation": "true", "singleValue": True}}]}})
gmail("Send Draft", "https://gmail.googleapis.com/gmail/v1/users/me/drafts/send",
      "={{ JSON.stringify({ id: $('Read Recipients').item.json.draft }) }}")
sql("Record Sent", "SELECT aviation.record_approval_send($1::bigint, $2, $3) AS id",
    "={{ [$('Read Recipients').item.json.id, $json.id || null, $json.id ? null"
    " : 'gmail send failed: ' + String($json.error?.message ?? $json.error ?? 'unknown').slice(0, 200)] }}")
sql("Record Blocked", "SELECT aviation.record_approval_send($1::bigint, NULL, $2) AS id",
    "={{ [$('Read Recipients').item.json.id, $('Read Recipients').item.json.failure ?? 'recipient not allowlisted'] }}")

for start, end, branch in [("Every Minute", "Claim Approved Sends", 0), ("Claim Approved Sends", "Get Draft", 0),
                           ("Get Draft", "Read Recipients", 0), ("Read Recipients", "Check Recipients", 0),
                           ("Check Recipients", "Allowed", 0), ("Allowed", "Send Draft", 0), ("Allowed", "Record Blocked", 1),
                           ("Send Draft", "Record Sent", 0)]:
    connect(start, end, branch)

# Cleanup: a rejected approval's Gmail draft is deleted so it cannot be sent by mistake or clutter the thread.
node("Every 15 Minutes (Cleanup)", "scheduleTrigger", 1.2, {"rule": {"interval": [{"field": "minutes", "minutesInterval": 15}]}})
sql("Claim Rejected Drafts", "SELECT * FROM aviation.claim_rejected_drafts(10)")
node("Delete Draft", "httpRequest", 4.2, {
    "method": "DELETE", "url": "={{ 'https://gmail.googleapis.com/gmail/v1/users/me/drafts/' + encodeURIComponent($json.gmail_draft_id) }}",
    "authentication": "predefinedCredentialType", "nodeCredentialType": "gmailOAuth2",
    "options": {"response": {"response": {"fullResponse": True}}}}, onError="continueRegularOutput")
sql("Record Cleanup", "SELECT aviation.record_draft_cleanup($1::bigint, $2::integer) AS outcome",
    "={{ [$('Claim Rejected Drafts').item.json.id, $json.statusCode ?? Number(String($json.error?.httpCode ?? "
    "$json.error?.message ?? '').match(/\\d{3}/)?.[0] ?? 0)] }}")
for start, end in [("Every 15 Minutes (Cleanup)", "Claim Rejected Drafts"), ("Claim Rejected Drafts", "Delete Draft"),
                   ("Delete Draft", "Record Cleanup")]:
    connect(start, end)

print(json.dumps({"name": "Aviation Send Approved Messages", "active": False, "nodes": nodes, "connections": connections,
                  "settings": {"executionOrder": "v1", "saveDataErrorExecution": "all",
                               "saveDataSuccessExecution": "none", "saveManualExecutions": False}}, indent=2))
