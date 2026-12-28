'use strict';

// What the app may ask, checked before anything reaches a tab: known operations with known JSON
// arguments, and nothing else. No request carries code.
const askchatsProtocol = (() => {
  const isObject = v => typeof v === 'object' && v !== null && !Array.isArray(v);
  const hasExactly = (v, names) => isObject(v) && Object.keys(v).length === names.length &&
    names.every(name => Object.hasOwn(v, name));
  const text = v => typeof v === 'string' && v.length > 0 && v.length <= 512;
  const index = v => Number.isSafeInteger(v) && v >= 0;
  const count = v => Number.isSafeInteger(v) && v >= 1 && v <= 10000;
  const cursor = v => v === null || text(v);
  const account = v => typeof v === 'string' && /^[0-9]{8,15}$/.test(v);

  const operations = {
    preflight: {},
    records: { store: v => ['contact', 'chat', 'group-metadata'].includes(v), after: cursor, count },
    messageIDs: { after: cursor, count },
    messages: { ids: v => Array.isArray(v) && v.length <= 2000 && v.every(text) },
    reactions: {},
    votes: {},
    state: {},
    files: { messageIDs: v => Array.isArray(v) && v.length <= 50 && v.every(text) }
  };

  const call = params => {
    if (!hasExactly(params, ['tab', 'account', 'operation', 'arguments'])) return null;
    const { tab, operation } = params;
    if (!index(tab) || !account(params.account) || !Object.hasOwn(operations, operation)) return null;
    const rules = operations[operation];
    const args = params.arguments;
    if (!hasExactly(args, Object.keys(rules))) return null;
    if (!Object.entries(rules).every(([name, accepts]) => accepts(args[name]))) return null;
    return { tab, account: params.account, operation, arguments: args };
  };

  // `null` means the message is not a request and gets no answer.
  const parse = message => {
    if (!isObject(message) || !index(message.id) || typeof message.method !== 'string') return null;
    const { id, method, params } = message;
    if (method === 'pages' && (params === undefined || hasExactly(params, []))) return { id, method };
    if (method === 'call') {
      const checked = call(params);
      if (checked) return { id, method, params: checked };
    }
    return { id, error: 'The request was not understood.' };
  };

  return { parse, operationNames: Object.keys(operations) };
})();
