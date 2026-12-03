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
assert.deepEqual(next('Is Candidate', 1), ['Finish Search'], 'finishing runs after every candidate');
assert.deepEqual(next('Check Page'), ['Record Suggestion']);
const search = workflow.nodes.find(n => n.name === 'Find Suppliers');
assert.equal(search.parameters.url, 'https://api.openai.com/v1/responses');
assert.match(search.parameters.jsonBody, /web_search/);
assert.ok(workflow.nodes.every(n => !/gmail/.test(n.parameters.url ?? '')), 'the finder sends no mail');

const claim = {search_id: 7, part_number: '1221235-17', condition: 'NE', quantity: 2, certificates: ['8130-3'],
  known_emails: ['max@buyer.test', 'parts@declined.test']};
const answer = suppliers => ({status: 'completed', output: [{type: 'web_search_call'},
  {type: 'message', content: [{type: 'output_text', text: JSON.stringify({suppliers})}]}]});
const pick = responses => new Function('$input', '$', read('pick_candidates.js'))(
  {all: () => responses.map(json => ({json}))}, () => ({all: () => responses.map(() => ({json: claim}))})).map(i => i.json);

const picked = pick([answer([
  {company: 'Good Parts', email: 'Sales@GoodParts.test', source_url: 'https://www.goodparts.test/p/1221235-17'},
  {company: 'Good Parts again', email: 'sales@goodparts.test', source_url: 'https://goodparts.test/other'},
  {company: 'Declined', email: 'parts@declined.test', source_url: 'https://declined.test/p'},
  {company: 'Plain web', email: 'a@b.test', source_url: 'http://b.test/p'},
  {company: 'Marketplace', email: 'x@y.test', source_url: 'https://www.stockmarket.aero/x'},
  {company: 'No email', email: 'n/a', source_url: 'https://c.test/p'},
])]);
assert.deepEqual(picked, [
  {kind: 'candidate', search_id: 7, part_number: '1221235-17', company: 'Good Parts', email: 'sales@goodparts.test',
    source_url: 'https://www.goodparts.test/p/1221235-17'},
  {kind: 'finish', search_id: 7, failure: null}]);
assert.deepEqual(pick([{error: {message: 'rate limit'}}]), [{kind: 'finish', search_id: 7, failure: 'web search failed'}]);
assert.deepEqual(pick([{status: 'completed', output: [{type: 'message', content: [{type: 'output_text', text: 'not json'}]}]}]),
  [{kind: 'finish', search_id: 7, failure: 'web search failed'}]);
assert.deepEqual(pick([answer([])]), [{kind: 'finish', search_id: 7, failure: null}]);

// Only a fetched page that shows the exact part, with the email on it or on its own domain, is kept.
const candidate = (email, url) => ({kind: 'candidate', search_id: 7, part_number: '1221235-17', company: 'Co', email, source_url: url});
const check = rows => new Function('$input', '$', read('check_page.js'))(
  {all: () => rows.map(([, page]) => ({json: page}))},
  () => ({itemMatching: index => ({json: rows[index][0]})})).map(i => i.json.email);
assert.deepEqual(check([
  [candidate('sales@goodparts.test', 'https://www.goodparts.test/p'), {data: '<td>1221235-17</td><td>CAP SPAR</td>'}],
  [candidate('sales@broker.test', 'https://market.test/p'), {data: 'P/N 122123517 contact sales@broker.test'}],
  [candidate('sales@other.test', 'https://market.test/p'), {data: 'P/N 1221235-17 in stock'}],
  [candidate('sales@longer.test', 'https://longer.test/p'), {data: 'P/N 1221235-170'}],
  [candidate('sales@missing.test', 'https://missing.test/p'), {data: 'nothing here'}],
  [candidate('sales@down.test', 'https://down.test/p'), {error: {message: 'timeout'}}],
]), ['sales@goodparts.test', 'sales@broker.test']);
console.log('Supplier finder gate, candidate filter and page evidence verified.');
