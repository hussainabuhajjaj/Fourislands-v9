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
assert.deepEqual(next('Restore Trigger Input'), ['Claim Buyer Replies']);
assert.deepEqual(next('Check Offer'), ['Record Reply']);
assert.ok(workflow.nodes.every(n => !/drafts|\/send|modify/.test(n.parameters.url ?? '')), 'reads mail only');
// n8n ends an expression at the first "}}": the request body may hold only its own opening and closing pair.
const extract = workflow.nodes.find(n => n.name === 'Extract Offer').parameters.jsonBody;
assert.equal(extract.split('}}').length, 2, 'no "}}" inside the request expression');
assert.equal(extract.split('{{').length, 2, 'no "{{" inside the request expression');
const request = JSON.parse(new Function('$json', 'return ' + extract.trim().slice(3, -2))({text: 'We accept 1200 USD'}));
assert.equal(request.response_format.json_schema.name, 'buyer_offer');
assert.equal(request.messages[1].content, 'We accept 1200 USD');

// Only the buyer's new text: quoted history with our own price is dropped.
const prepare = (message) => new Function('$json', '$', read('prepare_text.js'))(message,
  () => ({item: {json: {gmail_id: 'g1', currency: 'USD', quoted_price: '1200.00'}}})).json;
const body = 'We can do USD 1,000 for the lot.\n\nOn Tue, Dec 1, 2026 at 10:00 Sales wrote:\n> Our price is USD 1,200.00\n';
const message = {payload: {mimeType: 'multipart/alternative', parts: [
  {mimeType: 'text/plain', body: {data: Buffer.from(body).toString('base64url')}}]}};
const mail = prepare(message);
assert.equal(mail.text, 'We can do USD 1,000 for the lot.');
assert.equal(mail.failure, null);
assert.equal(prepare({error: {message: 'not found'}}).failure, 'gmail message unavailable');

// The extracted number must be written in the buyer's text; otherwise no offer is recorded.
const check = (content, text = mail.text) => new Function('$json', '$', read('check_offer.js'))(
  {choices: [{finish_reason: 'stop', message: {content: JSON.stringify(content)}}]},
  () => ({item: {json: {gmail_id: 'g1', text, failure: null}}})).json;
assert.deepEqual(check({offer_total: '1000', currency: 'usd'}), {gmail_id: 'g1', offer: '1000', currency: 'USD', failure: null});
assert.equal(check({offer_total: '1200', currency: 'USD'}).offer, null, 'our quoted price is not in the new text');
assert.equal(check({offer_total: '950', currency: 'USD'}).offer, null, 'an invented number is dropped');
assert.equal(check({offer_total: '1000', currency: null}, 'Fine at 1000.50 total').offer, null, 'no prefix matches');
assert.equal(check({offer_total: '1000.50', currency: null}, 'Fine at 1,000.50 total').offer, '1000.50');
assert.deepEqual(check({offer_total: null, currency: null}, 'Thanks, we will confirm next week.'),
  {gmail_id: 'g1', offer: null, currency: null, failure: null});
const failed = new Function('$json', '$', read('check_offer.js'))({error: {message: 'rate limit'}},
  () => ({item: {json: {gmail_id: 'g1', text: 'some text', failure: null}}})).json;
assert.equal(failed.failure, 'offer extraction failed');
// Buyer context branch: gated like the negotiator; keeps only the aircraft and target the buyer wrote (Max on deal 10).
assert.deepEqual(next('Context Restore Trigger Input'), ['Claim Buyer Context']);
assert.deepEqual(next('Check Context'), ['Record Context']);
const contextBody = workflow.nodes.find(n => n.name === 'Extract Context').parameters.jsonBody;
assert.equal(contextBody.split('}}').length, 2);
assert.ok(workflow.nodes.find(n => n.name === 'Prepare Context Text').parameters.jsCode.includes("$('Claim Buyer Context')"));
const max = 'Hi Bedour,\n\nThanks for the quote. It\'s for a Cessna 210, qty 2. I have another offer on new at USD 8,416 each, '
  + 'can you match or beat that?\n\nThanks,\nMax';
const context = (found, text = max) => new Function('$json', '$', read('check_context.js'))(
  {choices: [{finish_reason: 'stop', message: {content: JSON.stringify(found)}}]},
  () => ({item: {json: {gmail_id: 'b1', text, failure: null}}})).json;
assert.deepEqual(context({aircraft: 'Cessna 210', target_price: '8,416', currency: 'USD', price_basis: 'each'}).facts,
  {aircraft: 'Cessna 210', target_price: '8416', currency: 'USD', price_basis: 'each'});
assert.deepEqual(context({aircraft: 'Boeing 737', target_price: '8000', currency: 'EUR', price_basis: 'total'}).facts,
  {aircraft: null, target_price: null, currency: null, price_basis: null}, 'nothing the buyer did not write');
assert.equal(new Function('$json', '$', read('check_context.js'))({choices: []},
  () => ({item: {json: {gmail_id: 'b1', text: max, failure: null}}})).json.failure, 'context extraction failed');
const contextRecord = new Function('$json', 'return ' + workflow.nodes.find(n => n.name === 'Record Context')
  .parameters.options.queryReplacement.slice(3, -2));
assert.deepEqual(contextRecord({gmail_id: 'b1', facts: null, failure: 'x'}), ['b1', null, 'x']);
console.log('Buyer reply negotiator gate, quoted-text cut and offer check verified.');
