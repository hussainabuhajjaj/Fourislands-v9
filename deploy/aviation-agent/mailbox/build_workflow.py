"""Write the inactive n8n mailbox organizer to stdout: every 5 minutes, link inbox mail to deals and label it."""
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


def code(name, file, mode="runOnceForEachItem", **extra):
    node(name, "code", 2, {"mode": mode, "jsCode": (directory / file).read_text()}, **extra)


def gmail(name, url, body=None, **extra):
    parameters = {"url": url, "authentication": "predefinedCredentialType", "nodeCredentialType": "gmailOAuth2"}
    if body:
        parameters.update(method="POST", sendBody=True, specifyBody="json", jsonBody=body)
    node(name, "httpRequest", 4.2, parameters, **extra)


def connect(source, target):
    connections.setdefault(source, {"main": [[]]})["main"][0].append({"node": target, "type": "main", "index": 0})


API = "https://gmail.googleapis.com/gmail/v1/users/me/"
node("Every 5 Minutes", "scheduleTrigger", 1.2, {"rule": {"interval": [{"field": "minutes", "minutesInterval": 5}]}})
# Intake owns label:Intake mail; everything else in the inbox from the last two weeks is sorted once.
gmail("Search Inbox", API + "messages?maxResults=25&q=" + "in%3Ainbox%20-label%3AFI-Sorted%20-label%3AIntake%20newer_than%3A14d")
node("Split Messages", "code", 2, {"mode": "runOnceForAllItems",
     "jsCode": "return ($json.messages ?? []).map(message => ({json: {id: message.id}}));"})
gmail("Get Message", "={{ '" + API + "messages/' + encodeURIComponent($json.id)"
      " + '?format=metadata&metadataHeaders=From&metadataHeaders=Subject&metadataHeaders=List-Unsubscribe' }}")
code("Read Headers", "read_headers.js")
node("Link to Deal", "postgres", 2.6, {"operation": "executeQuery",
     "query": "SELECT * FROM aviation.link_mailbox_message($1, $2, $3, $4, nullif($5, '')::timestamptz)",
     "options": {"queryReplacement": "={{ [$json.id, $json.thread, $json.sender, $json.subject, $json.received || ''] }}"}})
code("Plan Labels", "plan_labels.js")
gmail("Existing Labels", API + "labels", executeOnce=True)
code("Missing Labels", "missing_labels.js", "runOnceForAllItems")
# A label created meanwhile (409) or the empty placeholder item fails harmlessly; the next list is the truth.
gmail("Create Label", API + "labels",
      "={{ JSON.stringify({ name: $json.name, labelListVisibility: 'labelShow', messageListVisibility: 'show' }) }}",
      onError="continueRegularOutput")
gmail("Labels After Create", API + "labels", executeOnce=True)
code("Build Modifications", "build_modifications.js", "runOnceForAllItems")
gmail("Modify Message", "={{ '" + API + "messages/' + encodeURIComponent($json.id) + '/modify' }}",
      "={{ JSON.stringify($json.body) }}")

chain = ["Every 5 Minutes", "Search Inbox", "Split Messages", "Get Message", "Read Headers", "Link to Deal", "Plan Labels",
         "Existing Labels", "Missing Labels", "Create Label", "Labels After Create", "Build Modifications", "Modify Message"]
for start, end in zip(chain, chain[1:]):
    connect(start, end)

workflow = {"name": "Aviation Mailbox Organizer", "active": False, "nodes": nodes, "connections": connections,
            "settings": {"executionOrder": "v1", "saveDataErrorExecution": "all",
                         "saveDataSuccessExecution": "none", "saveManualExecutions": False}}
# Labelling changes the mailbox, so it runs only in draft and send mode.
add_gate(workflow, "Every 5 Minutes", ["draft", "send"])
print(json.dumps(workflow, indent=2))
