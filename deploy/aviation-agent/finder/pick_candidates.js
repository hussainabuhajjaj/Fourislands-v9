// One web-search response per claimed search -> one item per plausible supplier, then one "finish" item per search.
// The model output is untrusted: only well-formed https pages and emails not already on the deal go on.
const claims = $('Has Search').all();
const email = /^[^\s<>@,;:"]+@[^\s<>@,;:"]+\.[A-Za-z]{2,}$/;
const candidates = [], finishes = [];
// A company's website as a bare host: a real domain name, so never an IP address or an internal host.
const host = text => (/^(?:https?:\/\/)?(?:www\.)?((?:[a-z0-9-]+\.)+[a-z]{2,})(?:[\/?#:]|$)/i.exec(String(text || '').trim()) || [])[1]?.toLowerCase() || '';
const mailHosts = /^(gmail|googlemail|outlook|hotmail|live|yahoo|icloud|aol|proton|protonmail)\.|^app\.partsrfq\.com$/;
const plain = text => String(text || '').toLowerCase().replace(/[^a-z0-9]/g, '');

$input.all().forEach((item, index) => {
  const search = claims[index].json;
  const response = item.json;
  let suppliers = null, citations = [];
  if (!response.error && response.status === 'completed') {
    const texts = (response.output || []).filter(part => part.type === 'message')
      .flatMap(part => part.content || []).filter(part => part.type === 'output_text');
    const text = texts.map(part => part.text).join('');
    citations = texts.flatMap(part => part.annotations || []).filter(a => a.type === 'url_citation' && a.url && a.title);
    // The model sometimes writes typographic hyphens (U+2010, U+2011), which break links and emails (deal 947).
    const hyphens = (key, value) => typeof value === 'string' ? value.replace(/[\u2010\u2011]/g, '-') : value;
    try { suppliers = JSON.parse(text, hyphens).suppliers; } catch (error) { suppliers = null; }
  }
  if (!Array.isArray(suppliers)) {
    // The reason lands in the panel note; any key echoed back by an auth error is masked.
    const why = response.error ? (response.error.message || response.error.description || response.error)
      : response.status !== 'completed' ? 'status ' + (response.status || 'missing') + ' ' + JSON.stringify(response.incomplete_details || response.error || '')
      : 'answer was not the expected JSON';
    const failure = ('web search failed: ' + String(typeof why === 'object' ? JSON.stringify(why) : why))
      .replace(/sk-[A-Za-z0-9_*\-]+/g, '[key]').slice(0, 300);
    finishes.push({json: {kind: 'finish', search_id: search.search_id, failure}});
    return;
  }
  const seen = new Set((search.known_emails || []).map(known => known.toLowerCase()));
  const skipped = {}, badLinks = [], leads = [];
  let checked = 0;
  for (const supplier of suppliers.slice(0, 5)) {
    const address = String(supplier.email || '').trim().toLowerCase();
    const company = String(supplier.company || '').trim();
    // The model sometimes drops the scheme ("example.com/p"); a plain domain is read as https.
    // n8n's Code sandbox has no URL global, so the link is checked by pattern.
    let link = String(supplier.source_url || '').trim();
    // Companies the operator could still contact are listed on the deal (075).
    const skip = (reason, lead = true) => {
      skipped[reason] = (skipped[reason] || 0) + 1;
      if (lead && company) leads.push({company, source_url: /^https?:\/\/\S+$/i.test(link) ? link : null, website: host(supplier.website) || null, reason});
    };
    // The model sometimes gives the page title instead of its address: take the address from the search's own citations.
    const cited = !/^\S+\.\S+$/.test(link) && citations.find(c => {
      const title = plain(c.title), given = plain(link), name = plain(company);
      return (given && (title.includes(given) || given.includes(title))) || (name && title.includes(name));
    });
    if (cited) link = cited.url;
    if (link && !/^[a-z][a-z0-9+.-]*:/i.test(link)) link = 'https://' + link.replace(/^\/+/, '');
    const page = /^([a-z]+):\/\/([a-z0-9-]+(?:\.[a-z0-9-]+)+)(?::\d+)?(?:[\/?#][^\s]*)?$/i.exec(link);
    if (!page) { skip('no web address'); badLinks.push(JSON.stringify(String(supplier.source_url || '').trim().slice(0, 60))); continue; }
    const given = email.test(address) ? address : '';
    // The site that has to show the email: the address's own domain, or the company's website.
    const domain = given.split('@')[1] || '', site = domain && !mailHosts.test(domain) ? host(domain) : host(supplier.website);
    if (!given && !site) { skip('no email address or website'); continue; }
    if (seen.has(given || plain(company))) { skip('already on this deal', false); continue; }
    if (!company || company.length > 160) { skip('no company name', false); continue; }
    if (page[1].toLowerCase() !== 'https' || link.length > 500) { skip('link not https'); continue; }
    if (/(^|\.)stockmarket\.aero$/i.test(page[2])) { skip('StockMarket page', false); continue; }
    seen.add(given || plain(company));
    checked += 1;
    candidates.push({json: {kind: 'candidate', search_id: search.search_id, part_number: search.part_number,
      company, email: given, site, source_url: link, known_emails: search.known_emails || []}});
  }
  const reasons = Object.entries(skipped).map(([reason, count]) => reason + ' (' + count + ')').join(', ');
  const summary = 'The web search suggested ' + suppliers.length + ' supplier' + (suppliers.length === 1 ? '' : 's')
    + (suppliers.length > 5 ? ' (the first 5 were used)' : '')
    + (reasons ? '. Not used: ' + reasons : '') + (badLinks.length ? ' (it gave ' + badLinks.join(', ') + ' instead of a web address)' : '')
    + '. ' + checked + ' went on to have their web page checked';
  finishes.push({json: {kind: 'finish', search_id: search.search_id, failure: null, summary, leads}});
});

// Candidates first: n8n runs the "true" branch to the end before the finish items reach Finish Search.
return candidates.concat(finishes);
