// The supplier's own new text, sender and thread: our quoted RFQ below the reply must not be read as their offer.
const claim = $('Claim Supplier Replies').item.json;
const plain = part => part?.mimeType === 'text/plain' && part.body?.data
  ? Buffer.from(part.body.data, 'base64url').toString('utf8')
  : (part?.parts ?? []).map(plain).filter(Boolean).join('\n');
const full = $json.payload ? plain($json.payload) : '';
const cut = full.search(/^(On .+wrote:|-{2,} ?Original Message|From: .+|El .+escribió:)\s*$/im);
const text = (cut >= 0 ? full.slice(0, cut) : full).split('\n').filter(line => !line.startsWith('>')).join('\n').trim().slice(0, 6000);
const from = ($json.payload?.headers ?? []).find(h => h.name?.toLowerCase() === 'from')?.value ?? '';
const sender = (from.match(/<([^<>\s]+@[^<>\s]+)>/)?.[1] ?? from).trim().toLowerCase();
return {json: {gmail_id: claim.gmail_id, thread_id: $json.threadId ?? null, sender, text,
  failure: !$json.payload ? 'gmail message unavailable' : !text ? 'empty reply' : null}};
