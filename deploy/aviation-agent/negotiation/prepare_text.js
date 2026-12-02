// The buyer's own new text only: our quoted email (with our price) below the reply must not be read as their offer.
const claim = $('Claim Buyer Replies').item.json;
const plain = part => part?.mimeType === 'text/plain' && part.body?.data
  ? Buffer.from(part.body.data, 'base64url').toString('utf8')
  : (part?.parts ?? []).map(plain).filter(Boolean).join('\n');
const full = $json.payload ? plain($json.payload) : '';
const cut = full.search(/^(On .+wrote:|-{2,} ?Original Message|From: .+|El .+escribió:)\s*$/im);
const text = (cut >= 0 ? full.slice(0, cut) : full).split('\n').filter(line => !line.startsWith('>')).join('\n').trim().slice(0, 4000);
return {json: {gmail_id: claim.gmail_id, currency: claim.currency, quoted_price: claim.quoted_price, text,
  failure: $json.payload ? null : 'gmail message unavailable'}};
