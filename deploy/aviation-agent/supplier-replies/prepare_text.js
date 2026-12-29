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
// "$28.5k" is written out as "$28500", so the readers can copy the price and check it against the text (deal 16, 21 December).
const thousands = (all, sign, a, b) => (sign ?? '') + Math.round((a ?? b) * 1000);
const text = (cut >= 0 ? full.slice(0, cut) : full).split('\n').filter(line => !line.startsWith('>')).join('\n')
  .replace(/([$€£]\s?|\b(?:USD|EUR|GBP)\s?)(\d{1,6}(?:\.\d{1,3})?)k\b|(?<![\w.,-])(\d{1,6}(?:\.\d{1,3})?)k(?=\s?(?:USD|EUR|GBP)\b)/gi, thousands)
  .trim().slice(0, 6000);
const from = ($json.payload?.headers ?? []).find(h => h.name?.toLowerCase() === 'from')?.value ?? '';
const sender = (from.match(/<([^<>\s]+@[^<>\s]+)>/)?.[1] ?? from).trim().toLowerCase();
// For buyer orders (072): the attached PDF most likely to be the order, and whether Gmail verified the sender's domain.
const files = part => [...(part?.body?.attachmentId && (part.mimeType === 'application/pdf' || /\.pdf$/i.test(part.filename ?? '')) ? [part] : []),
  ...(part?.parts ?? []).flatMap(files)];
const pdfs = files($json.payload), pdf = pdfs.find(p => /order|\bPO\b|PO[-_ ]?\d/i.test(p.filename ?? '')) ?? pdfs[0];
const checked = ($json.payload?.headers ?? []).find(h => h.name?.toLowerCase() === 'authentication-results')?.value ?? '';
return {json: {gmail_id: claim.gmail_id, thread_id: $json.threadId ?? null, sender, text,
  attachment_id: pdf?.body.attachmentId ?? null, authenticated: /^mx\.google\.com;/i.test(checked.trim()) && /\bdmarc=pass\b/i.test(checked),
  failure: !$json.payload ? 'gmail message unavailable' : !text ? 'empty reply' : null}};
