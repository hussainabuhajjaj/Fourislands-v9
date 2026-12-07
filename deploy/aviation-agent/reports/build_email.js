// The report email: plain text from aviation.agent_report(), sent only to the operator's reviewer address.
const {period, period_end: periodEnd, recipient, report} = $json;
const r = typeof report === 'string' ? JSON.parse(report) : report;
const day = value => String(value ?? '').slice(0, 16).replace('T', ' ');
const words = value => String(value).replace(/[_:]/g, ' ').replace(/^\w/, c => c.toUpperCase());
const pairs = object => Object.entries(object ?? {}).map(([key, value]) => `${words(key)}: ${value}`).join(', ') || 'none';
const money = rows => rows.length ? rows.map(m => `${m.count} (${m.currency} ${Number(m.value).toFixed(2)}, margin ${m.currency} ${Number(m.margin).toFixed(2)})`).join('; ') : 'none';
const title = {day: 'Daily', week: 'Weekly', month: 'Monthly'}[period] + ' agent report';
const lines = [
  `${title}: ${day(r.from)} to ${day(r.to)} UTC`, '',
  'DEALS',
  `New: ${r.deals.new.length}. Won (PO received): ${r.deals.won}. Lost or cancelled: ${r.deals.lost}.`,
  ...r.deals.new.map(d => `  #${d.id} ${d.part} for ${d.buyer} (${words(d.status)})`),
  `Moved to: ${pairs(r.deals.status_changes)}`,
  `Open now: ${pairs(r.deals.open_by_status)}`,
  `No activity for 3 days: ${r.deals.stuck.length ? r.deals.stuck.map(d => `#${d.id} ${d.part} (${words(d.status)})`).join(', ') : 'none'}`, '',
  'SUPPLIERS AND RFQS',
  `RFQs sent: ${r.suppliers.rfqs_sent} (answered ${r.suppliers.rfqs_answered}). Declined: ${r.suppliers.declined}. `
    + `Suggested: ${r.suppliers.suggested}. No reply after 3 days: ${r.suppliers.no_reply_3_days}.`,
  ...r.suppliers.offers.map(o => `  Deal #${o.deal_id}: ${o.supplier}, ${o.price === null ? 'no price' : `${o.currency} ${Number(o.price).toFixed(2)}`}`
    + `${o.condition ? ', ' + o.condition : ''}${o.lead_time_days === null ? '' : `, ${o.lead_time_days} days`}`), '',
  'MONEY',
  `Quotes sent: ${money(r.money.quotes_sent)}`,
  `Orders won: ${money(r.money.orders_won)}`,
  `Supplier POs still in draft: ${r.money.open_supplier_purchases}`, '',
  'AGENTS',
  `Drafts made: ${pairs(r.agents.drafts_made)}. Messages sent: ${r.agents.messages_sent}. Waiting for you: ${r.agents.pending_approvals}.`,
  `Actions: ${pairs(r.agents.actions)}`,
  `Errors and items needing review: ${r.agents.problem_count}`,
  ...r.agents.problems.map(p => `  ${day(p.occurred_at)} ${words(p.action)} (${p.actor}${p.deal_id ? ', deal #' + p.deal_id : ''})${p.note ? ': ' + p.note : ''}`),
];
const body = lines.join('\n');
const address = String(recipient ?? '').trim();
if (!/^[^\s<>@,;:"]+@[^\s<>@,;:"]+[.][A-Za-z]{2,}$/.test(address)) {
  return {json: {period, period_end: periodEnd, message: null, body}};
}
const raw = [
  'To: ' + address,
  'Subject: =?UTF-8?B?' + Buffer.from(`${title} ${day(r.to).slice(0, 10)}`).toString('base64') + '?=',
  'MIME-Version: 1.0',
  'Content-Type: text/plain; charset=UTF-8',
  'Content-Transfer-Encoding: base64',
  '',
  Buffer.from(body).toString('base64'),
].join('\r\n');
return {json: {period, period_end: periodEnd, message: {raw: Buffer.from(raw).toString('base64url')}, body}};
