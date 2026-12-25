// A stand-in for Up's API, serving what Up publishes
// (github.com/up-banking/api): the accounts each token lists and their
// transactions, two to a page, followed by their next links. A suite fills
// it, changes it between steps, has it misbehave, and reads back what it was
// asked.

import http from 'node:http';
import { atEnd, day } from './harness.mjs';

/**
 * What it serves.
 * tokens: each partner's, by A or B. No other is taken.
 * accounts: by ID, the name, what it held before anything here, whose tokens
 *   list it, and joint for one both do, as 2Up is.
 * transactions: by ID, as add() makes them.
 * mode: how it answers a partner's requests wrongly: down, not-json,
 *   malformed or off-host.
 * requests: every one it was sent.
 */
export const up = { tokens: {}, accounts: {}, transactions: new Map(), mode: {}, requests: [] };

/** A transaction as it is kept, amounts in cents and the day as days ago. */
export function add(id, account, fields) {
  up.transactions.set(id, { id, account, status: 'SETTLED', time: '12:00:00', rawText: null, message: null, note: null, category: null,
    transfer: null, cashback: null, foreign: null, by: null, ...fields });
}

/** A wall-clock time in TZ on a YYYY-MM-DD date, with the offset Up gives it then. */
export function upTime(date, time) {
  const offset = -new Date(`${date}T${time}`).getTimezoneOffset();
  const abs = Math.abs(offset);
  return `${date}T${time}${offset < 0 ? '-' : '+'}${String(Math.floor(abs / 60)).padStart(2, '0')}:${String(abs % 60).padStart(2, '0')}`;
}
const createdAt = (t) => upTime(day(t.day), t.time);
const money = (cents, code = 'AUD') => ({ currencyCode: code, value: (cents / 100).toFixed(2), valueInBaseUnits: cents });
const owned = (id) => [...up.transactions.values()].filter((t) => t.account === id);
/** Up's balance: everything, held included, and the cashback paid in. */
const balance = (id) => up.accounts[id].opening + owned(id).reduce((sum, t) => sum + t.amount + (t.cashback?.amount ?? 0), 0);
/** What the job's balance check compares: Up's balance without its holds. */
export const settled = (id) => balance(id) - owned(id).filter((t) => t.status === 'HELD').reduce((sum, t) => sum + t.amount, 0);

function accountResource([id, a], base) {
  return {
    type: 'accounts',
    id,
    attributes: { displayName: a.name, accountType: 'TRANSACTIONAL', ownershipType: a.joint ? 'JOINT' : 'INDIVIDUAL', balance: money(balance(id)), createdAt: upTime('2024-01-01', '09:00:00') },
    relationships: { transactions: { links: { related: `${base}/api/v1/accounts/${id}/transactions` } } },
    links: { self: `${base}/api/v1/accounts/${id}` },
  };
}

function transactionResource(t, base) {
  const ref = (type, id) => ({ data: id ? { type, id } : null });
  return {
    type: 'transactions',
    id: t.id,
    attributes: {
      status: t.status,
      rawText: t.rawText,
      description: t.description,
      message: t.message,
      isCategorizable: !t.transfer,
      holdInfo: null,
      roundUp: null,
      cashback: t.cashback && { description: t.cashback.description, amount: money(t.cashback.amount) },
      amount: money(t.amount),
      foreignAmount: t.foreign && money(t.foreign.cents, t.foreign.code),
      cardPurchaseMethod: null,
      settledAt: t.status === 'SETTLED' ? createdAt(t) : null,
      createdAt: createdAt(t),
      transactionType: null,
      note: t.note && { text: t.note },
      performingCustomer: t.by && { displayName: t.by },
      deepLinkURL: `up://transaction/${t.id}`,
    },
    relationships: {
      account: ref('accounts', t.account),
      transferAccount: ref('accounts', t.transfer),
      category: ref('categories', t.category),
      parentCategory: ref('categories', null),
      tags: { data: [] },
      attachment: ref('attachments', null),
    },
    links: { self: `${base}/api/v1/transactions/${t.id}` },
  };
}

function serve(req, res) {
  const base = `http://${req.headers.host}`;
  const url = new URL(req.url, base);
  up.requests.push({ path: url.pathname, query: Object.fromEntries(url.searchParams), auth: req.headers.authorization });
  const send = (status, body, headers = {}) => {
    res.writeHead(status, { 'content-type': 'application/json', ...headers });
    res.end(typeof body === 'string' ? body : JSON.stringify(body));
  };
  const who = Object.keys(up.tokens).find((k) => req.headers.authorization === `Bearer ${up.tokens[k]}`);
  if (!who) return send(401, { errors: [{ status: '401', title: 'Not Authorized', detail: 'The request was not authenticated.' }] });
  const mode = up.mode[who];
  if (mode === 'down') return send(503, { errors: [{ status: '503', title: 'Service Unavailable' }] }, { 'retry-after': '1' });
  if (mode === 'not-json') return send(200, '<html>maintenance</html>');

  let items;
  const listed = Object.entries(up.accounts).filter(([, a]) => a.seen.includes(who));
  const listing = url.pathname.match(/^\/api\/v1\/accounts\/([^/]+)\/transactions$/);
  if (url.pathname === '/api/v1/accounts') {
    items = listed.map((a) => accountResource(a, base));
  } else if (listing && listed.some(([id]) => id === listing[1])) {
    const status = url.searchParams.get('filter[status]');
    const since = url.searchParams.get('filter[since]');
    items = owned(listing[1])
      .filter((t) => (!status || t.status === status) && (!since || Date.parse(createdAt(t)) >= Date.parse(since)))
      .sort((x, y) => Date.parse(createdAt(y)) - Date.parse(createdAt(x)))
      .map((t) => transactionResource(t, base));
    if (mode === 'malformed' && items.length) items[0].attributes.amount.valueInBaseUnits = String(items[0].attributes.amount.valueInBaseUnits);
  } else {
    return send(404, { errors: [{ status: '404', title: 'Not Found' }] });
  }
  // Two to a page, whatever size was asked, so every listing longer than
  // that is followed by its next link.
  const from = Number(url.searchParams.get('page[after]') || 0);
  let next = null;
  if (from + 2 < items.length) {
    const link = new URL(url);
    link.searchParams.set('page[after]', String(from + 2));
    next = mode === 'off-host' ? link.href.replace(url.host, `up.example:${url.port}`) : link.href;
  }
  return send(200, { data: items.slice(from, from + 2), links: { prev: null, next } });
}

/** Starts it, and resolves to HOUSEHOLD_UP_API_URL's value. */
export async function serveUp() {
  const listening = http.createServer(serve);
  atEnd(() => {
    listening.closeAllConnections();
    listening.close();
  });
  await new Promise((resolve) => listening.listen(0, '127.0.0.1', resolve));
  return `http://127.0.0.1:${listening.address().port}/api/v1`;
}
