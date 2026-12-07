const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const read = name => fs.readFileSync(path.join(__dirname, name), 'utf8');
const workflow = JSON.parse(read('workflow.json'));
const next = name => workflow.connections[name].main[0].map(link => link.node);
const expression = (node, field) => new Function('$json', '$', 'return ' + workflow.nodes.find(n => n.name === node)
  .parameters.options[field].slice(3, -2));

assert.equal(workflow.active, false);
assert.deepEqual(next('Every 15 Minutes'), ['Claim Reports']);
assert.deepEqual(next('Build Report Email'), ['Send Report']);
assert.deepEqual(next('Send Report'), ['Record Report']);
assert.deepEqual(next('On Workflow Error'), ['Record Error']);
assert.deepEqual(workflow.nodes.filter(n => /gmail/.test(n.parameters.url ?? '')).map(n => n.name), ['Send Report']);

const report = {
  from: '2026-12-06T00:00:00+00:00', to: '2026-12-07T00:00:00+00:00',
  deals: {new: [{id: 10, part: '1221235-17', buyer: 'AOG Global', status: 'rfq_sent'}], status_changes: {rfq_sent: 1},
    won: 0, lost: 0, open_by_status: {rfq_sent: 1}, stuck: []},
  suppliers: {rfqs_sent: 5, rfqs_answered: 1, declined: 0, suggested: 3, no_reply_3_days: 4,
    offers: [{deal_id: 10, supplier: 'Multiflight', price: 8695, currency: 'USD', condition: 'NE', lead_time_days: 90}]},
  money: {quotes_sent: [], orders_won: [{currency: 'USD', count: 1, value: 1176.48, margin: 176.48}], open_supplier_purchases: 1},
  agents: {actions: {'agent:supplier-replies': 2}, drafts_made: {supplier_follow_up: 2}, messages_sent: 0, pending_approvals: 1,
    problem_count: 1, problems: [{occurred_at: '2026-12-06T15:09:00+00:00', deal_id: null, actor: 'n8n:Aviation Intake',
      action: 'workflow_error', note: 'Get Message: Gmail returned 401'}]},
};
const build = json => new Function('$json', read('build_email.js'))(json).json;
const mail = build({period: 'day', period_end: report.to, recipient: 'operator@example.test', report: JSON.stringify(report)});
for (const line of ['Daily agent report: 2026-12-06 00:00 to 2026-12-07 00:00 UTC', '  #10 1221235-17 for AOG Global (Rfq sent)',
  '  Deal #10: Multiflight, USD 8695.00, NE, 90 days', 'Orders won: 1 (USD 1176.48, margin USD 176.48)',
  'Drafts made: Supplier follow up: 2. Messages sent: 0. Waiting for you: 1.',
  '  2026-12-06 15:09 Workflow error (n8n:Aviation Intake): Get Message: Gmail returned 401']) {
  assert.ok(mail.body.split('\n').includes(line), line);
}
const raw = Buffer.from(mail.message.raw, 'base64url').toString();
assert.match(raw, /^To: operator@example.test\r\n/);
assert.match(raw, /Subject: =\?UTF-8\?B\?/);
assert.equal(build({period: 'week', period_end: report.to, recipient: 'x\r\nBcc: a@b.c', report}).message, null, 'no header injection');

const recorded = expression('Record Report', 'queryReplacement');
const built = () => ({item: {json: {period: 'day', period_end: report.to}}});
assert.deepEqual(recorded({id: 'm1'}, built), ['day', report.to, 'm1', null]);
assert.deepEqual(recorded({error: {message: 'Forbidden'}}, built), ['day', report.to, null, 'Forbidden']);
const error = expression('Record Error', 'queryReplacement');
assert.deepEqual(error({workflow: {name: 'Aviation Intake'}, execution: {id: 77, lastNodeExecuted: 'Get Message', error: {message: '401'}}}),
  ['Aviation Intake', 'Get Message', '401', '77']);
assert.deepEqual(error({}), [null, null, null, null]);
console.log('Agent reports workflow verified.');
