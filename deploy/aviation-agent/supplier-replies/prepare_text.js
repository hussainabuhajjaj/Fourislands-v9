// The supplier's own new text, sender and thread: our quoted RFQ below the reply must not be read as their offer.
const claim = $('Claim Supplier Replies').item.json;
const decode = data => Buffer.from(data, 'base64url').toString('utf8');
const body = (part, type) => part?.mimeType === type && part.body?.data
  ? decode(part.body.data)
  : (part?.parts ?? []).map(child => body(child, type)).filter(Boolean).join('\n');
// Some suppliers (Outlook with a logo) send HTML only: keep the line breaks, drop the tags.
const htmlText = html => html.replace(/<(style|script|head)\b[\s\S]*?<\/\1>/gi, '')
  .replace(/<br\s*\/?>|<\/(p|div|tr|li|h[1-6])>/gi, '\n').replace(/<[^>]*>/g, '')
  .replace(/&nbsp;/g, ' ').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'")
  .replace(/&amp;/g, '&').replace(/[ \t]+$/gm, '').replace(/\n{3,}/g, '\n\n');
const full = $json.payload ? body($json.payload, 'text/plain') || htmlText(body($json.payload, 'text/html')) : '';
const cut = full.search(/^(On .+wrote:|-{2,} ?Original Message|From: .+|El .+escribió:)\s*$/im);
const text = (cut >= 0 ? full.slice(0, cut) : full).split('\n').filter(line => !line.startsWith('>')).join('\n').trim().slice(0, 6000);
const from = ($json.payload?.headers ?? []).find(h => h.name?.toLowerCase() === 'from')?.value ?? '';
const sender = (from.match(/<([^<>\s]+@[^<>\s]+)>/)?.[1] ?? from).trim().toLowerCase();
return {json: {gmail_id: claim.gmail_id, thread_id: $json.threadId ?? null, sender, text,
  failure: !$json.payload ? 'gmail message unavailable' : !text ? 'empty reply' : null}};
