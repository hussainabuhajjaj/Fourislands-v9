// The company's Contact page: the link its home page gives, on the same site only, or the usual address.
return $input.all().map((item, index) => {
  const site = $('Is Candidate').itemMatching(index).json.site;
  const html = typeof item.json.data === 'string' ? item.json.data : '';
  const links = [...html.matchAll(/<a\b[^>]*?\shref\s*=\s*["']([^"'\s#?]+)/gi)].map(match => match[1])
    .filter(link => /contact|kontakt/i.test(link) && !/^(mailto|tel|javascript):/i.test(link))
    .map(link => /^\/\//.test(link) ? 'https:' + link : /^https?:/i.test(link) ? link.replace(/^http:/i, 'https:')
      : 'https://' + site + '/' + link.replace(/^(\.?\/)+/, ''))
    .filter(link => {
      const host = (/^https:\/\/([a-z0-9.-]+)(?:\/|$)/i.exec(link) || [])[1]?.toLowerCase();
      return host === site || host === 'www.' + site;
    });
  return {json: {contact_url: links[0] || 'https://' + site + '/contact'}, pairedItem: index};
});
