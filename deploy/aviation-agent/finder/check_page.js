// Keeps a supplier only when its page, fetched by us, shows the exact part number, and an email is written on that page
// or on the company's own website (home and Contact page). A search result alone is never taken as evidence, and a
// matching domain is not either: the web search invents plausible addresses (rfq@airplanepartsdirect.com, 17 Dec).
// Without a proven address, a sales address written on the website is used, if the website is the company's (its name is
// in the domain or the title). A listing page that refuses us is the one exception: the supplier stays, as
// listing_seen = false, when the website gives the address. The RFQ then asks whether they have the part.
// shortcut: only the home page and one Contact page are read, add more pages when leads still show "no sales email".
// Every candidate goes on with passed and reason, so the search note can say why one was dropped.
const decode = hex => { // Cloudflare hides addresses as hex, XORed with the first byte.
  const bytes = hex.match(/../g).map(pair => parseInt(pair, 16));
  return bytes.slice(1).map(byte => String.fromCharCode(byte ^ bytes[0])).join('');
};
const addresses = text => (typeof text === 'string'
  ? text.replace(/data-cfemail=["']((?:[0-9a-f]{2})+)["']/gi, (all, hex) => ' ' + decode(hex) + ' ')
    .replace(/&#0*64;|&#x0*40;|&commat;|%40/gi, '@').replace(/%20/g, ' ').toLowerCase().match(/[a-z0-9._+-]+@[a-z0-9.-]+\.[a-z]{2,}/g) : null) || [];
const rank = address => ['sales', 'rfq', 'quote', 'parts', 'spares', 'aog', 'orders', 'info', 'contact', 'office'].findIndex(word => address.startsWith(word));
const data = (node, index) => { const page = $(node).itemMatching(index).json; return typeof page.data === 'string' ? page.data : ''; };
return $input.all().map((item, index) => {
  const {known_emails: known = [], ...candidate} = $('Is Candidate').itemMatching(index).json;
  const listing = $('Fetch Page').itemMatching(index).json;
  const page = data('Fetch Page', index), home = data('Fetch Website', index);
  const onSite = addresses(home).concat(addresses(item.json.data));
  const letters = text => String(text || '').toLowerCase().replace(/[^a-z0-9]/g, '');
  const name = (String(candidate.company).toLowerCase().match(/[a-z0-9]{2,}/g) || []).filter(word => word !== 'the')[0];
  const title = (/<title[^>]*>([^<]*)/i.exec(home) || [])[1];
  const own = Boolean(name) && (letters(candidate.site).includes(name) || letters(title).includes(name));
  let email = candidate.email && (addresses(page).includes(candidate.email) || onSite.includes(candidate.email)) ? candidate.email : null;
  if (!email && own) {
    email = onSite.filter(address => rank(address) >= 0 && (address.split('@')[1] === candidate.site || address.endsWith('.' + candidate.site)))
      .sort((a, b) => rank(a) - rank(b))[0] || null;
  }
  const verdict = (reason, listing_seen = true) => ({json: {...candidate, email: email || candidate.email, passed: !reason, reason, listing_seen}});
  const missing = candidate.email ? null : 'no sales email on the company website';
  if (email && known.some(address => address.toLowerCase() === email)) return verdict('already on this deal');
  if (listing.error || !page) {
    const status = Number(listing.error?.statusCode ?? listing.error?.status ?? parseInt(listing.error?.message, 10));
    if (status === 404 || status === 410) return verdict('page does not exist', false);
    return verdict(email ? null : missing || 'page did not open and the company website does not show the email', false);
  }

  const chars = candidate.part_number.toUpperCase().replace(/[^A-Z0-9./_]/g, '').split('');
  const pattern = new RegExp('(?<![A-Z0-9])' + chars.map(c => c.replace(/[.]/g, '\\.')).join('[\\s\\u2010-\\u2014-]?') + '(?![A-Z0-9])', 'i');
  if (!chars.length || !pattern.test(page)) return verdict('part number not on the page');
  return verdict(email ? null : missing || 'email not on the page or the company website');
});
