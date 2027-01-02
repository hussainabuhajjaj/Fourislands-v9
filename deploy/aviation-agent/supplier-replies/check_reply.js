// Keep only what the supplier actually wrote: every number, code and certificate the model returns must appear in the
// supplier's text, otherwise it is dropped and the offer is flagged in SQL for the operator.
const mail = $('Prepare Text').item.json;
const base = {gmail_id: mail.gmail_id, thread_id: mail.thread_id, sender: mail.sender};
const choice = $json.choices?.[0];
if (mail.failure) return {json: {...base, reply: null, failure: mail.failure}};
if (choice?.finish_reason !== 'stop' || !choice.message?.content) return {json: {...base, reply: null, failure: 'reply extraction failed'}};
let found;
try { found = JSON.parse(choice.message.content); } catch { return {json: {...base, reply: null, failure: 'reply extraction failed'}}; }

const text = mail.text, lower = text.toLowerCase();
const written = text.replace(/(\d)[,\s](?=\d{3}\b)/g, '$1');
const number = (value, pattern) => {
  const digits = String(value ?? '').replace(/[,\s]/g, '');
  return pattern.test(digits) && new RegExp('(^|[^\\d.])' + digits.replace('.', '\\.') + '(?!\\.?\\d|k\\b)', 'i').test(written) ? digits : null;
};
const count = value => { const n = number(value, /^[1-9]\d{0,8}$/); return n === null ? null : Number(n); };
const said = pattern => pattern.test(text);

const price = number(found.unit_price, /^\d{1,12}(\.\d{1,4})?$/);
// A price the supplier wrote but we could not verify: SQL then never completes the earlier offer with its old price (078).
const unread = price === null && /\d/.test(found.unit_price ?? '') ? String(found.unit_price).trim().slice(0, 40) : null;
const code = typeof found.currency === 'string' ? found.currency.trim().toUpperCase() : '';
const symbols = {USD: /\bUSD\b|\$/i, EUR: /\bEUR\b|€/i, GBP: /\bGBP\b|£/i};
const currency = /^[A-Z]{3}$/.test(code) && (symbols[code] ?? new RegExp('\\b' + code + '\\b', 'i')).test(text) ? code : null;
const basis = found.price_basis === 'each' && said(/\b(each|ea|per unit|per piece|unit price)\b|\/ea\b/i) ? 'each'
  : found.price_basis === 'total' && said(/\b(total|for the lot|for both|for all)\b/i) ? 'total' : null;
const conditionWords = {NE: /\bNE\b|\bnew\b/i, NS: /\bNS\b|new surplus/i, OH: /\bOH\b|overhaul/i, SV: /\bSV\b|serviceable/i, AR: /\bAR\b|as removed/i};
const condition = conditionWords[found.condition]?.test(text) ? found.condition : null;
const certificates = (Array.isArray(found.certificates) ? found.certificates : [])
  .map(c => String(c).trim()).filter(c => c && c.length <= 60 && lower.includes(c.toLowerCase())).slice(0, 10);
// A time in days from the phrase the supplier wrote, longest when a range ("60-90 days" -> 90, "3 weeks" -> 21, "1 month" -> 30).
const days = phrase => {
  phrase = typeof phrase === 'string' ? phrase.trim() : '';
  if (!phrase || !lower.includes(phrase.toLowerCase())) return null;
  const unit = /week/i.test(phrase) ? 7 : /day/i.test(phrase) ? 1 : /month/i.test(phrase) ? 30 : null;
  const numbers = (phrase.match(/\d{1,3}/g) ?? []).map(Number);
  return unit && numbers.length ? Math.max(...numbers) * unit : null;
};
const leadDays = days(found.lead_time);
const outcome = ['quote', 'final_offer', 'declined', 'question', 'other'].includes(found.outcome) ? found.outcome : 'other';
// A question counts only with the supplier's own words, and those words must be about its topic.
const topicWords = {condition: /\b(NE|NS|OH|SV|AR|new|surplus|used|overhauled?|serviceable|condition)\b/i,
  quantity: /\b(qty|quantity|quantities|how many|pcs|pieces|units|moq)\b/i,
  certificates: /\b(certs?|certificates?|certification|8130|easa|form 1|trace|traceability|coc|c of c|documents?|documentation)\b/i,
  aircraft: /\b(aircraft|airframe|a\/c|tail|registration|msn|serial|engine|application|fitted|installed)\b/i,
  part_number: /\b(part number|part no|p\/n|pn|which part)\b/i, other: /\S/};
const flat = value => String(value ?? '').replace(/\s+/g, ' ').trim().toLowerCase();
const asked = (Array.isArray(found.questions) ? found.questions : [])
  .filter(q => topicWords[q?.topic]?.test(q.quote ?? '') && flat(text).includes(flat(q.quote)));
// "other" beside a known topic for the same words is the same question.
const questions = [...new Set(asked.filter(q => q.topic !== 'other'
  || !asked.some(k => k.topic !== 'other' && flat(k.quote) === flat(q.quote))).map(q => q.topic))];
// StockMarket's REPAIR, OVHL and EXCHANGE codes are services, not stock: with "exchange" or "repair" in its note, an offer
// is never quoted to the buyer without the operator (071).
const service = said(/\bexchange\b(?! rate)|\bOVHL\b|\bcore (charge|deposit|return|value)|\b(repair|overhaul)(ing)? (your|capab|service|price|cost|quote|only)|\bcapabilit/i)
  ? 'May be a repair or exchange offer, not a sale: check the email.' : null;
const note = typeof found.note === 'string' ? found.note.trim() : '';
const reply = {
  outcome, decline: outcome === 'declined' && ['no_stock', 'will_not_quote'].includes(found.decline) ? found.decline : null,
  price, currency, price_basis: basis, condition, certificates, lead_time_days: leadDays,
  valid_days: days(found.validity),
  quantity_available: count(found.quantity_available), moq: count(found.moq),
  questions,
  note: [service, note].filter(Boolean).join(' ').slice(0, 300) || null,
  price_unread: unread,
  // Shown to the operator when the reply is flagged without a note (087).
  opening: text.replace(/\s+/g, ' ').trim().slice(0, 200),
};
return {json: {...base, reply, failure: null}};
