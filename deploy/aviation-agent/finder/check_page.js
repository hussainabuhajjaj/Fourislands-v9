// Keeps a supplier only when its page, fetched by us, shows the exact part number and the email belongs to it:
// written on the page, or on the page's own domain. A search result alone is never taken as evidence.
// Every candidate goes on with passed and reason, so the search note can say why one was dropped.
return $input.all().map((item, index) => {
  const candidate = $('Is Candidate').itemMatching(index).json;
  const verdict = reason => ({json: {...candidate, passed: !reason, reason}});
  const page = typeof item.json.data === 'string' ? item.json.data : '';
  if (item.json.error || !page) return verdict('page did not open');

  const chars = candidate.part_number.toUpperCase().replace(/[^A-Z0-9./_]/g, '').split('');
  const pattern = new RegExp('(?<![A-Z0-9])' + chars.map(c => c.replace(/[.]/g, '\\.')).join('[\\s\\u2010-\\u2014-]?') + '(?![A-Z0-9])', 'i');
  if (!chars.length || !pattern.test(page)) return verdict('part number not on the page');

  const domain = candidate.email.split('@')[1];
  const host = candidate.source_url.split('/')[2].split(':')[0].toLowerCase().replace(/^www\./, '');  // no URL global in n8n
  const onPage = page.toLowerCase().includes(candidate.email);
  if (!onPage && host !== domain && !host.endsWith('.' + domain)) return verdict('email not on the page or its website');

  return verdict(null);
});
