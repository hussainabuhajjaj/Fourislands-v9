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
assert.deepEqual(workflow.nodes.filter(n => /drafts|\/send|modify/.test(n.parameters.url ?? '')).map(n => n.name),
  ['Create Question Draft', 'Create Reminder Draft'], 'only drafts, never sends');
// n8n ends an expression at the first "}}": the request body may hold only its own opening and closing pair.
const extract = workflow.nodes.find(n => n.name === 'Extract Offer').parameters.jsonBody;
assert.equal(extract.split('}}').length, 2, 'no "}}" inside the request expression');
assert.equal(extract.split('{{').length, 2, 'no "{{" inside the request expression');
const requestFor = attachment => JSON.parse(new Function('$json', '$', 'return ' + extract.trim().slice(3, -2))(attachment,
  () => ({item: {json: {text: 'We accept 1200 USD'}}})));
const request = requestFor({error: {message: 'not found'}});
assert.equal(request.response_format.json_schema.name, 'buyer_offer');
assert.deepEqual(request.messages[1].content, [{type: 'text', text: 'We accept 1200 USD'}]);
assert.equal(requestFor({data: 'JVBE-_8'}).messages[1].content[1].file.file_data, 'data:application/pdf;base64,JVBE+/8');

// Only the buyer's new text: quoted history with our own price is dropped.
const prepare = (message) => new Function('$json', '$', workflow.nodes.find(n => n.name === 'Prepare Text').parameters.jsCode)(message,
  () => ({item: {json: {gmail_id: 'g1', currency: 'USD', quoted_price: '1200.00'}}})).json;
const body = 'We can do USD 1,000 for the lot.\n\nOn Tue, Dec 1, 2026 at 10:00 Sales wrote:\n> Our price is USD 1,200.00\n';
const message = {payload: {mimeType: 'multipart/alternative', parts: [
  {mimeType: 'text/plain', body: {data: Buffer.from(body).toString('base64url')}}]}};
const mail = prepare(message);
assert.equal(mail.text, 'We can do USD 1,000 for the lot.');
assert.equal(mail.failure, null);
assert.equal(prepare({error: {message: 'not found'}}).failure, 'gmail message unavailable');

assert.deepEqual([mail.attachment_id, mail.authenticated], [null, false]);
const signed = results => prepare({payload: {...message.payload, headers: results.map(value => ({name: 'Authentication-Results', value}))}}).authenticated;
assert.equal(signed(['mx.google.com; dkim=pass; dmarc=pass (p=REJECT) header.from=buyer.example']), true);
assert.equal(signed(['mx.google.com; spf=softfail; dmarc=fail', 'mx.google.com; dmarc=pass']), false, 'only the header Gmail added counts');
assert.equal(signed(['evil.example; dmarc=pass']), false);
const file = (filename, attachmentId) => ({mimeType: 'application/pdf', filename, body: {attachmentId}});
assert.equal(prepare({payload: {parts: [...message.payload.parts, file('logo.pdf', 'a1'), file('PO-4411.pdf', 'a2')]}}).attachment_id, 'a2');

// The extracted number must be written in the buyer's text; otherwise no offer is recorded.
const check = (content, text = mail.text, pdf = {}, extra = {}) => new Function('$json', '$', read('check_offer.js'))(
  {choices: [{finish_reason: 'stop', message: {content: JSON.stringify(content)}}]},
  name => ({item: {json: name === 'Get Order PDF' ? pdf : {gmail_id: 'g1', text, failure: null, ...extra}}})).json;
assert.deepEqual(check({offer_total: '1000', currency: 'usd'}), {gmail_id: 'g1', offer: '1000', currency: 'USD', order: null, failure: null});
assert.equal(check({offer_total: '1200', currency: 'USD'}).offer, null, 'our quoted price is not in the new text');
assert.equal(check({offer_total: '950', currency: 'USD'}).offer, null, 'an invented number is dropped');
assert.equal(check({offer_total: '1000', currency: null}, 'Fine at 1000.50 total').offer, null, 'no prefix matches');
assert.equal(check({offer_total: '1000.50', currency: null}, 'Fine at 1,000.50 total').offer, '1000.50');
assert.equal(check({offer_total: '12.5', currency: 'USD'}, 'We can pay 12.5k').offer, null, 'thousands are never read as the bare number');
assert.deepEqual(check({offer_total: null, currency: null}, 'Thanks, we will confirm next week.'),
  {gmail_id: 'g1', offer: null, currency: null, order: null, failure: null});
const failed = new Function('$json', '$', read('check_offer.js'))({error: {message: 'rate limit'}},
  () => ({item: {json: {gmail_id: 'g1', text: 'some text', failure: null}}})).json;
assert.equal(failed.failure, 'offer extraction failed');
// A purchase order, from the text or an attached PDF.
const po = {offer_total: null, currency: null, is_purchase_order: true, po_number: 'PO-4411', part_number: '23700-7', quantity: 1,
  order_lines: 1, order_total: '1,200.00', order_currency: 'USD'};
const wanted = {po_number: 'PO-4411', part_number: '23700-7', quantity: 1, lines: 1, total: '1200.00', currency: 'USD', authenticated: false};
assert.deepEqual(check(po, 'Our PO-4411 for 1200.00').order, wanted);
assert.equal(check(po, 'Please proceed').order, null, 'a PO number the buyer did not write');
assert.deepEqual(check(po, '', {data: 'JVBE'}, {failure: 'empty reply', authenticated: true}),
  {gmail_id: 'g1', offer: null, currency: null, order: {...wanted, authenticated: true}, failure: null});
assert.equal(check({...po, is_purchase_order: false}, 'PO-4411 will follow').order, null);
const recordReply = new Function('$json', 'return ' + workflow.nodes.find(n => n.name === 'Record Reply').parameters.options.queryReplacement.slice(3, -2));
assert.deepEqual(recordReply({gmail_id: 'g1', offer: '1', currency: null, failure: null, order: null}), ['g1', '1', null, null, null]);
// Quote reminder: a reply in our own quote's thread, to the buyer.
assert.deepEqual(next('Reminders Restore Trigger Input'), ['Claim Quote Reminders']);
const reminder = new Function('$json', '$', workflow.nodes.find(n => n.name === 'Build Quote Reminder').parameters.jsCode)(
  {threadId: 'q1', payload: {headers: [{name: 'Subject', value: 'Quote FI-16-V1 - 5080-107'}, {name: 'Message-ID', value: '<q@mail>'}]}},
  () => ({item: {json: {question_id: 3, recipient: 'buyer@haidar.example', gmail_id: 'g', body: 'Hello'}}})).json;
assert.deepEqual([reminder.question_id, reminder.draft.message.threadId], [3, 'q1']);
assert.match(Buffer.from(reminder.draft.message.raw, 'base64url').toString(), /^To: buyer@haidar\.example\r\n[\s\S]*In-Reply-To: <q@mail>/);
// Buyer context branch: gated like the negotiator; keeps only the aircraft and target the buyer wrote (Max on deal 10).
assert.deepEqual(next('Context Restore Trigger Input'), ['Claim Buyer Context']);
assert.deepEqual(next('Check Context'), ['Record Context']);
const contextBody = workflow.nodes.find(n => n.name === 'Extract Context').parameters.jsonBody;
assert.equal(contextBody.split('}}').length, 2);
assert.ok(workflow.nodes.find(n => n.name === 'Prepare Context Text').parameters.jsCode.includes("$('Claim Buyer Context')"));
const max = 'Hi Bedour,\n\nThanks for the quote. It\'s for a Cessna 210, qty 2. I have another offer on new at USD 8,416 each, '
  + 'can you match or beat that?\n\nThanks,\nMax';
const context = (found, text = max, asked = null) => new Function('$json', '$', read('check_context.js'))(
  {choices: [{finish_reason: 'stop', message: {content: JSON.stringify(found)}}]},
  () => ({item: {json: {gmail_id: 'b1', text, failure: null, asked_conditions: asked}}})).json;
assert.deepEqual(context({aircraft: 'Cessna 210', target_price: '8,416', currency: 'USD', price_basis: 'each'}).facts,
  {aircraft: 'Cessna 210', target_price: '8416', currency: 'USD', price_basis: 'each', condition_answer: null, conditions: []});
assert.deepEqual(context({aircraft: 'Boeing 737', target_price: '8000', currency: 'EUR', price_basis: 'total'}).facts,
  {aircraft: null, target_price: null, currency: null, price_basis: null, condition_answer: null, conditions: []}, 'nothing the buyer did not write');
assert.equal(new Function('$json', '$', read('check_context.js'))({choices: []},
  () => ({item: {json: {gmail_id: 'b1', text: max, failure: null}}})).json.failure, 'context extraction failed');
const contextRecord = new Function('$json', 'return ' + workflow.nodes.find(n => n.name === 'Record Context')
  .parameters.options.queryReplacement.slice(3, -2));
assert.deepEqual(contextRecord({gmail_id: 'b1', facts: null, failure: 'x'}), ['b1', null, 'x']);
// The answer to our condition question (068): the buyer's own words, and only when we asked.
const answer = (found, text, asked) => { const f = context(found, text, asked).facts; return [f.condition_answer, f.conditions]; };
const yes = {condition_answer: 'yes', condition_answer_quote: 'Yes, please  quote', accepted_conditions: []};
assert.deepEqual(answer(yes, 'Yes, please quote.', 'OH, SV'), ['yes', []], 'a plain yes');
assert.deepEqual(answer(yes, 'Yes, please quote.', null), [null, []], 'we asked nothing');
assert.deepEqual(answer(yes, 'We will check.', 'OH'), [null, []], 'words the buyer did not write');
assert.deepEqual(answer({...yes, condition_answer_quote: 'overhauled is fine', accepted_conditions: ['OH', 'SV']},
  'Overhauled is fine for us', 'OH, SV'), ['yes', ['OH']], 'only the condition the buyer names');
assert.deepEqual(answer({condition_answer: 'no', condition_answer_quote: 'NE only', accepted_conditions: ['NE']}, 'Sorry, NE only', 'OH'), ['no', []]);
const contextInput = asked => JSON.parse(new Function('$json', '$', 'return ' + contextBody.trim().slice(3, -2))({text: 'Yes'},
  () => ({item: {json: {asked_conditions: asked}}}))).messages[1].content;
assert.equal(contextInput(null), 'Yes');
assert.equal(contextInput('OH'), 'We asked the buyer whether these conditions are acceptable: OH. The buyer wrote:\nYes');

// The question goes to the buyer: in their thread when they wrote to us, otherwise as a new email.
assert.deepEqual(next('Questions Restore Trigger Input'), ['Claim Condition Questions']);
const claim = {question_id: 7, recipient: 'buyer@haidar.example', new_subject: 'Your request for 23700-7', gmail_id: null, body: 'Hello'};
const question = message => { const item = new Function('$json', '$', workflow.nodes.find(n => n.name === 'Build Question').parameters.jsCode)(message,
  name => { assert.equal(name, 'Claim Condition Questions'); return {item: {json: claim}}; }).json;
  assert.equal(item.question_id, 7);
  return {thread: item.draft.message.threadId, mime: Buffer.from(item.draft.message.raw, 'base64url').toString()}; };
const subjectOf = text => '=?UTF-8?B?' + Buffer.from(text).toString('base64') + '?=';
const first = question({error: {message: 'not found'}});
assert.equal(first.thread, undefined);
assert.match(first.mime, /^To: buyer@haidar\.example\r\n/);
assert.ok(first.mime.includes(subjectOf('Your request for 23700-7')) && !first.mime.includes('In-Reply-To'));
const from = value => ({threadId: 't1', payload: {headers: [{name: 'From', value}, {name: 'Subject', value: 'Need 23700-7'}, {name: 'Message-ID', value: '<b@mail>'}]}});
const inThread = question(from('Buyer <Buyer@haidar.example>'));
assert.equal(inThread.thread, 't1');
assert.ok(inThread.mime.includes('In-Reply-To: <b@mail>') && inThread.mime.includes(subjectOf('Re: Need 23700-7')));
const digest = question(from('StockMarket <alerts@stockmarket.example>'));
assert.equal(digest.thread, undefined, 'never into a thread the buyer is not in');
assert.match(digest.mime, /^To: buyer@haidar\.example\r\n/);
const recordQuestion = new Function('$json', '$', 'return ' + workflow.nodes.find(n => n.name === 'Record Question')
  .parameters.options.queryReplacement.slice(3, -2));
assert.deepEqual(recordQuestion({id: 'r-1', message: {threadId: 't2'}}, () => ({item: {json: {question_id: 7}}})), [7, 'r-1', 't2']);
console.log('Buyer reply negotiator gate, quoted-text cut and offer check verified.');
