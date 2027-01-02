const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const read = name => fs.readFileSync(path.join(__dirname, name), 'utf8');
const workflow = JSON.parse(read('workflow.json'));
const next = (name, output = 0) => workflow.connections[name].main[output].map(link => link.node);

assert.equal(workflow.active, false);
const allowed = new Function('$json', 'return ' + workflow.nodes.find(n => n.name === 'Agents Allowed')
  .parameters.conditions.conditions[0].leftValue.slice(3, -2));
assert.deepEqual(['paused', 'shadow', 'draft', 'send'].map(mode => allowed({mode})), [false, false, true, true]);
assert.deepEqual(next('Restore Trigger Input'), ['Claim Supplier Searches']);
assert.deepEqual(next('Has Search'), ['Find Suppliers'], 'an empty claim never reaches the paid search');
assert.deepEqual(next('Is Candidate'), ['Fetch Page']);
assert.deepEqual(next('Is Candidate', 1), ['Summarize Search'], 'finishing runs after every candidate');
assert.deepEqual(next('Fetch Page'), ['Fetch Website']);
assert.deepEqual(next('Fetch Website'), ['Find Contact Page']);
assert.deepEqual(next('Find Contact Page'), ['Fetch Contact Page']);
assert.deepEqual(next('Fetch Contact Page'), ['Check Page']);
assert.deepEqual(next('Check Page'), ['Page Passed']);
const fetchPage = workflow.nodes.find(n => n.name === 'Fetch Page').parameters;
assert.match(fetchPage.headerParameters.parameters.find(h => h.name === 'User-Agent').value, /^Mozilla\/5\.0 /, 'pages see a browser');
const findBody = workflow.nodes.find(n => n.name === 'Find Suppliers').parameters.jsonBody;
const pickModel = new Function('$json', 'return ' + /model: ([^,]+),/.exec(findBody)[1]);
assert.equal(pickModel({model: 'small'}), 'gpt-4.1-mini', 'searches start on the small model');
assert.equal(pickModel({model: 'large'}), 'gpt-4.1', 'an empty search is retried on the large model');
assert.deepEqual(next('Page Passed'), ['Record Suggestion'], 'only a page that passed is recorded');
assert.equal(workflow.connections['Page Passed'].main[1], undefined, 'a dropped candidate goes nowhere');
assert.deepEqual(next('Summarize Search'), ['Finish Search']);
const passed = new Function('$json', 'return ' + workflow.nodes.find(n => n.name === 'Page Passed')
  .parameters.conditions.conditions[0].leftValue.slice(3, -2));
assert.deepEqual([{passed: true}, {passed: false}, {}].map(passed), [true, false, false]);
const search = workflow.nodes.find(n => n.name === 'Find Suppliers');
assert.equal(search.parameters.url, 'https://api.openai.com/v1/responses');
assert.match(search.parameters.jsonBody, /web_search/);
// n8n ends an expression at the first "}}": the body may hold only its own opening and closing pair.
assert.equal(search.parameters.jsonBody.split('}}').length, 2, 'no "}}" inside the request expression');
assert.equal(search.parameters.jsonBody.split('{{').length, 2, 'no "{{" inside the request expression');
assert.ok(search.parameters.jsonBody.trimEnd().endsWith('}}'));
// The body still builds valid JSON once n8n evaluates it.
const body = new Function('$json', 'return ' + search.parameters.jsonBody.trim().slice(3, -2))(
  {part_number: 'P1', condition: 'NE', quantity: 1, certificates: [], known_emails: []});
assert.equal(JSON.parse(body).text.format.schema.properties.suppliers.items.required.length, 4);
assert.ok(workflow.nodes.every(n => !/gmail/.test(n.parameters.url ?? '')), 'the finder sends no mail');

const claim = {search_id: 7, part_number: '1221235-17', condition: 'NE', quantity: 2, certificates: ['8130-3'],
  known_emails: ['max@buyer.test', 'parts@declined.test']};
const answer = suppliers => ({status: 'completed', output: [{type: 'web_search_call'},
  {type: 'message', content: [{type: 'output_text', text: JSON.stringify({suppliers})}]}]});
const pick = responses => new Function('$input', '$', 'URL', read('pick_candidates.js'))(
  {all: () => responses.map(json => ({json}))}, () => ({all: () => responses.map(() => ({json: claim}))})).map(i => i.json);

const picked = pick([answer([
  {company: 'Good Parts', email: 'Sales@GoodParts.test', source_url: 'https://www.goodparts.test/p/1221235-17'},
  {company: 'Good Parts again', email: 'sales@goodparts.test', source_url: 'https://goodparts.test/other'},
  {company: 'Declined', email: 'parts@declined.test', source_url: 'https://declined.test/p'},
  {company: 'No email', email: 'n/a', website: 'https://www.NoEmail.test/about', source_url: 'https://c.test/p'},
  {company: 'Nothing', email: '', website: 'http://127.0.0.1/', source_url: 'https://d.test/p'},
  {company: 'Plain web', email: 'a@b.test', source_url: 'http://b.test/p'},
  {company: 'Marketplace', email: 'x@y.test', source_url: 'https://www.stockmarket.aero/x'},
])]);
const shared = {kind: 'candidate', search_id: 7, part_number: '1221235-17', known_emails: claim.known_emails};
assert.deepEqual(picked, [
  {...shared, company: 'Good Parts', email: 'sales@goodparts.test', site: 'goodparts.test', source_url: 'https://www.goodparts.test/p/1221235-17'},
  {...shared, company: 'No email', email: '', site: 'noemail.test', source_url: 'https://c.test/p'},
  {kind: 'finish', search_id: 7, failure: null,
    summary: 'The web search suggested 7 suppliers (the first 5 were used). Not used: already on this deal (2), no email address or website (1). 2 went on to have their web page checked',
    leads: [{company: 'Nothing', source_url: 'https://d.test/p', website: null, reason: 'no email address or website'}]}]);
assert.deepEqual(pick([answer([
  {company: 'Plain web', email: 'a@b.test', source_url: 'http://b.test/p'},
  {company: 'Marketplace', email: 'x@y.test', source_url: 'https://www.stockmarket.aero/x'}])])[0].leads,
  [{company: 'Plain web', source_url: 'http://b.test/p', website: null, reason: 'link not https'}], 'StockMarket sellers are no leads');
assert.equal(pick([answer([{company: 'Free mail', email: 'freemail@gmail.com', website: 'freemail.test', source_url: 'https://f.test/p'}])])[0].site, 'freemail.test');
assert.deepEqual(pick([{error: {message: 'Incorrect API key provided: sk-proj-ab**cd'}}]),
  [{kind: 'finish', search_id: 7, failure: 'web search failed: Incorrect API key provided: [key]'}]);
assert.deepEqual(pick([{status: 'completed', output: [{type: 'message', content: [{type: 'output_text', text: 'not json'}]}]}]),
  [{kind: 'finish', search_id: 7, failure: 'web search failed: answer was not the expected JSON'}]);
assert.deepEqual(pick([{status: 'incomplete', incomplete_details: {reason: 'max_output_tokens'}}]),
  [{kind: 'finish', search_id: 7, failure: 'web search failed: status incomplete {"reason":"max_output_tokens"}'}]);
// A link without a scheme is read as https; a link that still is not a URL is named in the note.
assert.deepEqual(pick([answer([
  {company: 'Bare', email: 'sales@bare.test', source_url: 'bare.test/p/1221235-17'},
  {company: 'Empty', email: 'sales@empty.test', source_url: ''},
  {company: 'Hancock', email: 'parts@hancock.test', source_url: 'https://www.hancockaviation.com/aircraft-parts/'},
])]).map(item => item.source_url || item.summary), ['https://bare.test/p/1221235-17',
  'https://www.hancockaviation.com/aircraft-parts/',
  'The web search suggested 3 suppliers. Not used: no web address (1) (it gave "" instead of a web address). 2 went on to have their web page checked']);
// Typographic hyphens in a link, website or email are read as plain ones (deal 947).
assert.deepEqual(pick([answer([{company: 'AMP Aero', email: 'sales@amp\u2011aero.test', website: 'amp\u2010aero.test',
  source_url: 'https://amp\u2011aero.test/parts/8901\u2011326/'}])])[0],
  {...shared, company: 'AMP Aero', email: 'sales@amp-aero.test', site: 'amp-aero.test', source_url: 'https://amp-aero.test/parts/8901-326/'});
const cited = answer([
  {company: 'HEICO Repair Group', email: 'sales@heico.test', source_url: 'HEICO Repair Group | 284T0052-39: RADOME ASSY. page'},
  {company: 'Salt River Aviation, LLC', email: 'parts@saltriver.test', source_url: 'Salt River Aviation, LLC LinkedIn post'},
  {company: 'Nowhere', email: 'a@nowhere.test', source_url: 'Some page title'}]);
cited.output[1].content[0].annotations = [
  {type: 'url_citation', url: 'https://heico.test/p/284T0052-39', title: '284T0052-39: RADOME ASSY. | HEICO Repair Group'},
  {type: 'url_citation', url: 'https://www.linkedin.com/posts/salt-river', title: 'Salt River Aviation, LLC on LinkedIn'}];
assert.deepEqual(pick([cited]).map(item => item.source_url || item.summary), ['https://heico.test/p/284T0052-39',
  'https://www.linkedin.com/posts/salt-river',
  'The web search suggested 3 suppliers. Not used: no web address (1) (it gave "Some page title" instead of a web address). 2 went on to have their web page checked']);
assert.deepEqual(pick([answer([])]),
  [{kind: 'finish', search_id: 7, failure: null, summary: 'The web search suggested 0 suppliers. 0 went on to have their web page checked', leads: []}]);

// Only a fetched page that shows the exact part, with the exact email on it or on the company's home page, is kept.
const candidate = (email, url) => ({kind: 'candidate', search_id: 7, part_number: '1221235-17', company: 'Co', email, site: email.split('@')[1], source_url: url});
const checkAll = rows => new Function('$input', '$', 'URL', read('check_page.js'))(
  {all: () => rows.map(([, , , contact]) => ({json: contact || {error: {message: 'timeout'}}}))},
  node => ({itemMatching: index => ({json: rows[index][{'Is Candidate': 0, 'Fetch Page': 1, 'Fetch Website': 2}[node]] || {error: {message: 'timeout'}}})})).map(i => i.json);
const check = rows => checkAll(rows).filter(c => c.passed).map(c => c.email);
const rows = [
  [candidate('sales@goodparts.test', 'https://www.goodparts.test/p'), {data: '<td>1221235-17</td><td>CAP SPAR</td>'}, {data: 'Sales@GoodParts.test'}],
  // Same domain is not proof: the search invented rfq@airplanepartsdirect.com for a page that lists no email (17 Dec).
  [candidate('rfq@guessed.test', 'https://guessed.test/parts/1221235-17'), {data: 'P/N 1221235-17 contact us'}, {data: 'no address'}],
  [candidate('sales@broker.test', 'https://market.test/p'), {data: 'P/N 122123517 contact sales@broker.test'}],
  [candidate('sales@other.test', 'https://market.test/p'), {data: 'P/N 1221235-17 in stock'}],
  [candidate('sales@longer.test', 'https://longer.test/p'), {data: 'P/N 1221235-170'}],
  [candidate('sales@missing.test', 'https://missing.test/p'), {data: 'nothing here'}],
  [candidate('sales@down.test', 'https://down.test/p'), {error: {message: 'timeout'}}],
];
assert.deepEqual(check(rows), ['sales@goodparts.test', 'sales@broker.test']);
const checked = checkAll(rows);
assert.deepEqual(checked.map(c => c.reason), [null, 'email not on the page or the company website', null, 'email not on the page or the company website', 'part number not on the page',
  'part number not on the page', 'page did not open and the company website does not show the email']);
// A listing that refuses us: the supplier stays, marked unseen, only when its own website shows the exact address.
const refused = {error: {statusCode: 403, message: '403 - "denied"'}};
const unseen = checkAll([
  [candidate('sales@shop.test', 'https://market.test/p'), refused, {data: '<a href="mailto:Sales@Shop.test">Sales</a>.'}],
  [candidate('sales@shop.test', 'https://market.test/p'), refused, {data: 'mnsales@shop.test or sales@shop.test.au'}],
  [candidate('sales@shop.test', 'https://market.test/p'), {error: {statusCode: 404, message: '404 - "gone"'}}, {data: 'sales@shop.test'}],
  [candidate('sales@shop.test', 'https://market.test/p'), {data: 'another part'}, {data: 'sales@shop.test'}],
]);
assert.deepEqual(unseen.map(c => [c.passed, c.listing_seen, c.reason]), [[true, false, null],
  [false, false, 'page did not open and the company website does not show the email'], [false, false, 'page does not exist'],
  [false, true, 'part number not on the page']]);

// The Contact page gives or proves the address, on the company's own site only.
const co = (values, ...pages) => { const c = checkAll([[{...candidate('', 'https://market.test/p'), company: 'Acme Aero Inc', site: 'acmeaero.test', ...values}, ...pages]])[0]; return [c.passed, c.email, c.reason]; };
const seenPart = {data: 'P/N 1221235-17'}, noEmail = 'no sales email on the company website';
assert.deepEqual(co({}, seenPart, {data: 'info@acmeaero.test'}, {data: 'hr@acmeaero.test <a href="mailto:Sales@acmeaero.test">'}), [true, 'sales@acmeaero.test', null], 'sales before info');
assert.deepEqual(co({email: 'rfq@acmeaero.test'}, seenPart, null, {data: 'parts@acmeaero.test'}), [true, 'parts@acmeaero.test', null], 'the real address replaces an invented one');
assert.deepEqual(co({}, seenPart, null, {data: 'sales@other.test hr@acmeaero.test'}), [false, '', noEmail], 'not another company, not personnel');
assert.deepEqual(co({site: 'partsmarket.test'}, seenPart, {data: '<title>Parts Market</title>'}, {data: 'sales@partsmarket.test'}), [false, '', noEmail], 'a marketplace is not the company');
assert.deepEqual(co({known_emails: ['Sales@acmeaero.test']}, seenPart, null, {data: 'sales@acmeaero.test'}), [false, 'sales@acmeaero.test', 'already on this deal']);
assert.deepEqual(co({}, {data: 'another part'}, null, {data: 'sales@acmeaero.test'})[2], 'part number not on the page');
const hidden = text => [0x2a, ...Buffer.from(text).map(byte => byte ^ 0x2a)].map(byte => byte.toString(16).padStart(2, '0')).join('');
assert.deepEqual(co({}, seenPart, null, {data: '<span class="__cf_email__" data-cfemail="' + hidden('sales@acmeaero.test') + '">[email&#160;protected]</span>'})[1], 'sales@acmeaero.test');
const contactPage = html => new Function('$input', '$', read('find_contact_page.js'))({all: () => [{json: {data: html}}]},
  () => ({itemMatching: () => ({json: {site: 'acmeaero.test'}})}))[0].json.contact_url;
assert.deepEqual(['<a class="x" href="/en/contact-us">', '<a href="http://www.acmeaero.test/contact.html">', '<a href="contact.php">',
  '<a href="https://evil.test/contact">', '<a href="mailto:contact@acmeaero.test">', undefined].map(contactPage),
  ['https://acmeaero.test/en/contact-us', 'https://www.acmeaero.test/contact.html', 'https://acmeaero.test/contact.php',
    'https://acmeaero.test/contact', 'https://acmeaero.test/contact', 'https://acmeaero.test/contact'], 'same site only');

// The note says what the web returned, what was skipped and why each page-checked candidate was dropped.
const summarize = (finishes, checks) => new Function('$input', '$', read('summarize_search.js'))(
  {all: () => finishes.map(json => ({json}))},
  () => ({all: () => { if (!checks) throw new Error('Referenced node is unexecuted'); return checks.map(json => ({json})); }}))
  .map(i => i.json);
assert.deepEqual(summarize([{kind: 'finish', search_id: 7, failure: null, summary: 'x6'},
  {kind: 'finish', search_id: 8, failure: null, summary: 'The web search suggested 0 suppliers. 0 went on to have their web page checked'}], checked)
  .map(f => f.summary), [
  'x6. Removed after checking the page: email not on the page or the company website (2), part number not on the page (2), page did not open and the company website does not show the email (1)',
  'The web search suggested 0 suppliers. 0 went on to have their web page checked']);
assert.deepEqual(summarize([{kind: 'finish', search_id: 7, failure: null, summary: 'The web search suggested 0 suppliers. 0 went on to have their web page checked'}], null)
  .map(f => f.summary), ['The web search suggested 0 suppliers. 0 went on to have their web page checked'], 'no page check ran');
assert.deepEqual(summarize([{kind: 'finish', search_id: 7, failure: 'web search failed: x'}], null),
  [{kind: 'finish', search_id: 7, failure: 'web search failed: x', summary: null}]);
assert.match(summarize([{kind: 'finish', search_id: 7, failure: null, summary: 'x1'}], unseen)[0].summary, /^x1\. Listing not confirmed, only the email on the company website \(1\)\. Removed/);
assert.equal(summarize([{kind: 'finish', search_id: 7, failure: null, summary: 'x'.repeat(400)}], []).map(f => f.summary)[0].length, 300);
assert.deepEqual(summarize([{kind: 'finish', search_id: 7, failure: null, summary: 'x', leads: [{company: 'A'}]}],
  [{search_id: 7, passed: false, reason: 'page does not exist', company: 'B', source_url: 'https://b.test/p', site: 'b.test'},
    {search_id: 7, passed: false, reason: 'already on this deal', company: 'C'}, {search_id: 8, passed: false, reason: 'x', company: 'D'}])[0].leads,
  [{company: 'A'}, {company: 'B', source_url: 'https://b.test/p', website: 'b.test', reason: 'page does not exist'}]);
console.log('Supplier finder gate, candidate filter and page evidence verified.');
