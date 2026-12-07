const assert = require('node:assert/strict');
const workflow = require('./workflow.json');

const buildNode = workflow.nodes.find(node => node.name === 'Build Supplier Draft');
const createNode = workflow.nodes.find(node => node.name === 'Create Supplier Gmail Draft');
const build = new Function('$json', buildNode.parameters.jsCode);
const input = {
  rfq_id: 42,
  supplier_email: 'supplier@example.test',
  subject: 'RFQ 42',
  message: 'Please quote TEST-123.',
};

assert.equal(workflow.active, false);
assert.equal(createNode.parameters.method, 'POST');
assert.equal(createNode.parameters.url, 'https://gmail.googleapis.com/gmail/v1/users/me/drafts');
assert.ok(workflow.nodes.every(node => node.parameters.operation !== 'send'));

const mime = Buffer.from(build(input).json.message.raw, 'base64url').toString();
const [headers, body] = mime.split('\r\n\r\n');
assert.match(headers, /^To: supplier@example\.test\r\n/);
assert.match(headers, /^Subject: =\?UTF-8\?B\?UkZRIDQy\?=$/m);
assert.equal(Buffer.from(body, 'base64').toString(), input.message);
assert.throws(() => build({...input, supplier_email: 'supplier@example.test\r\nBcc: x@x.test'}), /Invalid supplier address/);
console.log('Supplier Gmail draft MIME and endpoint verified.');

const reminders = require('./follow-ups.json');
const replies = require('./verified-reply.json');
const reminderNode = reminders.nodes.find(node => node.name === 'Build Internal Reminder');
const sendNode = reminders.nodes.find(node => node.parameters.operation === 'send');
const replyNode = replies.nodes.find(node => node.name === 'Validate Reply Input');
const buildReminder = new Function('$input', reminderNode.parameters.jsCode);
const verifyReply = new Function('$json', replyNode.parameters.jsCode);

assert.equal(reminders.active, false);
assert.equal(replies.active, false);
assert.equal(sendNode.parameters.sendTo, "={{ $('Read Agent Control').first().json.reviewer_email }}");
assert.deepEqual(buildReminder({all: () => []}), []);
const reminder = buildReminder({all: () => [{json: {
  rfq_id: 42, deal_id: 5, follow_up_number: 2, supplier_email: 'supplier@example.test',
}}]});
assert.deepEqual(reminder, [{json: {
  subject: 'Supplier RFQs due for follow-up (1)', body: 'RFQ 42 · deal 5 · follow-up 2',
}}]);
const reply = {rfq_id: '42', gmail_id: 'abc123', sender: 'supplier@example.test', outcome: 'no_bid'};
assert.deepEqual(verifyReply(reply), {json: reply});
assert.throws(() => verifyReply({...reply, outcome: 'quote'}), /verified RFQ reply/);
assert.throws(() => verifyReply({...reply, sender: 'Invalid <buyer@example.test>'}), /verified RFQ reply/);
console.log('Internal follow-up digest and verified supplier reply inputs passed.');

const gates = {draft: [workflow, reminders], review: [replies]};
for (const [mode, flows] of Object.entries({draft: ['draft', 'send'], review: ['shadow', 'draft', 'send']})) {
  for (const flow of gates[mode]) {
    const trigger = flow.nodes.find(node => /Trigger$/.test(node.type) || node.type.endsWith('scheduleTrigger'));
    const read = flow.nodes.find(node => node.name === 'Read Agent Control');
    const check = flow.nodes.find(node => node.name === 'Agents Allowed');
    const restore = flow.nodes.find(node => node.name === 'Restore Trigger Input');
    assert.deepEqual(flow.connections[trigger.name].main, [[{node: read.name, type: 'main', index: 0}]], flow.name + ' starts at the gate');
    assert.equal(read.executeOnce, true);
    assert.match(read.parameters.query, /aviation\.agent_control\(\)/);
    const allowed = new Function('$json', 'return ' + check.parameters.conditions.conditions[0].leftValue.slice(3, -2));
    for (const state of ['paused', 'shadow', 'draft', 'send', undefined]) {
      assert.equal(allowed({mode: state}), flows.includes(state), flow.name + ' in ' + state);
    }
    assert.deepEqual(flow.connections[check.name].main, [[{node: restore.name, type: 'main', index: 0}]], 'false branch stops');
    assert.equal(restore.parameters.jsCode, 'return $(' + JSON.stringify(trigger.name) + ').all();');
  }
}
console.log('Agent-control gates verified.');

// Approved suppliers get their RFQ drafts without a manual start: every 5 minutes, through the same claim.
const schedule = workflow.nodes.find(node => node.name === 'Every 5 Minutes');
const awaiting = workflow.nodes.find(node => node.name === 'Approved Without Draft');
const claim = workflow.nodes.find(node => node.name === 'Claim Supplier RFQs');
assert.equal(schedule.type, 'n8n-nodes-base.scheduleTrigger');
assert.deepEqual(schedule.parameters.rule.interval, [{field: 'minutes', minutesInterval: 5}]);
assert.deepEqual(workflow.connections[schedule.name].main, [[{node: awaiting.name, type: 'main', index: 0}]]);
assert.deepEqual(workflow.connections[awaiting.name].main, [[{node: claim.name, type: 'main', index: 0}]]);
assert.match(awaiting.parameters.query, /aviation\.approved_rfqs_awaiting_draft\(\d+\)/);
const claimArgs = new Function('$json', 'return ' + claim.parameters.options.queryReplacement.slice(3, -2));
// PostgreSQL bigint[] arrives as strings; a manual start sends numbers.
assert.deepEqual(claimArgs({deal_id: '10', approved_supplier_ids: ['26', '27']}), ['10', '{26,27}']);
assert.deepEqual(claimArgs({deal_id: 10, approved_supplier_ids: [26]}), [10, '{26}']);
assert.throws(() => claimArgs({deal_id: 10, approved_supplier_ids: ['1); DROP']}), /Invalid supplier ID/);
console.log('RFQ auto-start verified.');
