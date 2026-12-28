/// The one script that runs inside WhatsApp Web, in every browser. It only reads: IndexedDB transactions are
/// read-only and only the fields listed here leave the page, so keys, tokens and thumbnails never do.
///
/// It defines named operations that take JSON arguments and answer with JSON text. `scripts/make-extension.sh`
/// copies the text between the delimiters into the Firefox extension, so it must stay a plain literal.
enum PageScript {
    static let source = #"""
function askchatsPage(operation, args, account) {
  const signedIn = () => String(localStorage.getItem('last-wid-md') || localStorage.getItem('last-wid') || '')
    .replace(/^"/, '').split(/[@:."]/)[0];
  if (operation === 'number') return signedIn();

  const p = r => new Promise((a, b) => { r.onsuccess = () => a(r.result); r.onerror = () => b(r.error) });
  const w = v => v == null ? undefined : typeof v === 'string' ? v : (v._serialized || String(v));
  const fail = (code, what) => { const e = new Error(code); e.askc = code; e.what = what; throw e };
  const clean = o => JSON.stringify(o, (k, v) =>
    (v instanceof ArrayBuffer || ArrayBuffer.isView(v) || /mediakey|secret|opaque|token|thumbnail|sidecar/i.test(k))
      ? undefined : v);
  const openDB = async () => {
    const r = indexedDB.open('model-storage');
    r.onupgradeneeded = () => r.transaction.abort();
    return p(r);
  };
  const page = async (name, after, count) => {
    const db = await openDB();
    try {
      if (!db.objectStoreNames.contains(name)) fail('missing', name + ' store');
      const store = db.transaction(name).objectStore(name);
      const range = after === null ? null : IDBKeyRange.lowerBound(after, true);
      const [keys, rows] = await Promise.all([p(store.getAllKeys(range, count)), p(store.getAll(range, count))]);
      return {keys, rows, next: keys.length === count ? keys[keys.length - 1] : null};
    } finally { db.close() }
  };
  const optional = name => { try { return require(name) || null } catch (e) { return null } };
  const mod = name => optional(name) || fail('missing', name);
  const messageTable = () => {
    const table = mod('WAWebSchemaMessage').getMessageTable?.();
    if (typeof table?.bulkGet !== 'function') fail('missing', 'getMessageTable().bulkGet');
    return table;
  };
  const serialiser = () => {
    const found = mod('WAWebDBMessageSerialization');
    if (typeof found.messageFromDbRow !== 'function') fail('missing', 'messageFromDbRow');
    return found;
  };
  const tableOf = found => {
    const getter = Object.keys(found || {}).find(k => /^get.*Table$/.test(k));
    const table = getter && found[getter]();
    return typeof table?.all === 'function' ? table : null;
  };
  const reactionTable = () => tableOf(mod('WAWebSchemaReactions')) || fail('missing', 'WAWebSchemaReactions table');

  const fields = {
    contact: r => ({id: w(r.id), phoneNumber: w(r.phoneNumber), name: r.name, verifiedName: r.verifiedName,
      pushname: r.pushname, shortName: r.shortName}),
    chat: r => ({id: w(r.id), name: r.name, archive: !!r.archive}),
    'group-metadata': r => ({id: w(r.id), subject: r.subject})
  };

  const media = new Set(['image', 'video', 'ptt', 'audio', 'sticker', 'document', 'ptv', 'gif', 'album']);
  const blob = s => typeof s === 'string' && (s.startsWith('/9j/') || s.startsWith('data:') ||
    (s.length > 256 && /^[A-Za-z0-9+\/=\r\n]+$/.test(s)));
  const text = s => typeof s === 'string' && !blob(s) ? s : undefined;
  const words = m => {
    if (media.has(m.type) || /location|vcard/.test(m.type)) return undefined;
    return m.type === 'chat' ? m.body : text(m.body);
  };
  const card = (name, v) => ({
    name: name || (/^FN[^:\r\n]*:(.*)$/m.exec(v || '') || [])[1]?.trim(),
    phones: [...String(v || '').matchAll(/^(?:item\d+\.)?TEL[^:\r\n]*:(.*)$/gm)].map(x => x[1].trim()) });
  const cards = m => m.type === 'vcard' ? [card(m.vcardFormattedName, m.body)]
    : m.type === 'multi_vcard' ? (m.vcardList || []).map(v => card(v.displayName, v.vcard)) : undefined;
  // Who and what an event is about. The places in the list have a meaning, so gaps stay as empty text.
  const params = v => Array.isArray(v)
    ? v.slice(0, 300).map(x => (x && typeof x === 'object' ? x._serialized : x == null ? '' : text(String(x))) || '')
    : undefined;
  const quoted = q => q ? (words(q) || text(q.caption) || '[' + q.type + ']') : undefined;
  const pick = (id, m) => ({
    id, type: m.type, subtype: m.subtype, t: m.t, from: w(m.from), author: w(m.author),
    body: words(m), caption: text(m.caption), filename: m.filename, mimetype: m.mimetype,
    size: m.size, duration: m.duration, isGif: m.isGif || undefined,
    quotedId: m.quotedStanzaID, quotedText: quoted(m.quotedMsg), forwarded: m.isForwarded || undefined,
    starred: m.star || undefined, edited: m.latestEditMsgKey ? true : undefined,
    recipients: m.recipients?.length ? m.recipients.map(w) : undefined, params: params(m.templateParams),
    ephemeral: m.subtype ? m.ephemeralDuration : undefined, revokedBy: w(m.revokeSender),
    title: text(m.interactiveHeader?.title), inviteGroup: text(m.inviteGrpName), comment: text(m.comment),
    addedOption: text(m.pollAddedOption?.name), pollName: m.pollName, pollOptions: m.pollOptions?.length ? m.pollOptions.map(x => x.name) : undefined,
    lat: m.lat, lng: m.lng, loc: text(m.loc), url: m.matchedText || undefined, contacts: cards(m),
    callOutcome: m.callOutcome, callDuration: m.callDuration, isVideoCall: m.isVideoCall || undefined });

  // A vote names an option by its number in the poll, so the polls are read for the words. Polls are a small
  // part of a chat: when WhatsApp has renamed this module, the rest is read all the same.
  const votes = async () => {
    const table = tableOf(optional('WAWebPollsVotesSchema'));
    if (!table) return {rows: []};
    const found = await table.all(), codec = serialiser();
    const ids = [...new Set(found.map(v => w(v.parentMsgKey)))];
    const polls = ids.length ? await messageTable().bulkGet(ids) : [], options = new Map();
    await Promise.all(ids.map(async (id, i) => {
      try {
        const poll = await codec.messageFromDbRow(polls[i]);
        options.set(id, new Map((poll.pollOptions || []).map(o => [o.localId, o.name])));
      } catch (e) {}
    }));
    const rows = [];
    for (const v of found) {
      const chosen = v.selectedOptionLocalIds, msg = w(v.parentMsgKey);
      const numbers = Array.from(chosen instanceof ArrayBuffer ? new Uint8Array(chosen) : chosen || []);
      const choices = numbers.map(n => options.get(msg)?.get(n)).filter(Boolean);
      // No numbers means the vote was taken back; numbers without words say nothing.
      if (numbers.length && !choices.length) continue;
      rows.push({msg, sender: w(v.sender), ts: v.senderTimestampMs, choices});
    }
    return {rows};
  };

  // `known` is false while the page still loads, or when WhatsApp has renamed the module: then nobody can say
  // whether it is connected, and the caller compares the newest message times.
  const state = async () => {
    const socket = optional('WAWebSocketModel')?.Socket;
    const offline = optional('WAWebOfflineHandler')?.OfflineMessageHandler;
    const ask = name => { try { return offline[name]() } catch (e) { return undefined } };
    let history = false;
    try {
      const model = optional('WAWebHistorySyncProgressModel').getHistorySyncProgressModel();
      const paused = model.remainingPausedSeconds;
      history = model.incomplete === true && !(model.realProgress >= 100) && (paused == null || paused > 0);
    } catch (e) {}
    let newest = null;
    const db = await openDB();
    try {
      if (db.objectStoreNames.contains('chat')) {
        for (const chat of await p(db.transaction('chat').objectStore('chat').getAll())) {
          if (typeof chat.t === 'number' && chat.t > newest) newest = chat.t;
        }
      }
    } finally { db.close() }
    return {
      known: typeof socket?.state === 'string',
      connected: typeof socket?.state === 'string' ? socket.state === 'CONNECTED' : true,
      syncing: socket?.hasSynced === false || ask('isResumeFromRestartComplete') === false ||
        ask('isResumeOnSocketDisconnectInProgress') === true || history,
      newest };
  };

  // The archive writes a chat under the phone number; WhatsApp may key it by the person's @lid.
  const findKey = async id => {
    const [fromMe, chat, stanza] = id.split('_');
    if (!stanza) fail('arguments', 'message ID');
    const same = j => String(j || '').replace(/:\d+(?=@)/, '').replace(/@s\.whatsapp\.net$/, '@c.us');
    const db = await openDB();
    try {
      const keys = (range, count) => p(db.transaction('message').objectStore('message').getAllKeys(range, count));
      // A group message's key goes on with the sender; longer message IDs sort between the two.
      const startingWith = async key => {
        for (const from of [key, key + '_']) {
          const [found] = await keys(IDBKeyRange.lowerBound(from), 1);
          if (found === key || String(found).startsWith(key + '_')) return found;
        }
      };
      const exact = await startingWith(id);
      if (exact) return exact;
      const chats = new Set([same(chat)]);
      if (db.objectStoreNames.contains('contact')) {
        for (const c of await p(db.transaction('contact').objectStore('contact').getAll())) {
          const own = same(w(c.id)), phone = same(w(c.phoneNumber));
          if (phone && chats.has(phone)) chats.add(own);
          else if (phone && chats.has(own)) chats.add(phone);
        }
      }
      for (const other of chats) {
        const found = await startingWith(fromMe + '_' + other + '_' + stanza);
        if (found) return found;
      }
      return (await keys()).find(k => {
        const [f, c, s] = String(k).split('_');
        return f === fromMe && s === stanza && chats.has(same(c));
      });
    } finally { db.close() }
  };

  const base64 = bytes => {
    const parts = [];
    for (let i = 0; i < bytes.length; i += 0x6000) {
      parts.push(btoa(String.fromCharCode.apply(null, bytes.subarray(i, i + 0x6000))));
    }
    return parts.join('');
  };

  // WhatsApp's own download code: nothing is marked played or read, and the phone is not asked to send again.
  const file = async messageID => {
    const limit = 25 * 1024 * 1024;
    const key = await findKey(messageID);
    const table = messageTable(), codec = serialiser();
    const row = key ? (await table.bulkGet([key]))[0] : null;
    if (!row) fail('unavailable', 'message');
    const m = await codec.messageFromDbRow(row);
    if (!m.directPath || !m.mediaKey || m.isViewOnce) fail('unavailable', 'media');
    if (Number(m.size) > limit) fail('large', 'file');
    const manager = mod('WAWebDownloadManager').downloadManager;
    if (typeof manager?.downloadAndMaybeDecrypt !== 'function') fail('missing', 'downloadAndMaybeDecrypt');
    // Stands in for WhatsApp's timing log, which it calls here and may hand to its worker.
    const unlogged = {addAnnotations() { return this }, addPoint() { return this }, isActive: () => false,
      getQPLAttrs: () => ({markerId: 0, instanceKey: 0})};
    const abort = new AbortController();
    const timer = setTimeout(() => abort.abort(), 90000);
    let bytes;
    try {
      const found = await manager.downloadAndMaybeDecrypt({
        directPath: m.directPath, encFilehash: m.encFilehash, filehash: m.filehash, mediaKey: m.mediaKey,
        mediaKeyTimestamp: m.mediaKeyTimestamp, type: m.type, mimetype: m.mimetype, signal: abort.signal,
        downloadQpl: unlogged });
      bytes = ArrayBuffer.isView(found) ? new Uint8Array(found.buffer, found.byteOffset, found.byteLength)
        : new Uint8Array(found);
    } catch (e) {
      const status = e?.status ?? e?.statusCode;
      if (status === 404 || status === 410 || /MediaNotFound|MediaNotOnPhone|Expired|Gone/.test(e?.name)) {
        fail('unavailable', 'download');
      }
      fail('failed', 'a download error ' + (e?.name || ''));
    } finally { clearTimeout(timer) }
    if (bytes.length > limit) fail('large', 'file');
    return {data: base64(bytes), mimetype: m.mimetype};
  };

  // Three at a time, as when a chat with pictures is scrolled. After 20 seconds no new one is started, so that
  // the answer comes before the app stops waiting for it. The run marks the page: the app removes the mark when it
  // stops waiting, and a newer run puts its own there, so two never download side by side.
  const files = async ids => {
    const rows = [], until = Date.now() + 20000;
    const root = document.documentElement, mark = 'data-askc-files', run = Date.now() + '-' + Math.random();
    const goesOn = () => root.getAttribute(mark) === run;
    root.setAttribute(mark, run);
    let next = 0;
    const work = async () => {
      while (next < ids.length) {
        const i = next++;
        if (!goesOn() || (i > 0 && Date.now() > until)) { rows[i] = {error: 'later'}; continue }
        try { rows[i] = await file(ids[i]) } catch (e) {
          // WhatsApp itself has changed: no file can be had, so none is to blame.
          if (e.askc === 'missing') throw e;
          rows[i] = {error: e.askc || 'failed', detail: String(e.what || e.name)};
        }
      }
    };
    try { await Promise.all([work(), work(), work()]) } finally { if (goesOn()) root.removeAttribute(mark) }
    return {rows};
  };

  const operations = {
    // Fails before anything is read if WhatsApp no longer has what the other operations use.
    preflight: async () => {
      if (typeof require !== 'function') fail('missing', 'require');
      messageTable(); serialiser(); reactionTable();
      const db = await openDB();
      try {
        for (const name of ['message', 'contact', 'chat', 'group-metadata'])
          if (!db.objectStoreNames.contains(name)) fail('missing', name + ' store');
        const [key] = await p(db.transaction('message').objectStore('message').getAllKeys(null, 1));
        if (key !== undefined && !/^(true|false)_[^_]*@/.test(key)) fail('missing', 'the expected form of message ID');
      } finally { db.close() }
      return true;
    },
    records: async ({store, after, count}) => {
      if (!Object.hasOwn(fields, store)) fail('arguments', 'store');
      const found = await page(store, after, count);
      return {rows: found.rows.map(fields[store]), next: found.next};
    },
    messageIDs: async ({after, count}) => {
      const found = await page('message', after, count);
      return {rows: found.keys.map((key, i) => ({id: key, t: found.rows[i]?.t})), next: found.next};
    },
    messages: async ({ids}) => {
      const table = messageTable(), codec = serialiser();
      const rows = await table.bulkGet(ids);
      return {rows: await Promise.all(ids.map(async (id, i) => {
        if (!rows[i]) return {id, gone: true};
        try { return pick(id, await codec.messageFromDbRow(rows[i])) }
        catch (e) { return {id, error: e.name} }
      }))};
    },
    reactions: async () => ({rows: (await reactionTable().all()).map(x => ({msg: w(x.parentMsgKey),
      emoji: x.reactionText || '', sender: w(x.senderUserJid), ts: x.timestamp}))}),
    votes: async () => votes(),
    state: async () => state(),
    files: async ({messageIDs}) => files(messageIDs.map(String))
  };

  return (async () => {
    let out;
    try {
      const mine = signedIn();
      if (!mine || mine !== account) out = {error: 'account', found: mine};
      else if (!Object.hasOwn(operations, operation)) fail('arguments', 'operation');
      else out = {ok: await operations[operation](args || {})};
    } catch (e) {
      out = {error: e.askc || 'failed', detail: String(e.what || e.name)};
    }
    try { return clean(out) } catch (e) { return '{"error":"failed","detail":"an unreadable value"}' }
  })();
}
"""#

    /// The signed-in number's digits. Works beside the page too: Local Storage is shared with it.
    static let numberProbe = "(\(source))('number')"

    /// What `Extension/firefox/page.js` must hold.
    static let extensionFile = """
        // Generated from Sources/AskChatsCore/Pull/Page/PageScript.swift by scripts/make-extension.sh. Do not edit.
        \(source)

        """
}
