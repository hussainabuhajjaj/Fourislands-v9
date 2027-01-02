"""merge_workflow.py NEW EXISTING OUT: keep the live workflow's id and credential bindings, take nodes and connections from NEW."""
import json
import os
import sys

new_path, existing_path, out_path = sys.argv[1:4]
new = json.load(open(new_path))
existing = json.load(open(existing_path))
existing = existing[0] if isinstance(existing, list) else existing
by_name = {n["name"]: n for n in existing["nodes"]}
by_type = {}
for n in existing["nodes"]:
    if n.get("credentials"):
        by_type.setdefault(n["type"], n["credentials"])

# Nodes the n8n editor renamed on staging: repo name -> live name.
ALIASES = {"Notify Draft Reviewer": "Send a message", "Respond to Website": "Respond to Webhook",
           # New nodes that call Laravel with the credential "Price Buyer Quote" already uses.
           "Issue Buyer Quote": "Price Buyer Quote", "Record Quote Draft": "Price Buyer Quote", "Run Order Step": "Price Buyer Quote"}
missing, uncredentialed = [], []
for node in new["nodes"]:
    old = by_name.get(node["name"]) or by_name.get(ALIASES.get(node["name"], ""))
    if old and old["type"] != node["type"]:
        old = None  # a node replaced by another kind (Gmail trigger -> schedule) takes nothing from it
    if old and old.get("credentials"):
        node["credentials"] = old["credentials"]
    elif node["type"] == "n8n-nodes-base.postgres":
        node["credentials"] = by_type.get(node["type"])
    elif node["parameters"].get("nodeCredentialType"):
        # A new HTTP node (e.g. Search Gmail) reuses the credential its siblings of the same kind use.
        kind = node["parameters"]["nodeCredentialType"]
        node["credentials"] = next(({kind: c[kind]} for c in (n.get("credentials") or {} for n in existing["nodes"]) if kind in c), None)
    if old and old.get("webhookId"):
        node["webhookId"] = old["webhookId"]
    needs = node["type"] in ("n8n-nodes-base.postgres", "n8n-nodes-base.gmail", "n8n-nodes-base.gmailTrigger") or \
        node["parameters"].get("authentication") in ("predefinedCredentialType", "genericCredentialType", "headerAuth")
    if needs and not node.get("credentials"):
        # A node that is already uncredentialed in the live copy stays that way; new nodes must resolve one.
        (uncredentialed if old else missing).append(node["name"])

if missing and os.environ.get("ALLOW_UNCREDENTIALED") == "1" and not existing.get("active"):
    # Inactive copy that never had credentials: a gate without one fails closed if the copy is ever activated.
    uncredentialed += missing
    missing = []
if missing:
    sys.exit("missing credentials for: " + ", ".join(missing))
merged = dict(existing, nodes=new["nodes"], connections=new["connections"],
              settings={**existing.get("settings", {}), **new.get("settings", {})})
json.dump([merged], open(out_path, "w"))
print(f"{existing['id']} {existing['name']}: {len(existing['nodes'])} -> {len(new['nodes'])} nodes, credentials kept"
      + (" (still uncredentialed: " + ", ".join(uncredentialed) + ")" if uncredentialed else ""))
