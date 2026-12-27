// n8n Code node. This file is embedded by build_workflow.py.
// A company with more posts than this in one feed is advertising, not buying (AERVIQ: 25 of 31 on 2026-12-25).
const BULK = 10;
const posts = $input.all().map(({json}) => ({
  company: (json.title ?? '').match(/^(.+?) posted Parts Wanted$/)?.[1].trim() ?? null,
  text: (json.content ?? '').replace(/<br\s*\/?>/gi, '\n'),
}));
const count = company => posts.filter(post => post.company === company).length;
const items = posts.filter(post => post.company && count(post.company) <= BULK).flatMap(({company, text}) => {
  const part_number = text.match(/^\s*Looking for Part Number:\s*(\S+)\s+Description:/i)?.[1];
  const quantity = text.match(/\bQuantity(?: needed)?:[ \t]*(\d+)[ \t]*$/im)?.[1];
  const condition = text.match(/^Condition\/Capability Code:[ \t]*(.+)$/im)?.[1].trim();
  return part_number && quantity && condition ? [{part_number, quantity: Number(quantity), condition, buyer_company: company}] : [];
});
return items.length ? [{json: {event_key: 'stockmarket-feed', items}}] : [];
