const assert = require('node:assert/strict');
const workflow = require('./workflow.json');

const byName = Object.fromEntries(workflow.nodes.map(node => [node.name, node]));
const next = (name, branch = 0) => workflow.connections[name].main[branch].map(edge => edge.node);
assert.equal(workflow.active, false);
assert.deepEqual(next('Every Minute'), ['Claim Approved Sends']);
assert.match(byName['Claim Approved Sends'].parameters.query, /claim_approved_sends\(10\)/);
assert.deepEqual(next('Allowed', 0), ['Send Draft']);
assert.deepEqual(next('Allowed', 1), ['Record Blocked'], 'blocked messages are recorded, never sent');
assert.deepEqual(next('Send Draft'), ['Record Sent']);
assert.equal(byName['Send Draft'].parameters.url, 'https://gmail.googleapis.com/gmail/v1/users/me/drafts/send');
assert.ok(workflow.nodes.every(node => node.parameters.operation !== 'send'), 'only approved drafts are sent');
assert.equal(workflow.settings.saveDataErrorExecution, 'all');

const read = new Function('$', '$json', byName['Read Recipients'].parameters.jsCode);
const claim = () => ({item: {json: {id: 7, gmail_draft_id: 'r-1'}}});
const draft = headers => ({message: {payload: {headers}}});
assert.deepEqual(read(claim, draft([{name: 'To', value: 'Buyer <Buyer@Example.com>, other@example.com'}, {name: 'Subject', value: 'x@y.com'}])).json,
  {id: 7, draft: 'r-1', addresses: ['buyer@example.com', 'other@example.com'], failure: null});
assert.deepEqual(read(claim, draft([{name: 'To', value: 'a@example.com'}, {name: 'Bcc', value: 'hidden@corp.test'}])).json.addresses,
  ['a@example.com', 'hidden@corp.test'], 'Bcc recipients are checked too');
assert.equal(read(claim, draft([{name: 'Subject', value: 'no recipient'}])).json.failure, 'draft has no valid recipient');
assert.equal(read(claim, {error: {message: 'Requested entity was not found.'}}).json.failure, 'draft not found or already sent');

const allowed = new Function('$', '$json', 'return ' + byName['Allowed'].parameters.conditions.conditions[0].leftValue.slice(3, -2));
const recipients = failure => () => ({item: {json: {failure}}});
assert.equal(allowed(recipients(null), {allowed: true}), true);
assert.equal(allowed(recipients(null), {allowed: false}), false);
assert.equal(allowed(recipients('draft not found or already sent'), {allowed: true}), false);
console.log('Sender workflow, recipient parsing and send guard verified.');

// Cleanup deletes only rejected drafts (SQL claims them) and records Gmail's status, including 404 for already gone.
assert.deepEqual(next('Claim Rejected Drafts'), ['Delete Draft']);
assert.equal(byName['Delete Draft'].parameters.method, 'DELETE');
const cleanup = new Function('$json', '$', 'return ' + byName['Record Cleanup'].parameters.options.queryReplacement.slice(3, -2));
const claimed = () => ({item: {json: {id: '8'}}});
assert.deepEqual(cleanup({statusCode: 204, body: ''}, claimed), ['8', 204]);
assert.deepEqual(cleanup({error: {message: '404 - Requested entity was not found.'}}, claimed), ['8', 404]);
assert.deepEqual(cleanup({error: {httpCode: '500'}}, claimed), ['8', 500]);
console.log('Draft cleanup verified.');
