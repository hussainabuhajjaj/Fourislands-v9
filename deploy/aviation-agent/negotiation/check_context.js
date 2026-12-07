// Keep only what the buyer wrote: the aircraft words and the target price must appear in the buyer's own text.
const mail = $('Prepare Context Text').item.json;
const choice = $json.choices?.[0];
if (mail.failure) return {json: {gmail_id: mail.gmail_id, facts: null, failure: mail.failure}};
let found;
try { found = JSON.parse(choice?.finish_reason === 'stop' ? choice.message?.content : ''); }
catch { return {json: {gmail_id: mail.gmail_id, facts: null, failure: 'context extraction failed'}}; }

const text = mail.text, squash = s => s.toLowerCase().replace(/\s+/g, ' ');
const written = text.replace(/(\d)[,\s](?=\d{3}\b)/g, '$1');
const plane = typeof found.aircraft === 'string' ? found.aircraft.trim() : '';
const aircraft = plane && plane.length <= 120 && squash(text).includes(squash(plane)) ? plane : null;
const digits = String(found.target_price ?? '').replace(/[,\s]/g, '');
const price = /^\d{1,14}(\.\d{1,4})?$/.test(digits)
  && new RegExp('(^|[^\\d.])' + digits.replace('.', '\\.') + '(?!\\.?\\d)').test(written) ? digits : null;
const code = typeof found.currency === 'string' ? found.currency.trim().toUpperCase() : '';
const symbols = {USD: /\bUSD\b|\$/i, EUR: /\bEUR\b|€/i, GBP: /\bGBP\b|£/i};
const currency = /^[A-Z]{3}$/.test(code) && (symbols[code] ?? new RegExp('\\b' + code + '\\b', 'i')).test(text) ? code : null;
const basis = found.price_basis === 'each' && /\b(each|ea|per unit|per piece|unit price)\b|\/ea\b/i.test(text) ? 'each'
  : found.price_basis === 'total' && /\b(total|for the lot|for both|for all)\b/i.test(text) ? 'total' : null;
return {json: {gmail_id: mail.gmail_id, failure: null,
  facts: {aircraft, target_price: price && currency ? price : null, currency: price && currency ? currency : null, price_basis: basis}}};
