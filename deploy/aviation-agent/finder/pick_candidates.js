// One web-search response per claimed search -> one item per plausible supplier, then one "finish" item per search.
// The model output is untrusted: only well-formed https pages and emails not already on the deal go on.
const claims = $('Has Search').all();
const email = /^[^\s<>@,;:"]+@[^\s<>@,;:"]+\.[A-Za-z]{2,}$/;
const candidates = [], finishes = [];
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
    try { suppliers = JSON.parse(text).suppliers; } catch (error) { suppliers = null; }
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
  const skipped = {}, badLinks = [], skip = reason => { skipped[reason] = (skipped[reason] || 0) + 1; };
  let checked = 0;
  for (const supplier of suppliers.slice(0, 5)) {
    const address = String(supplier.email || '').trim().toLowerCase();
    const company = String(supplier.company || '').trim();
    // The model sometimes drops the scheme ("example.com/p"); a plain domain is read as https.
    // n8n's Code sandbox has no URL global, so the link is checked by pattern.
    let link = String(supplier.source_url || '').trim();
    // The model sometimes gives the page title instead of its address: take the address from the search's own citations.
    const cited = !/^\S+\.\S+$/.test(link) && citations.find(c => {
      const title = plain(c.title), given = plain(link), name = plain(company);
      return (given && (title.includes(given) || given.includes(title))) || (name && title.includes(name));
    });
    if (cited) link = cited.url;
    if (link && !/^[a-z][a-z0-9+.-]*:/i.test(link)) link = 'https://' + link.replace(/^\/+/, '');
    const page = /^([a-z]+):\/\/([a-z0-9-]+(?:\.[a-z0-9-]+)+)(?::\d+)?(?:[\/?#][^\s]*)?$/i.exec(link);
    if (!page) { skip('no web address'); badLinks.push(JSON.stringify(String(supplier.source_url || '').trim().slice(0, 60))); continue; }
    if (!email.test(address)) { skip('no email address'); continue; }
    if (seen.has(address)) { skip('already on this deal'); continue; }
    if (!company || company.length > 160) { skip('no company name'); continue; }
    if (page[1].toLowerCase() !== 'https' || link.length > 500) { skip('link not https'); continue; }
    if (/(^|\.)stockmarket\.aero$/i.test(page[2])) { skip('StockMarket page'); continue; }
    seen.add(address);
    checked += 1;
    candidates.push({json: {kind: 'candidate', search_id: search.search_id, part_number: search.part_number,
      company, email: address, source_url: link}});
  }
  const reasons = Object.entries(skipped).map(([reason, count]) => reason + ' (' + count + ')').join(', ');
  const summary = 'The web search suggested ' + suppliers.length + ' supplier' + (suppliers.length === 1 ? '' : 's')
    + (suppliers.length > 5 ? ' (the first 5 were used)' : '')
    + (reasons ? '. Not used: ' + reasons : '') + (badLinks.length ? ' (it gave ' + badLinks.join(', ') + ' instead of a web address)' : '')
    + '. ' + checked + ' went on to have their web page checked';
  finishes.push({json: {kind: 'finish', search_id: search.search_id, failure: null, summary}});
});

// Candidates first: n8n runs the "true" branch to the end before the finish items reach Finish Search.
return candidates.concat(finishes);
