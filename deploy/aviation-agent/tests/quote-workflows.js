const assert = require('node:assert/strict');
const { readFileSync, writeFileSync } = require('node:fs');
const { join } = require('node:path');
const http = require('node:http');

const [directory, mode, origin] = process.argv.slice(2);
const intakeText = 'Please quote 2 units of QA-123 in NE condition.';
const intakeClassification = {
    category: 'buy_request', confidence: 1, language: 'en', aog: false,
    parts: [{ part_number: 'QA-123', quantity: 2, condition: 'NE', certs_required: [] }],
};
const intakeInput = {
    id: 'fixture-intake', threadId: 'fixture-thread',
    payload: {
        headers: [{ name: 'From', value: 'buyer@example.test' }, { name: 'Subject', value: 'Parts request' }],
        mimeType: 'text/plain', body: { data: Buffer.from(intakeText).toString('base64url') },
    },
};
const cases = [
    ['margin', 'workflow.json', { deal_id: 41, supplier_quote_id: 12 }, '/api/aviation/quotes'],
    ['reply', 'supplier-reply-workflow.json', { rfq_id: 17, gmail_id: 'fixture' }, '/api/aviation/supplier-quotes'],
    ['rfq', 'supplier-rfq-workflow.json', { rfq_id: 17, deal_id: 41 }, '/api/aviation/supplier-rfqs/17/export'],
    ['invoice', 'purchase-order-workflow.json', { purchase_order_id: 22 }, '/api/aviation/purchase-orders/22/convert'],
    ['purchase', 'supplier-purchase-workflow.json', { supplier_purchase_id: 23 }, '/api/aviation/supplier-purchases/23/export'],
    ['export', 'export-workflow.json', { quote_id: 31 }, '/api/aviation/quotes/31/export'],
    ['dashboard', 'dashboard-gmail-draft-workflow.json', { body: { quote_id: 32 }, headers: { 'x-fourislands-draft-token': 'fixture-inbound' } }, '/api/aviation/quotes/32/export'],
    ['verified', '../sourcing/verified-reply.json', { rfq_id: 17, gmail_id: 'fixture', sender: 'supplier@example.test', outcome: 'no_bid', ignored: true }, '/fixture/reply'],
    ['followup', '../sourcing/follow-ups.json', {}, '/fixture/due'],
    ['intake', '../intake/workflow.json', intakeInput, '/fixture/intake'],
    ['sourcing', '../sourcing/workflow.json', { deal_id: 41, approved_supplier_ids: [23] }, '/fixture/claim-rfqs'],
];

if (mode === 'generate') {
    const credentials = [{ id: 'fixtureHeader0001', name: 'Fixture API', type: 'httpHeaderAuth', data: { name: 'Authorization', value: 'Bearer fixture-api' } }];
    writeFileSync(join(directory, 'credentials.json'), JSON.stringify(credentials));
    const workflows = cases.map(([name, file, input]) => {
        const workflow = JSON.parse(readFileSync(join(__dirname, '../quote', file)));
        workflow.id = 'fixtureFourislands' + name;
        if (name === 'intake') {
            const retained = new Set(['Gmail Intake', 'Prepare Intake', 'Needs Classifier', 'Classify', 'Read Classification', 'Record Intake']);
            workflow.nodes = workflow.nodes.filter(node => retained.has(node.name));
            for (const key of Object.keys(workflow.connections)) {
                if (!retained.has(key) || key === 'Record Intake') delete workflow.connections[key];
            }
            workflow.connections['Gmail Intake'].main[0][0].node = 'Prepare Intake';
        }
        const trigger = workflow.nodes[0];
        const target = workflow.connections[trigger.name].main[0][0];
        Object.assign(trigger, { type: 'n8n-nodes-base.manualTrigger', typeVersion: 1, parameters: {} });
        workflow.nodes.push({
            name: 'Fixture Input', id: 'fixture-input', type: 'n8n-nodes-base.code', typeVersion: 2, position: [180, 180],
            parameters: { jsCode: 'return [{ json: ' + JSON.stringify(input) + ' }];' },
        });
        workflow.connections[trigger.name].main[0][0] = { ...target, node: 'Fixture Input' };
        workflow.connections['Fixture Input'] = { main: [[target]] };
        const boundaries = {
            'Record Supplier Reply': ['/fixture/reply', '={{ JSON.stringify($json) }}'],
            'Find Due Follow-ups': ['/fixture/due', '={{ JSON.stringify({}) }}'],
            'Email Sourcing Reviewer': ['/fixture/reminder', '={{ JSON.stringify($json) }}'],
            'Record Intake': ['/fixture/intake', '={{ JSON.stringify($json) }}'],
            'Read Agent Control': ['/fixture/agent-control', '={{ JSON.stringify({}) }}'],
            'Claim Supplier RFQs': ['/fixture/claim-rfqs'],
            'Record Supplier Gmail Draft': ['/fixture/record-supplier-draft'],
        };
        for (const node of workflow.nodes.filter(node => boundaries[node.name])) {
            const [path, body] = boundaries[node.name];
            const jsonBody = body ?? node.parameters.options.queryReplacement.replace(/^=\{\{ (.*) \}\}$/, '={{ JSON.stringify($1) }}');
            Object.assign(node, {
                type: 'n8n-nodes-base.httpRequest', typeVersion: 4.2,
                parameters: { method: 'POST', url: origin + path, sendBody: true, specifyBody: 'json', jsonBody },
            });
            delete node.credentials;
        }
        for (const node of workflow.nodes.filter(node => node.name === 'Restore Trigger Input')) {
            node.parameters.jsCode = "return $('Fixture Input').all();";
        }
        for (const node of workflow.nodes.filter(node => node.type === 'n8n-nodes-base.httpRequest')) {
            const parameters = node.parameters;
            if (parameters.url.startsWith(origin + '/fixture/')) continue;
            if (parameters.url === 'https://api.openai.com/v1/chat/completions') {
                parameters.url = origin + '/openai/v1/chat/completions';
                node.credentials = { httpHeaderAuth: { id: 'fixtureHeader0001', name: 'Fixture API' } };
            } else if (parameters.url === 'https://gmail.googleapis.com/gmail/v1/users/me/drafts') {
                parameters.url = origin + '/gmail/v1/users/me/drafts';
                parameters.authentication = 'none';
                delete parameters.nodeCredentialType;
            } else {
                assert.ok(parameters.url.includes('https://fourislands.net/api/aviation/'), parameters.url);
                parameters.url = parameters.url.replace('https://fourislands.net', origin);
                node.credentials = { httpHeaderAuth: { id: 'fixtureHeader0001', name: 'Fixture API' } };
            }
        }
        return workflow;
    });
    writeFileSync(join(directory, 'workflows.json'), JSON.stringify(workflows));
} else {
    const requests = [];
    const saved = new Set();
    const failures = [];
    const calls = path => requests.filter(request => request === path).length;
    http.createServer(async (request, response) => {
        response.setHeader('Content-Type', 'application/json');
        try {
            if (request.url === '/verify') {
                assert.deepEqual(failures, []);
                for (const [name, , , path] of cases) {
                    assert.equal(calls(path), ['export', 'dashboard'].includes(name) ? 2 : 1, name);
                }
                assert.equal(calls('/gmail/v1/users/me/drafts'), 3);
                assert.equal(calls('/fixture/record-supplier-draft'), 1);
                assert.equal(calls('/fixture/reminder'), 1);
                assert.equal(calls('/fixture/agent-control'), 3, 'sourcing, verified reply and follow-up read the agent control');
                assert.equal(calls('/openai/v1/chat/completions'), 1);
                assert.ok(requests.indexOf('/openai/v1/chat/completions') < requests.indexOf('/fixture/intake'));
                assert.deepEqual([...saved].sort(), [31, 32]);
                response.end(JSON.stringify({ passed: cases.length }));
                return;
            }
            assert.equal(request.method, 'POST');
            let raw = '';
            for await (const chunk of request) raw += chunk;
            const body = raw ? JSON.parse(raw) : null;
            const path = request.url;
            if (path !== '/gmail/v1/users/me/drafts' && !path.startsWith('/fixture/')) {
                assert.equal(request.headers.authorization, 'Bearer fixture-api');
            }
            requests.push(path);
            const candidate = cases.find(entry => entry[3] === path);
            const quote = /^\/api\/aviation\/quotes\/(31|32)\/(export|gmail-draft)$/.exec(path);
            if (path === '/openai/v1/chat/completions') {
                assert.equal(body.model, 'gpt-4.1-mini');
                assert.equal(body.store, false);
                assert.equal(body.response_format.type, 'json_schema');
                assert.equal(body.response_format.json_schema.strict, true);
                assert.deepEqual(JSON.parse(body.messages.find(message => message.role === 'user').content),
                    { subject: 'Parts request', body: intakeText });
                if (process.env.FOURISLANDS_TEST_OPENAI_KEY) {
                    const upstream = await fetch('https://api.openai.com/v1/chat/completions', {
                        method: 'POST', body: raw, signal: AbortSignal.timeout(30000), redirect: 'error',
                        headers: {
                            Authorization: 'Bearer ' + process.env.FOURISLANDS_TEST_OPENAI_KEY,
                            'Content-Type': 'application/json',
                        },
                    });
                    assert.ok(upstream.ok, 'Live classifier returned HTTP ' + upstream.status);
                    response.end(await upstream.text());
                } else {
                    response.end(JSON.stringify({ choices: [{ finish_reason: 'stop', message: { content: JSON.stringify(intakeClassification) } }] }));
                }
            } else if (path === '/fixture/intake') {
                const { confidence, ...classification } = body.classification;
                assert.ok(typeof confidence === 'number' && confidence >= 0 && confidence <= 1);
                assert.deepEqual({ ...body, classification: { ...classification, confidence: 1 } }, {
                    source: 'gmail', id: 'fixture-intake', thread: 'fixture-thread',
                    sender: 'buyer@example.test', classification: intakeClassification,
                });
                response.end('{}');
            } else if (path === '/fixture/reply') {
                assert.deepEqual(body, { rfq_id: 17, gmail_id: 'fixture', sender: 'supplier@example.test', outcome: 'no_bid' });
                response.end('{"applied_rfq_id":17}');
            } else if (path === '/fixture/agent-control') {
                response.end(JSON.stringify({ mode: 'draft', reviewer_email: 'reviewer@example.test' }));
            } else if (path === '/fixture/due') {
                response.end('[{"rfq_id":17,"deal_id":41,"follow_up_number":2}]');
            } else if (path === '/fixture/reminder') {
                assert.deepEqual(body, { subject: 'Supplier RFQs due for follow-up (1)', body: 'RFQ 17 · deal 41 · follow-up 2' });
                response.end('{}');
            } else if (path === '/fixture/claim-rfqs') {
                assert.deepEqual(body, [41, '{23}']);
                response.end(JSON.stringify({
                    rfq_id: 17, supplier_email: 'supplier@example.test',
                    subject: 'RFQ 17', message: 'Please quote QA-123.',
                }));
            } else if (path === '/fixture/record-supplier-draft') {
                assert.deepEqual(body, [17, 'draft-supplier-17']);
                response.end('{"rfq_id":17}');
            } else if (path === '/gmail/v1/users/me/drafts') {
                if (/^fixture-pdf-(31|32)$/.test(body.message.raw)) {
                    response.end(JSON.stringify({ id: body.message.raw.replace('fixture-pdf-', 'draft-') }));
                } else {
                    const [headers, payload] = Buffer.from(body.message.raw, 'base64url').toString().split('\r\n\r\n');
                    assert.match(headers, /^To: supplier@example\.test\r\n/);
                    assert.match(headers, /^Subject: =\?UTF-8\?B\?UkZRIDE3\?=$/m);
                    assert.equal(Buffer.from(payload, 'base64').toString(), 'Please quote QA-123.');
                    response.end('{"id":"draft-supplier-17"}');
                }
            } else if (quote?.[2] === 'export') {
                const id = Number(quote[1]);
                response.end(JSON.stringify(saved.has(id)
                    ? { quote_id: id, gmail_draft_id: 'draft-' + id }
                    : { quote_id: id, gmail: { message: { raw: 'fixture-pdf-' + id } } }));
            } else if (quote?.[2] === 'gmail-draft') {
                const id = Number(quote[1]);
                assert.equal(body.gmail_draft_id, 'draft-' + id);
                assert.equal(saved.has(id), false);
                saved.add(id);
                response.end('{}');
            } else {
                assert.ok(candidate, path);
                if (['margin', 'reply'].includes(candidate[0])) assert.deepEqual(body, candidate[2]);
                if (candidate[0] === 'rfq') assert.deepEqual(body, { deal_id: candidate[2].deal_id });
                response.end('{}');
            }
        } catch (failure) {
            failures.push(failure.message);
            response.statusCode = 422;
            response.end(JSON.stringify({ error: failure.message }));
        }
    }).listen(0, '127.0.0.1', function () {
        writeFileSync(join(directory, 'port'), String(this.address().port));
    });
}
