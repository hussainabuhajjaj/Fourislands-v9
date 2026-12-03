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
    finishes.push({json: {kind: 'finish', search_id: search.search_id, failure: 'web search failed'}});
    return;
  }
  const seen = new Set((search.known_emails || []).map(known => known.toLowerCase()));
  for (const supplier of suppliers.slice(0, 5)) {
    const address = String(supplier.email || '').trim().toLowerCase();
    const company = String(supplier.company || '').trim();
    let page;
    try { page = new URL(String(supplier.source_url || '')); } catch (error) { continue; }
    if (!email.test(address) || seen.has(address) || !company || company.length > 160
        || page.protocol !== 'https:' || page.href.length > 500 || /(^|\.)stockmarket\.aero$/i.test(page.hostname)) continue;
    seen.add(address);
    candidates.push({json: {kind: 'candidate', search_id: search.search_id, part_number: search.part_number,
      company, email: address, source_url: page.href}});
  }
  finishes.push({json: {kind: 'finish', search_id: search.search_id, failure: null}});
});

// Candidates first: n8n runs the "true" branch to the end before the finish items reach Finish Search.
return candidates.concat(finishes);
