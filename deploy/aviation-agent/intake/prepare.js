// n8n Code node. This file is embedded by build_workflow.py.
const input = $json;
const website = input.body && !input.payload;
const categories = ['buy_request', 'supplier_quote', 'po_order', 'shipping', 'other', 'needs_review'];
const schema = {
  type: 'object', additionalProperties: false,
  required: ['category', 'confidence', 'language', 'aog', 'parts'],
  properties: {
    category: { type: 'string', enum: categories },
    confidence: { type: 'number', minimum: 0, maximum: 1 },
    language: { type: 'string', enum: ['en', 'es', 'other'] },
    aog: { type: 'boolean' },
    parts: {
      type: 'array', items: {
        type: 'object', additionalProperties: false,
        required: ['part_number', 'quantity', 'condition', 'certs_required'],
        properties: {
          part_number: { type: ['string', 'null'] },
          quantity: { type: ['integer', 'null'], minimum: 1, maximum: 2147483647 },
          condition: { type: ['string', 'null'] },
          certs_required: { type: 'array', items: { type: 'string' } },
        },
      },
    },
  },
};
const review = { category: 'needs_review', confidence: 0, language: 'other', aog: false, parts: [] };
if (website) {
  const body = input.body;
  if (typeof body.request_id !== 'string' || !/^[A-Za-z0-9_-]{1,100}$/.test(body.request_id)) {
    throw new Error('A stable request_id is required');
  }
  const part = {
    part_number: typeof body.part_number === 'string' ? body.part_number.slice(0, 160) : null,
    quantity: Number.isInteger(body.quantity) && body.quantity > 0 && body.quantity <= 2147483647 ? body.quantity : null,
    condition: typeof body.condition === 'string' ? body.condition.trim().slice(0, 120) : null,
    certs_required: Array.isArray(body.certs_required) ? body.certs_required.filter(v => typeof v === 'string').slice(0, 20) : [],
  };
  return { json: { source: 'website', id: body.request_id, thread: null,
    sender: typeof body.email === 'string' ? body.email.trim().slice(0, 254) : '',
    classification: { category: 'buy_request', confidence: 1, language: body.language === 'es' ? 'es' : 'en', aog: body.aog === true, parts: [part] },
  } };
}

const header = name => input.payload.headers.find(h => h.name.toLowerCase() === name)?.value ?? '';
const from = header('from').trim();
const sender = (from.match(/<([^<>]+)>$/)?.[1] ?? from).trim();
function plain(part) {
  if (part.filename) return '';
  if (part.mimeType === 'text/plain' && part.body?.data) return Buffer.from(part.body.data, 'base64url').toString('utf8');
  return (part.parts ?? []).map(plain).filter(Boolean).join('\n');
}
const body = plain(input.payload).slice(0, 16000);
const event = { source: 'gmail', id: input.id, thread: input.threadId, sender,
  subject: header('subject').replace(/[\r\n]/g, ' ').slice(0, 250), messageId: header('message-id') };
if (!body) return { json: { ...event, classification: review } };
const marketplace = sender.toLowerCase().endsWith('@stockmarket.aero')
  || sender.toLowerCase().endsWith('.stockmarket.aero')
  || /Looking for Part Number:/.test(body) && /Parts Wanted/.test(body);
if (marketplace) {
  const parts = body.split(/(?=Looking for Part Number:)/i).flatMap(block => {
    const part = block.match(/^Looking for Part Number:\s*([^\s]+)\s+Description:/i);
    if (!part) return [];
    const quantity = block.match(/\bQuantity(?: needed)?:[ \t]*(\d+)(?=[ \t]*(?:\r?\n|$))/i);
    const condition = block.match(/(?:Any available Condition and Capability Code|Condition\/Capability Code):[ \t]*([^\r\n]+)/i);
    const value = quantity ? Number(quantity[1]) : null;
    // "Parts Wanted <category> <buyer company>"; the category is dropped when it is a known one.
    const wanted = block.match(/^Parts Wanted[ \t]+(.+)$/im)?.[1].trim() ?? '';
    const company = wanted.replace(/^(?:(?:Air ?Frame|Engine|Avionics|APU|Landing Gear|Rotable|Consumable|Expendable|Hardware|Component)s?(?: Parts)?|Other)[ \t]+/i, '');
    return [{
      part_number: part[1], quantity: value > 0 && value <= 2147483647 ? value : null,
      condition: condition?.[1]?.trim() ?? null, certs_required: [], buyer_company: company.slice(0, 150) || null,
    }];
  });
  return { json: { ...event, classification: { ...review, language: 'en', marketplace: 'stockmarket', parts } } };
}
return { json: { ...event, schema, body } };
