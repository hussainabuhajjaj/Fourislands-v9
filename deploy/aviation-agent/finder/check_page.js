// Keeps a supplier only when its page, fetched by us, shows the exact part number, and the exact email is written on
// that page or on the home page of the email's own domain. A search result alone is never taken as evidence, and a
// matching domain is not either: the web search invents plausible addresses (rfq@airplanepartsdirect.com, 17 Dec).
// A listing page that refuses us is the one exception: the supplier stays, as listing_seen = false, when that home page
// shows the address. The RFQ then asks whether they have the part.
// shortcut: only the home page is read, add the contact page when suppliers are lost because their email is only there.
// Every candidate goes on with passed and reason, so the search note can say why one was dropped.
const addresses = text => (typeof text === 'string' ? text.toLowerCase().match(/[a-z0-9._+-]+@[a-z0-9.-]+\.[a-z]{2,}/g) : null) || [];
return $input.all().map((item, index) => {
  const candidate = $('Is Candidate').itemMatching(index).json;
  const verdict = (reason, listing_seen = true) => ({json: {...candidate, passed: !reason, reason, listing_seen}});
  const listing = $('Fetch Page').itemMatching(index).json;
  const page = typeof listing.data === 'string' ? listing.data : '';
  const shown = addresses(page).includes(candidate.email) || addresses(item.json.data).includes(candidate.email);
  if (listing.error || !page) {
    const status = Number(listing.error?.statusCode ?? listing.error?.status ?? parseInt(listing.error?.message, 10));
    if (status === 404 || status === 410) return verdict('page does not exist', false);
    return verdict(shown ? null : 'page did not open and the company website does not show the email', false);
  }

  const chars = candidate.part_number.toUpperCase().replace(/[^A-Z0-9./_]/g, '').split('');
  const pattern = new RegExp('(?<![A-Z0-9])' + chars.map(c => c.replace(/[.]/g, '\\.')).join('[\\s\\u2010-\\u2014-]?') + '(?![A-Z0-9])', 'i');
  if (!chars.length || !pattern.test(page)) return verdict('part number not on the page');
  return verdict(shown ? null : 'email not on the page or the company website');
});
