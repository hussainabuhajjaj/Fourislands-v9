// A reply draft in the supplier's thread: to whoever wrote (or their Reply-To), threaded by Message-ID.
// A chase replies to our own sent RFQ, so its recipient comes from the claim instead. So does a question to the buyer
// (new_subject), which starts a new email unless the buyer wrote to us from that address.
const claim = $('Claim Follow-ups').item.json;
const header = name => ($json.payload?.headers ?? []).find(h => h.name?.toLowerCase() === name)?.value ?? '';
const fresh = claim.new_subject && !header('from').toLowerCase().includes(claim.recipient.toLowerCase());
const to = (claim.recipient ?? claim.supplier_email ?? (header('reply-to') || header('from'))).replace(/[\r\n]/g, ' ').trim();
const address = to.match(/<([^<>\s]+@[^<>\s]+)>/)?.[1] ?? to;
if ((!$json.threadId && !fresh) || !/^[^\s<>@,;:"]+@[^\s<>@,;:"]+[.][A-Za-z]{2,}$/.test(address) || !claim.body) {
  return {json: {gmail_id: claim.gmail_id, rfq_id: claim.rfq_id, question_id: claim.question_id, draft: null}};  // nothing created: the claim is retried later
}
const original = (fresh ? claim.new_subject : header('subject')).replace(/[\r\n]/g, ' ').trim();
const subject = fresh || /^re:/i.test(original) ? original : 'Re: ' + original;
const messageId = (fresh ? '' : header('message-id')).replace(/[\r\n]/g, '').trim();
const references = (header('references').replace(/[\r\n]/g, ' ') + ' ' + messageId).trim();
const raw = [
  'To: ' + address,
  'Subject: =?UTF-8?B?' + Buffer.from(subject).toString('base64') + '?=',
  ...(messageId ? ['In-Reply-To: ' + messageId, 'References: ' + references] : []),
  'MIME-Version: 1.0',
  'Content-Type: text/plain; charset=UTF-8',
  'Content-Transfer-Encoding: base64',
  '',
  Buffer.from(claim.body).toString('base64'),
].join('\r\n');
return {json: {gmail_id: claim.gmail_id, rfq_id: claim.rfq_id, question_id: claim.question_id,
  draft: {message: {raw: Buffer.from(raw).toString('base64url'), ...(fresh ? {} : {threadId: $json.threadId})}}}};
