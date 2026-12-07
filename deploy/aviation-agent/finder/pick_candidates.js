// One web-search response per claimed search -> one item per plausible supplier, then one "finish" item per search.
// The model output is untrusted: only well-formed https pages and emails not already on the deal go on.
const claims = $('Has Search').all();
const email = /^[^\s<>@,;:"]+@[^\s<>@,;:"]+\.[A-Za-z]{2,}$/;
const candidates = [], finishes = [];

$input.all().forEach((item, index) => {
  const search = claims[index].json;
  const response = item.json;
  let suppliers = null;
  if (!response.error && response.status === 'completed') {
    const text = (response.output || []).filter(part => part.type === 'message')
      .flatMap(part => part.content || []).filter(part => part.type === 'output_text').map(part => part.text).join('');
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
    if (link && !/^[a-z][a-z0-9+.-]*:/i.test(link)) link = 'https://' + link.replace(/^\/+/, '');
    const page = /^([a-z]+):\/\/([a-z0-9-]+(?:\.[a-z0-9-]+)+)(?::\d+)?(?:[\/?#][^\s]*)?$/i.exec(link);
    if (!page) { skip('no valid link'); badLinks.push(JSON.stringify(link.slice(0, 60))); continue; }
    if (!email.test(address)) { skip('no valid email'); continue; }
    if (seen.has(address)) { skip('already listed'); continue; }
    if (!company || company.length > 160) { skip('no company name'); continue; }
    if (page[1].toLowerCase() !== 'https' || link.length > 500) { skip('link not https'); continue; }
    if (/(^|\.)stockmarket\.aero$/i.test(page[2])) { skip('StockMarket page'); continue; }
    seen.add(address);
    checked += 1;
    candidates.push({json: {kind: 'candidate', search_id: search.search_id, part_number: search.part_number,
      company, email: address, source_url: link}});
  }
  const reasons = Object.entries(skipped).map(([reason, count]) => count + ' ' + reason).join(', ');
  const summary = 'web search returned ' + suppliers.length + (suppliers.length > 5 ? ' (first 5 used)' : '')
    + (reasons ? '; skipped ' + reasons : '') + (badLinks.length ? ' (links: ' + badLinks.join(', ') + ')' : '')
    + '; ' + checked + ' sent to page check';
  finishes.push({json: {kind: 'finish', search_id: search.search_id, failure: null, summary}});
});

// Candidates first: n8n runs the "true" branch to the end before the finish items reach Finish Search.
return candidates.concat(finishes);
