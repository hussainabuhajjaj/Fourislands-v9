// One finish item per search -> adds why page-checked candidates were dropped, then the note is cut to fit.
// Check Page has not run when no search had a candidate, so its absence means nothing was page-checked.
let checks = [];
try { checks = $('Check Page').all().map(item => item.json); } catch (error) { checks = []; }
return $input.all().map(item => {
  const finish = item.json;
  if (finish.failure) return {json: {...finish, summary: null}};
  const dropped = {};
  checks.filter(check => check.search_id === finish.search_id && !check.passed)
    .forEach(check => { dropped[check.reason] = (dropped[check.reason] || 0) + 1; });
  const reasons = Object.entries(dropped).map(([reason, count]) => reason + ' (' + count + ')').join(', ');
  const unseen = checks.filter(check => check.search_id === finish.search_id && check.passed && !check.listing_seen).length;
  const summary = (finish.summary || '') + (unseen ? '. Listing not confirmed, only the email on the company website (' + unseen + ')' : '')
    + (reasons ? '. Removed after checking the page: ' + reasons : '');
  const leads = (finish.leads || []).concat(checks.filter(check => check.search_id === finish.search_id && !check.passed && check.reason !== 'already on this deal')
    .map(check => ({company: check.company, source_url: check.source_url, website: check.site || null, reason: check.reason})));
  return {json: {...finish, summary: summary.slice(0, 300) || null, leads}};
});
