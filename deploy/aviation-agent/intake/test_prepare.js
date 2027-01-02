const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const read = name => fs.readFileSync(path.join(__dirname, name), 'utf8');
const prepare = new Function('$json', read('prepare.js'));
const form = prepare(JSON.parse(read('fixtures/website.json'))).json;
assert.equal(form.classification.language, 'es');
assert.equal(form.classification.parts[0].quantity, 2);
assert.throws(() => prepare({ body: {} }), /stable request_id/);

const gmail = {
  id: 'fixture', threadId: 'thread',
  payload: {
    headers: [{ name: 'From', value: 'Notice <notice@stockmarket.aero>' }],
    mimeType: 'text/plain',
    body: { data: Buffer.from(read('fixtures/stockmarket.txt')).toString('base64url') },
  },
};
const { classification } = prepare(gmail).json;
assert.equal(classification.category, 'needs_review');
assert.equal(classification.aog, false);
assert.deepEqual(classification.parts.map(part => [part.part_number, part.quantity, part.condition]), [
  ['204-012-104-005', 4, 'NE'], ['204-310-101-101', 7, 'NE'],
  ['GE90-94B', null, 'MFG, CERT, OVHL, REPAIR'], ['2474M64P07', null, 'NE, AR'],
]);
assert.equal(classification.marketplace, 'stockmarket');
assert.deepEqual(classification.parts.map(part => part.buyer_company),
  ['PT. FERO NUSA PERKASA', 'PT. FERO NUSA PERKASA', 'SONOVISION MALAYSIA SDN BHD', 'SKYWARDS GLOBAL']);
gmail.payload.headers[0].value = 'buyer@example.test';
gmail.payload.body.data = Buffer.from('Please quote two NE units of AB-123.').toString('base64url');
assert.equal(prepare(gmail).json.schema.properties.category.enum[0], 'buy_request');
const intake = JSON.parse(read('workflow.json'));
const next = name => intake.connections[name].main[0].map(link => link.node);
assert.deepEqual(next('Gmail Restore Trigger Input'), ['Search Gmail']);
assert.deepEqual(next('Search Gmail'), ['Split Messages']);
assert.deepEqual(next('Skip Recorded'), ['Get Gmail Message']);
assert.match(intake.nodes.find(node => node.name === 'Search Gmail').parameters.url, /q=label%3AIntake%20-label%3AProcessed$/);
const split = new Function('$json', intake.nodes.find(node => node.name === 'Split Messages').parameters.jsCode);
assert.deepEqual(split({ messages: [{ id: 'a', threadId: 't' }] }), [{ json: { id: 'a' } }]);
assert.deepEqual(split({ resultSizeEstimate: 0 }), []);
console.log('Website, marketplace format, and generic classification routing and paused-mail pickup passed.');

const workflow = JSON.parse(read('workflow.json'));
assert.equal(workflow.active, false);
assert.equal(workflow.nodes.find(node => node.name === 'Website Intake').parameters.responseMode, 'responseNode');
assert.equal(workflow.connections['Is Gmail'].main[1][0].node, 'Respond to Website');
assert.equal(workflow.connections['Is Gmail'].main[0][0].node, 'Prepare Gmail Action');
const response = workflow.nodes.find(node => node.name === 'Respond to Website');
assert.deepEqual(JSON.parse(new Function('return ' + response.parameters.responseBody.slice(3, -2))()), { accepted: true });
assert.ok(workflow.nodes.every(node => !/messages\/send|drafts\/send/.test(JSON.stringify(node))));
const sendNodes = workflow.nodes.filter(node => node.parameters.operation === 'send');
assert.equal(sendNodes.length, 1);
assert.equal(sendNodes[0].name, 'Notify Draft Reviewer');
assert.equal(sendNodes[0].parameters.sendTo, "={{ $('Gmail Read Agent Control').first().json.reviewer_email }}");
assert.deepEqual(workflow.connections['Queue Approval'].main[0].map(edge => edge.node), ['Notify Draft Reviewer']);
const buildDraft = new Function('$json', '$', workflow.nodes.find(node => node.name === 'Build Draft Message').parameters.jsCode);
const event = { sender: 'buyer@example.test', subject: 'Consulta', messageId: '<fixture@example.test>', thread: 'fixture-thread' };
const draft = buildDraft({ language: 'es' }, () => ({ item: { json: event } })).json.message;
assert.equal(draft.threadId, 'fixture-thread');
const mime = Buffer.from(draft.raw, 'base64url').toString();
assert.match(mime, /^To: buyer@example[.]test\r\n/);
assert.match(mime, /In-Reply-To: <fixture@example[.]test>/);
assert.match(Buffer.from(mime.split('\r\n\r\n')[1], 'base64').toString(), /^Gracias/);
const signed = buildDraft({ language: 'en', signature: 'Regards,\nFour Islands Sales' }, () => ({ item: { json: event } })).json.message;
assert.equal(Buffer.from(Buffer.from(signed.raw, 'base64url').toString().split('\r\n\r\n')[1], 'base64').toString(),
  'Thank you for your inquiry. We received your request and will review it.\n\nRegards,\nFour Islands Sales');
console.log('Spanish draft MIME and draft-only workflow checks passed.');

const condition = name => new Function('$', 'return ' + workflow.nodes.find(node => node.name === name)
  .parameters.conditions.conditions[0].leftValue.slice(3, -2));
for (const source of ['Gmail', 'Website']) {
  assert.equal(workflow.connections[source + ' Intake'].main[0][0].node, source + ' Read Agent Control');
  const allowed = new Function('$json', 'return ' + workflow.nodes.find(node => node.name === source + ' Agents Allowed')
    .parameters.conditions.conditions[0].leftValue.slice(3, -2));
  assert.deepEqual(['paused', 'shadow', 'draft', 'send'].map(mode => allowed({mode})), [false, true, true, true]);
}
assert.equal(workflow.connections['Website Agents Allowed'].main[1][0].node, 'Respond Agents Paused');
assert.equal(workflow.nodes.find(node => node.name === 'Respond Agents Paused').parameters.options.responseCode, 423);
assert.equal(workflow.connections['Gmail Agents Allowed'].main[1], undefined, 'paused Gmail intake stops');
// Shadow mode stops before any Gmail label, draft or notification.
assert.deepEqual(workflow.connections['Prepare Gmail Action'].main[0].map(edge => edge.node), ['Draft Mode']);
assert.deepEqual(workflow.connections['Draft Mode'].main, [[{node: 'List Gmail Labels', type: 'main', index: 0}]]);
const control = mode => () => ({first: () => ({json: {mode, reviewer_email: null}})});
assert.equal(condition('Draft Mode')(control('shadow')), false);
assert.equal(condition('Draft Mode')(control('draft')), true);
assert.equal(condition('Draft Mode')(control('send')), true);
assert.match(workflow.nodes.find(node => node.name === 'Eligible Draft').parameters.conditions.conditions[0].leftValue,
  /reviewer_email/);
console.log('Intake agent-control gates and shadow mode verified.');
