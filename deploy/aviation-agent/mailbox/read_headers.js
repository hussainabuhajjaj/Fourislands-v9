// Gmail metadata -> the fields the deal matcher and labeller need.
const header = name => ($json.payload?.headers ?? []).find(h => h.name.toLowerCase() === name.toLowerCase())?.value ?? '';
const from = header('From');
const sender = (from.match(/<([^<>\s]+@[^<>\s]+)>/)?.[1] ?? from.match(/[^\s<>"]+@[^\s<>"]+/)?.[0] ?? '').toLowerCase();
const bulkCategories = ['CATEGORY_PROMOTIONS', 'CATEGORY_SOCIAL', 'CATEGORY_FORUMS', 'CATEGORY_UPDATES'];
return {json: {
  id: $json.id, thread: $json.threadId, sender, subject: header('Subject').slice(0, 500),
  bulk: header('List-Unsubscribe') !== '' || ($json.labelIds ?? []).some(label => bulkCategories.includes(label)),
}};
