// n8n Code node, run once for each item. Embedded by build_workflow.py.
// Reads To/Cc/Bcc from a Gmail draft fetched with format=metadata; a missing draft means it was already sent or deleted.
const claim = $('Claim Approved Sends').item.json;
const headers = $json.message?.payload?.headers;
if (!Array.isArray(headers)) {
  return {json: {id: claim.id, draft: claim.gmail_draft_id, addresses: [], failure: 'draft not found or already sent'}};
}
const raw = headers.filter(header => /^(to|cc|bcc)$/i.test(header.name)).map(header => header.value).join(',');
const addresses = [...raw.matchAll(/<([^<>\s]+)>|([^\s<>,;"]+@[^\s<>,;"]+)/g)].map(match => (match[1] || match[2]).toLowerCase());
const valid = addresses.length > 0 && addresses.every(address => /^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}$/.test(address));
return {json: {id: claim.id, draft: claim.gmail_draft_id, addresses: valid ? addresses : [], failure: valid ? null : 'draft has no valid recipient'}};
