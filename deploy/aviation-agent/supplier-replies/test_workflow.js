const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const read = name => fs.readFileSync(path.join(__dirname, name), 'utf8');
const workflow = JSON.parse(read('workflow.json'));
const next = name => workflow.connections[name].main[0].map(link => link.node);

assert.equal(workflow.active, false);
const allowed = new Function('$json', 'return ' + workflow.nodes.find(n => n.name === 'Agents Allowed')
  .parameters.conditions.conditions[0].leftValue.slice(3, -2));
assert.deepEqual(['paused', 'shadow', 'draft', 'send'].map(mode => allowed({mode})), [false, false, true, true]);
assert.deepEqual(next('Restore Trigger Input'), ['Claim Supplier Replies']);
assert.deepEqual(next('Check Reply'), ['Record Reply']);
assert.deepEqual(workflow.nodes.filter(n => /drafts|\/send|modify/.test(n.parameters.url ?? '')).map(n => n.name),
  ['Create Follow-up Draft', 'Create Chase Draft', 'Create Quote Draft', 'Create Order Draft'], 'only drafts, never sends');
assert.deepEqual(next('Approved Quotes Restore Trigger Input'), ['Claim Approved Quotes']);
assert.deepEqual(next('Issue Buyer Quote'), ['Require New Quote Email']);
assert.deepEqual(next('Chases Restore Trigger Input'), ['Claim Chases']);
assert.deepEqual(next('Buyer Quotes Restore Trigger Input'), ['Claim Buyer Quotes']);
assert.deepEqual(next('Follow-ups Restore Trigger Input'), ['Claim Follow-ups']);
assert.deepEqual(next('Create Follow-up Draft'), ['Record Follow-up Draft']);
// n8n ends an expression at the first "}}": the request body may hold only its own opening and closing pair.
const extract = workflow.nodes.find(n => n.name === 'Extract Reply').parameters.jsonBody;
assert.equal(extract.split('}}').length, 2);
assert.equal(extract.split('{{').length, 2);
const request = JSON.parse(new Function('$json', 'return ' + extract.trim().slice(3, -2))({text: 'USD 100 each'}));
assert.equal(request.response_format.json_schema.name, 'supplier_reply');
assert.equal(request.response_format.json_schema.strict, true);
const record = workflow.nodes.find(n => n.name === 'Record Reply').parameters.options.queryReplacement;
const args = new Function('$json', 'return ' + record.slice(3, -2));
assert.deepEqual(args({gmail_id: 'g', thread_id: 't', sender: 's', reply: null, failure: 'x'}), ['g', 't', 's', null, 'x']);

// The reply as Multiflight sent it, with our RFQ quoted below.
const body = 'Hello,\r\n\r\nWe can quote this at $8695.00, ETA 60-90 days, however please supply aircraft details to confirm '
  + 'or should you require this sooner.\r\n\r\nRegards,\r\n\r\nOn Sat, 5 Dec 2026 at 01:36, Sales <sales@example.test> wrote:\r\n'
  + '> Please quote price and availability for the following:\r\n> Quantity: 2\r\n> Required certificates: 8130-3\r\n';
const message = {threadId: 'thread-1', payload: {mimeType: 'multipart/alternative',
  headers: [{name: 'From', value: 'Stores <Dept.Stores@Multiflight.example>'}],
  parts: [{mimeType: 'text/plain', body: {data: Buffer.from(body).toString('base64url')}}]}};
const prepare = msg => new Function('$json', '$', read('prepare_text.js'))(msg,
  () => ({item: {json: {gmail_id: 'g1', deal_id: 10}}})).json;
const mail = prepare(message);
assert.equal(mail.sender, 'dept.stores@multiflight.example');
assert.equal(mail.thread_id, 'thread-1');
assert.ok(mail.text.endsWith('Regards,') && !mail.text.includes('8130-3'), 'quoted RFQ is cut');
assert.equal(mail.failure, null);
assert.equal(prepare({error: {message: 'not found'}}).failure, 'gmail message unavailable');
const html = '<html><head><style>p{margin:0}</style></head><body><p>Hello,</p><p>We can quote this at $8695.00, ETA 60-90 days.'
  + '</p><p>Regards,</p><div id="divRplyFwdMsg"><b>From:</b> Sales &lt;sales@example.test&gt;<br><b>Sent:</b> Saturday</div>'
  + '<p>Required certificates: 8130-3</p></body></html>';
const htmlOnly = prepare({threadId: 't', payload: {mimeType: 'multipart/related', headers: message.payload.headers, parts: [
  {mimeType: 'text/html', body: {data: Buffer.from(html).toString('base64url')}},
  {mimeType: 'image/png', body: {attachmentId: 'logo'}}]}});
assert.equal(htmlOnly.text, 'Hello,\nWe can quote this at $8695.00, ETA 60-90 days.\nRegards,', 'HTML-only reply is read, quote cut');
assert.equal(htmlOnly.failure, null);

const check = (content, text = mail.text) => new Function('$json', '$', read('check_reply.js'))(
  {choices: [{finish_reason: 'stop', message: {content: JSON.stringify(content)}}]},
  () => ({item: {json: {...mail, text}}})).json;
const multiflight = {outcome: 'quote', decline: null, unit_price: '8695.00', currency: 'USD', price_basis: null,
  condition: null, certificates: [], lead_time: '60-90 days', validity: null, quantity_available: null, moq: null,
  note: 'Asks for aircraft details to confirm, or if needed sooner.'};
const read1 = check(multiflight);
assert.deepEqual(read1.reply, {outcome: 'quote', decline: null, price: '8695.00', currency: 'USD', price_basis: null,
  condition: null, certificates: [], lead_time_days: 90, valid_days: null, quantity_available: null, moq: null,
  questions: [], note: 'Asks for aircraft details to confirm, or if needed sooner.', price_unread: null,
  opening: mail.text.replace(/\s+/g, ' ').slice(0, 200)});
assert.equal(read1.sender, 'dept.stores@multiflight.example');

// Anything the supplier did not write is dropped: invented price, condition, certificate, basis, quantity, currency.
const invented = check({...multiflight, unit_price: '8000', condition: 'NE', certificates: ['8130-3'], price_basis: 'each',
  quantity_available: 2, currency: 'EUR', lead_time: '30 days'}).reply;
assert.deepEqual([invented.price, invented.condition, invented.certificates, invented.price_basis, invented.quantity_available,
  invented.currency, invented.lead_time_days], [null, null, [], null, null, null, null]);
const full = check({...multiflight, unit_price: '4,100.00', condition: 'OH', certificates: ['FAA 8130-3'], price_basis: 'each',
  quantity_available: 2, lead_time: '3 weeks', currency: 'usd'},
  'Overhauled, USD 4,100.00 each, 2 in stock, FAA 8130-3 included, ships in 3 weeks.').reply;
assert.deepEqual([full.price, full.condition, full.certificates, full.price_basis, full.quantity_available, full.currency,
  full.lead_time_days], ['4100.00', 'OH', ['FAA 8130-3'], 'each', 2, 'USD', 21]);
assert.deepEqual(check({...multiflight, outcome: 'declined', decline: 'no_stock', unit_price: null}, 'Sorry, no stock.').reply.decline, 'no_stock');
assert.equal(check({...multiflight, outcome: 'final_offer', unit_price: null}, 'The price already quoted will be our final offer.').reply.outcome,
  'final_offer', 'a final price is passed on, not dropped to other');

// Multiflight's answer to our follow-up: terms without the price, kept for SQL to complete the earlier offer.
const clarified = check({...multiflight, outcome: 'other', unit_price: null, currency: null, price_basis: 'each', condition: 'NE',
  certificates: ['8130-3'], lead_time: null, validity: '30 days', note: null},
  'Hello,\nThis is price each, New condition, with 8130-3 quote valid for 30 days.\nRegards,').reply;
assert.deepEqual([clarified.price, clarified.price_basis, clarified.condition, clarified.certificates, clarified.valid_days],
  [null, 'each', 'NE', ['8130-3'], 30]);
// Andrew's one question, with every topic claimed for it as the model first did on staging.
const ne = 'Are you also considering NE or are you looking specifically for NS parts?';
const topics = (text, ...questions) => check({...multiflight, outcome: 'question', unit_price: null, questions}, text).reply.questions;
const all = ['part_number', 'condition', 'quantity', 'certificates', 'aircraft', 'other', 'bank_details'];
assert.deepEqual(topics('We have partial QTY in-stock. Will quote you soon.\n' + ne.replace('or are', 'or\nare'),
  ...all.map(topic => ({topic, quote: ne}))), ['condition'], 'one question, one topic');
assert.deepEqual(topics('We have stock.', {topic: 'condition', quote: ne}), [], 'words the supplier did not write');
assert.deepEqual(topics('Is NE ok? Who is the end user?', {topic: 'condition', quote: 'Is NE ok?'}, {topic: 'other', quote: 'Who is the end user?'}),
  ['condition', 'other']);
assert.equal(check({...multiflight, validity: '30 days'}).reply.valid_days, null, 'validity not written is dropped');

// Deal 16, 21 December: a price in thousands. Part numbers are left alone.
const plainMail = text => prepare({threadId: 't', payload: {mimeType: 'text/plain', headers: [], body: {data: Buffer.from(text).toString('base64url')}}}).text;
const austin = plainMail("Note, we found you a better price in an OH unit; it's priced at $28.5k");
assert.ok(austin.endsWith('priced at $28500'), austin);
assert.deepEqual(['USD 9k', '12.25k EUR', 'P/N 5080-12K USD 40', 'MS21140K'].map(plainMail), ['USD 9000', '12250 EUR', 'P/N 5080-12K USD 40', 'MS21140K']);
const oh = {...multiflight, unit_price: '28500', condition: 'OH', lead_time: null, note: null};
assert.deepEqual([check(oh, austin).reply.price, check(oh, austin).reply.condition, check(oh, austin).reply.price_unread], ['28500', 'OH', null]);
const bare = check({...oh, unit_price: '28.5'}, 'OH unit for 28.5k').reply;
assert.deepEqual([bare.price, bare.price_unread], [null, '28.5'], 'thousands are never read as the bare number');
assert.equal(clarified.price_unread, null, 'no price written is still a clarification');
// Services are not stock: the note keeps the offer with the operator (071 looks for these words).
const services = ['Exchange price $5000 plus core charge', 'We can overhaul your unit for $5000', 'OVHL, REPAIR $5000'];
for (const text of services) assert.match(check({...oh, unit_price: '5000'}, text).reply.note ?? '', /exchange/, text);
assert.equal(check({...oh, unit_price: '5000'}, 'Overhauled unit, $5000 each, tag from repair station').reply.note, null, 'an overhauled unit is a sale');

const failed = new Function('$json', '$', read('check_reply.js'))({error: {message: 'rate limit'}},
  () => ({item: {json: mail}})).json;
assert.deepEqual([failed.reply, failed.failure], [null, 'reply extraction failed']);

// The follow-up goes to whoever wrote, in the same thread, with the body SQL wrote.
const followUp = headers => new Function('$json', '$', read('build_follow_up.js'))({threadId: 'thread-1', payload: {headers}},
  () => ({item: {json: {gmail_id: 'g1', body: 'Hello,\nPlease let us know your best price.'}}})).json;
const drafted = followUp([{name: 'From', value: 'Stores <dept.stores@multiflight.example>'},
  {name: 'Subject', value: 'RFQ 10 - 1221235-17'}, {name: 'Message-ID', value: '<abc@mail>'}]);
const mime = Buffer.from(drafted.draft.message.raw, 'base64url').toString();
assert.equal(drafted.draft.message.threadId, 'thread-1');
assert.match(mime, /^To: dept\.stores@multiflight\.example\r\n/);
assert.match(mime, /In-Reply-To: <abc@mail>\r\nReferences: <abc@mail>\r\n/);
assert.ok(mime.includes('=?UTF-8?B?' + Buffer.from('Re: RFQ 10 - 1221235-17').toString('base64') + '?='));
assert.ok(mime.endsWith(Buffer.from('Hello,\nPlease let us know your best price.').toString('base64')));
assert.equal(followUp([{name: 'From', value: 'not an address'}]).draft, null, 'no draft without a reply address');
const recordDraft = new Function('$json', '$', 'return ' + workflow.nodes.find(n => n.name === 'Record Follow-up Draft')
  .parameters.options.queryReplacement.slice(3, -2));
assert.deepEqual(recordDraft({id: 'r-1'}, () => ({item: {json: {gmail_id: 'g1'}}})), ['g1', 'r-1']);

// A chase goes to the RFQ's supplier (not to us, who wrote the RFQ), in our RFQ's thread.
const chaseCode = workflow.nodes.find(n => n.name === 'Build Chase').parameters.jsCode;
const chased = new Function('$json', '$', chaseCode)({threadId: 'rfq-thread', payload: {headers: [
  {name: 'From', value: 'Sales <sales@fourislands.example>'}, {name: 'Subject', value: 'RFQ 11 - 1221235-17'},
  {name: 'Message-ID', value: '<rfq@mail>'}]}},
  name => { assert.equal(name, 'Claim Chases');
    return {item: {json: {rfq_id: 11, supplier_email: 'sales@baspartsales.example', body: 'Hello,\nFollowing up.'}}}; }).json;
assert.equal(chased.rfq_id, 11);
const chaseMime = Buffer.from(chased.draft.message.raw, 'base64url').toString();
assert.match(chaseMime, /^To: sales@baspartsales\.example\r\n/);
assert.match(chaseMime, /In-Reply-To: <rfq@mail>\r\n/);
assert.equal(chased.draft.message.threadId, 'rfq-thread');

// The buyer quote request matches Laravel's strict validation: numbers, not the strings Postgres returns for bigint.
const priceBody = workflow.nodes.find(n => n.name === 'Price Buyer Quote').parameters.jsonBody;
assert.equal(priceBody.split('}}').length, 2);
assert.deepEqual(JSON.parse(new Function('$json', 'return ' + priceBody.slice(3, -2))(
  {deal_id: '10', supplier_quote_id: '2', request_key: 'auto-offer-2', quote_currency: 'USD', currency_places: 2})),
  {deal_id: 10, supplier_quote_id: 2, request_key: 'auto-offer-2', quote_currency: 'USD', currency_places: 2});
const recordQuote = new Function('$json', '$', 'return ' + workflow.nodes.find(n => n.name === 'Record Buyer Quote')
  .parameters.options.queryReplacement.slice(3, -2));
const claimQuote = () => ({item: {json: {supplier_quote_id: '2'}}});
assert.deepEqual(recordQuote({id: 7}, claimQuote), ['2', 7, null]);
assert.deepEqual(recordQuote({error: {message: 'The selected quote requires review.'}}, claimQuote),
  ['2', null, 'The selected quote requires review.']);

// Orders (072): only in send mode; the step decides the Laravel route, and only an email becomes a draft.
assert.deepEqual(next('Orders Restore Trigger Input'), ['Claim Order Steps']);
const ordersAllowed = new Function('$json', 'return ' + workflow.nodes.find(n => n.name === 'Orders Agents Allowed')
  .parameters.conditions.conditions[0].leftValue.slice(3, -2));
assert.deepEqual(['paused', 'shadow', 'draft', 'send'].map(mode => ordersAllowed({mode})), [false, false, false, true]);
const orderUrl = new Function('$json', 'return ' + workflow.nodes.find(n => n.name === 'Run Order Step').parameters.url.slice(3, -2));
assert.equal(orderUrl({step: 'issue', id: '5'}), 'https://fourislands.net/api/aviation/supplier-purchases/5/issue');
assert.equal(orderUrl({step: 'convert', id: '6'}), 'https://fourislands.net/api/aviation/purchase-orders/6/convert');
console.log('Supplier reply reader gate, quoted-text cut and checks verified.');
