// The news email: plain text from aviation.claim_agent_notifications(), sent only to the operator's reviewer address.
const items = (typeof $json.items === 'string' ? JSON.parse($json.items) : $json.items) ?? [];
const total = Number($json.total);
const deals = [...new Set(items.map(item => item.deal_id))];
const name = id => { const item = items.find(i => i.deal_id === id); return id ? `#${id} ${item.part}` : 'no deal'; };
const lines = deals.flatMap(id => [
  id ? `Deal ${name(id)} for ${items.find(i => i.deal_id === id).buyer}` : 'Not linked to a deal',
  ...items.filter(item => item.deal_id === id).map(item => `- ${item.label}${item.detail ? ': ' + item.detail.replace(/\s+/g, ' ') : ''}`),
  ...(id ? [`https://fourislands.net/panel/aviation-deals/${id}`] : []), '',
]);
if (total > items.length) lines.push(`And ${total - items.length} more: https://fourislands.net/panel/aviation-deals/board`);
const subject = 'Agent news: ' + (total === 1 ? `${items[0].label}, ${name(deals[0])}`
  : `${total} updates, ${deals.slice(0, 3).map(name).join(', ')}${deals.length > 3 ? ' and others' : ''}`);
const body = lines.join('\n').trim();
const address = String($json.recipient ?? '').trim();
if (!items.length || !/^[^\s<>@,;:"]+@[^\s<>@,;:"]+[.][A-Za-z]{2,}$/.test(address)) return {json: {message: null, subject, body}};
const raw = [
  'To: ' + address,
  'Subject: =?UTF-8?B?' + Buffer.from(subject).toString('base64') + '?=',
  'MIME-Version: 1.0',
  'Content-Type: text/plain; charset=UTF-8',
  'Content-Transfer-Encoding: base64',
  '',
  Buffer.from(body).toString('base64'),
].join('\r\n');
return {json: {message: {raw: Buffer.from(raw).toString('base64url')}, subject, body}};
