// Gmail metadata -> the fields the deal matcher and labeller need.
const header = name => ($json.payload?.headers ?? []).find(h => h.name.toLowerCase() === name.toLowerCase())?.value ?? '';
const from = header('From');
const sender = (from.match(/<([^<>\s]+@[^<>\s]+)>/)?.[1] ?? from.match(/[^\s<>"]+@[^\s<>"]+/)?.[0] ?? '').toLowerCase();
const bulkCategories = ['CATEGORY_PROMOTIONS', 'CATEGORY_SOCIAL', 'CATEGORY_FORUMS', 'CATEGORY_UPDATES'];
return {json: {
  id: $json.id, thread: $json.threadId, sender, subject: header('Subject').slice(0, 500),
  // Gmail's own receipt time, so the agents read each party's mail oldest first and act on the latest last.
  received: /^\d{10,14}$/.test($json.internalDate ?? '') ? new Date(Number($json.internalDate)).toISOString() : null,
  // Gmail files Google's security alerts under Updates; they must stay in the inbox (29 December).
  bulk: !sender.endsWith('@accounts.google.com')
    && (header('List-Unsubscribe') !== '' || ($json.labelIds ?? []).some(label => bulkCategories.includes(label))),
}};
