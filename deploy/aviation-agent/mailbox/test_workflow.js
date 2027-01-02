const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const read = name => fs.readFileSync(path.join(__dirname, name), 'utf8');
const run = (file, $json, $) => new Function('$json', '$', read(file))($json, $);
const workflow = JSON.parse(read('workflow.json'));
const next = name => workflow.connections[name].main[0].map(link => link.node);

// Wiring: gated, searches outside intake, links before labelling, never deletes or sends.
assert.equal(workflow.active, false);
assert.deepEqual(next('Every 5 Minutes'), ['Read Agent Control']);
const allowed = new Function('$json', 'return ' + workflow.nodes.find(n => n.name === 'Agents Allowed')
  .parameters.conditions.conditions[0].leftValue.slice(3, -2));
assert.deepEqual(['paused', 'shadow', 'draft', 'send'].map(mode => allowed({mode})), [false, false, true, true]);
assert.deepEqual(next('Restore Trigger Input'), ['Search Sent RFQs', 'Search Inbox'], 'sent mail first');
assert.deepEqual(next('Read Sent'), ['Record Sent RFQ']);
assert.ok(workflow.nodes.find(n => n.name === 'Search Sent RFQs').position[1] < workflow.nodes.find(n => n.name === 'Search Inbox').position[1], 'n8n runs the upper branch first');
assert.match(workflow.nodes.find(n => n.name === 'Search Inbox').parameters.url, /-label%3AFI-Sorted%20-label%3AIntake/);
assert.deepEqual(next('Read Headers'), ['Link to Deal']);
const requests = workflow.nodes.filter(n => n.type === 'n8n-nodes-base.httpRequest');
assert.ok(requests.every(n => !/trash|delete|\/send|drafts/.test(n.parameters.url) && (n.parameters.method ?? 'GET') !== 'DELETE'), 'no delete, send or draft');
assert.deepEqual(requests.filter(n => n.parameters.method === 'POST').map(n => n.name), ['Create Label', 'Modify Message']);

// Headers: the address inside angle brackets, lowercased; bulk by unsubscribe header or Gmail category.
const message = {id: 'm1', threadId: 't1', labelIds: ['INBOX'], payload: {headers: [
  {name: 'From', value: 'Buyer <Buyer@Example.com>'}, {name: 'Subject', value: 'Re: PN 123'}]}};
assert.deepEqual(run('read_headers.js', message).json, {id: 'm1', thread: 't1', sender: 'buyer@example.com', subject: 'Re: PN 123', bulk: false, received: null});
assert.equal(run('read_headers.js', {...message, internalDate: '1796850000000'}).json.received, '2026-12-09T21:00:00.000Z', 'Gmail receipt time');
message.labelIds.push('CATEGORY_PROMOTIONS');
assert.equal(run('read_headers.js', message).json.bulk, true);
const alert = from => run('read_headers.js', {id: 'a', labelIds: ['INBOX', 'CATEGORY_UPDATES'], payload: {headers: [{name: 'From', value: from}]}}).json.bulk;
assert.equal(alert('Google <no-reply@accounts.google.com>'), false, 'a security alert stays in the inbox');
assert.equal(alert('News <news@accounts.google.com.example.test>'), true, 'a lookalike domain does not');

// Sent mail: every To address, lowercased, with Gmail's own time.
assert.deepEqual(run('read_sent.js', {id: 's1', internalDate: '1796850000000', payload: {headers: [
  {name: 'To', value: '"Sales, CSW" <Sales@CSWaero.com>, info@nsndepot.com'}, {name: 'Subject', value: 'RFQ 31 - MS21140U0502'}]}}).json,
  {id: 's1', subject: 'RFQ 31 - MS21140U0502', recipients: 'sales@cswaero.com,info@nsndepot.com', sent: '2026-12-09T21:00:00.000Z'});
assert.equal(run('read_sent.js', {id: 's2'}).json.recipients, '');

// Labels: deal mail is never archived; only unmatched, unflagged bulk mail leaves the inbox.
const headers = bulk => () => ({item: {json: {id: 'm1', bulk}}});
assert.deepEqual(run('plan_labels.js', {deal_id: 9, kind: 'buyer', needs_review: true}, headers(true)).json,
  {id: 'm1', labels: ['FI-Sorted', 'FI-Deal-9', 'FI-Buyer', 'FI-Needs-Review'], archive: false});
assert.deepEqual(run('plan_labels.js', {deal_id: null, kind: 'other', needs_review: false}, headers(true)).json,
  {id: 'm1', labels: ['FI-Sorted', 'FI-Newsletter'], archive: true});
assert.equal(run('plan_labels.js', {deal_id: null, kind: 'other', needs_review: false}, headers(false)).json.archive, false);

// Missing labels are created once; with none missing a placeholder keeps the flow running.
const plans = [{json: {labels: ['FI-Sorted', 'FI-Deal-9']}}, {json: {labels: ['FI-Sorted', 'FI-Buyer']}}];
const lookup = labels => name => name === 'Plan Labels' ? {all: () => plans} : {first: () => ({json: {labels}})};
assert.deepEqual(run('missing_labels.js', null, lookup([{name: 'FI-Sorted', id: 'L1'}])).map(i => i.json.name), ['FI-Deal-9', 'FI-Buyer']);
assert.deepEqual(run('missing_labels.js', null, lookup([{name: 'FI-Sorted'}, {name: 'FI-Deal-9'}, {name: 'FI-Buyer'}])), [{json: {name: null}}]);

// Modifications use label ids and archive by removing INBOX only.
const ids = [{name: 'FI-Sorted', id: 'L1'}, {name: 'FI-Newsletter', id: 'L2'}];
const planned = [{json: {id: 'm2', labels: ['FI-Sorted', 'FI-Newsletter'], archive: true}}];
const modLookup = name => name === 'Plan Labels' ? {all: () => planned} : {first: () => ({json: {labels: ids}})};
assert.deepEqual(run('build_modifications.js', null, modLookup)[0].json,
  {id: 'm2', body: {addLabelIds: ['L1', 'L2'], removeLabelIds: ['INBOX']}});
planned[0].json.labels.push('FI-Deal-1');
assert.throws(() => run('build_modifications.js', null, modLookup), /Missing Gmail labels FI-Deal-1/);
console.log('Mailbox organizer gate, headers, labels and modifications verified.');
