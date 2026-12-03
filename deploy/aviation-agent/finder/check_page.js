// Keeps a supplier only when its page, fetched by us, shows the exact part number and the email belongs to it:
// written on the page, or on the page's own domain. A search result alone is never taken as evidence.
const kept = [];
$input.all().forEach((item, index) => {
  const candidate = $('Is Candidate').itemMatching(index).json;
  const page = typeof item.json.data === 'string' ? item.json.data : '';
  if (item.json.error || !page) return;

  const chars = candidate.part_number.toUpperCase().replace(/[^A-Z0-9./_]/g, '').split('');
  const pattern = new RegExp('(?<![A-Z0-9])' + chars.map(c => c.replace(/[.]/g, '\\.')).join('[\\s\\u2010-\\u2014-]?') + '(?![A-Z0-9])', 'i');
  if (!chars.length || !pattern.test(page)) return;

  const domain = candidate.email.split('@')[1];
  const host = new URL(candidate.source_url).hostname.toLowerCase().replace(/^www\./, '');
  const onPage = page.toLowerCase().includes(candidate.email);
  if (!onPage && host !== domain && !host.endsWith('.' + domain)) return;

  kept.push({json: candidate});
});
return kept;
