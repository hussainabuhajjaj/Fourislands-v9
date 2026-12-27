const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const read = name => fs.readFileSync(path.join(__dirname, name), 'utf8');
const workflow = JSON.parse(read('workflow.json'));
const next = name => workflow.connections[name].main[0].map(link => link.node);

assert.equal(workflow.active, false);
assert.deepEqual(next('Every 30 Minutes'), ['Read Agent Control'], 'paused agents do not read the feed');
assert.deepEqual(next('Restore Trigger Input'), ['Read Parts Wanted Feed']);
assert.deepEqual(next('Read Parts Wanted Feed'), ['Pick Requests']);
assert.deepEqual(next('Pick Requests'), ['Record Deals']);
assert.equal(workflow.nodes.find(n => n.name === 'Pick Requests').parameters.jsCode, read('pick_requests.js'));

const pick = posts => new Function('$input', read('pick_requests.js'))(
  {all: () => posts.map(([company, content]) => ({json: {title: company + ' posted Parts Wanted', content}}))}).map(i => i.json);
const tail = '. Read more at www.StockMarket.aero';
const clear = part => `Looking for Part Number: ${part} Description: Case Quantity: 1<br/>Condition/Capability Code: OH, SV <br/>${tail}`;
assert.deepEqual(pick([
  ['ENGINES LTD', clear('3105081-01')],
  ['SINTEK CO., LTD', `Looking for Part Number: PCU5000MK5 Description: Control Quantity: 2<br/>Condition/Capability Code: SV <br/>inquiry${tail}`],
  ['NO CONDITION', `Looking for Part Number: 55704 Description: Nuts Quantity: 2<br/>Any available Condition<br/>AOG${tail}`],
  ['NO QUANTITY', `Looking for Part Number: A1 Description: Qty: 30<br/>Condition/Capability Code: NE<br/>Quantity needed: Any <br/>${tail}`],
  ['NOT A PART', `Looking for Part Number: Merry Christmas Everyone Description: Hi Quantity: 1<br/>Condition/Capability Code: NE<br/>${tail}`],
]), [{event_key: 'stockmarket-feed', items: [
  {part_number: '3105081-01', quantity: 1, condition: 'OH, SV', buyer_company: 'ENGINES LTD'},
  {part_number: 'PCU5000MK5', quantity: 2, condition: 'SV', buyer_company: 'SINTEK CO., LTD'}]}]);
const bulk = n => Array.from({length: n}, (_, i) => ['BULK', clear('P' + i)]);
assert.equal(pick(bulk(10))[0].items.length, 10);
assert.deepEqual(pick(bulk(11)), [], 'a bulk poster is skipped');
assert.deepEqual(pick([]), []);
console.log('StockMarket feed workflow verified.');
