const assert = require('node:assert/strict');
const workflow = require('./dashboard-gmail-draft-workflow.json');

const parameters = name => workflow.nodes.find(node => node.name === name).parameters;
const validate = new Function('$json', parameters('Validate Dashboard Quote').jsCode);
const requirePayload = new Function('$input', parameters('Require New Gmail Payload').jsCode);

const webhook = parameters('Dashboard Draft Request');
assert.equal(webhook.httpMethod, 'POST');
assert.equal(webhook.authentication, 'headerAuth');
assert.deepEqual(validate({
    body: { quote_id: 42, email: 'fixture@example.test' },
    headers: { 'x-fourislands-draft-token': 'fixture-secret' },
}), [{ json: { quote_id: 42 } }]);
for (const body of [{}, { quote_id: '42' }, { quote_id: 0 }, { quote_id: Number.MAX_SAFE_INTEGER + 1 }]) {
    assert.throws(() => validate({ body }), /Invalid buyer quote reference/);
}

const newDraft = { json: { gmail: { message: { raw: 'fixture-mime' } } } };
const savedDraft = { json: { gmail_draft_id: 'fixture-draft' } };
assert.deepEqual(requirePayload({ all: () => [savedDraft, newDraft] }), [newDraft]);
assert.deepEqual(requirePayload({ all: () => [savedDraft] }), []);
const gmail = parameters('Create Quote Gmail Draft');
assert.equal(gmail.method, 'POST');
assert.equal(gmail.url, 'https://gmail.googleapis.com/gmail/v1/users/me/drafts');
assert.match(parameters('Record Quote Gmail Draft').jsonBody, /gmail_draft_id: \$json\.id/);

console.log('Dashboard draft header auth, input isolation, replay and draft-only endpoint passed.');
