import Foundation

/// JavaScript that looks enough like the WhatsApp Web page for `PageScript` to run against. `DATA` is replaced
/// by the invented database. The host provides `btoa`, which browsers have and bare engines do not.
enum FakeWhatsAppPage {
    /// The page of a tab signed in as `number`, holding the given stores.
    static func script(
        number: String, messages: [[String: Any]] = [], contacts: [[String: Any]] = [], chats: [[String: Any]] = [],
        groups: [[String: Any]] = [], reactions: [[String: Any]] = [], votes: [[String: Any]]? = []
    ) throws -> String {
        func entries(_ rows: [[String: Any]]) -> [[Any]] { rows.map { [$0["id"] ?? "", $0] } }
        let data: [String: Any] = [
            "number": number, "reactions": reactions, "votes": votes ?? NSNull(),
            "stores": ["message": entries(messages), "contact": entries(contacts),
                       "chat": entries(chats), "group-metadata": entries(groups)],
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        return template.replacingOccurrences(of: "__DATA__", with: json)
    }

    private static let template = #"""
    var DATA = __DATA__;
    var attributes = {};
    var document = { documentElement: {
      setAttribute: (k, v) => { attributes[k] = String(v) },
      getAttribute: k => k in attributes ? attributes[k] : null,
      removeAttribute: k => { delete attributes[k] } } };
    var stored = { 'last-wid-md': JSON.stringify(DATA.number + ':2@c.us') };
    var localStorage = { getItem: k => k in stored ? stored[k] : null };
    var setTimeout = () => 0;
    var clearTimeout = () => {};
    var AbortController = class { constructor() { this.signal = {} } abort() {} };
    var IDBKeyRange = { lowerBound: (after, open) => ({ after, open }) };
    var request = result => { const r = {}; Promise.resolve().then(() => { r.result = result; r.onsuccess && r.onsuccess() }); return r };
    var within = (name, range, count) => DATA.stores[name]
      .filter(e => !range || (range.open ? e[0] > range.after : e[0] >= range.after))
      .sort((a, b) => a[0] < b[0] ? -1 : 1).slice(0, count);
    var indexedDB = { open: () => request({
      objectStoreNames: { contains: n => n in DATA.stores },
      close() {},
      transaction: name => ({ objectStore: () => ({
        getAllKeys: (range, count) => request(within(name, range, count).map(e => e[0])),
        getAll: (range, count) => request(within(name, range, count).map(e => e[1])),
        count: () => request(DATA.stores[name].length) }) }) }) };
    var bulkReads = [];
    var modules = {
      WAWebSchemaMessage: { getMessageTable: () => ({ bulkGet: async ids => {
        bulkReads.push(ids.length);
        const rows = new Map(DATA.stores.message);
        return ids.map(id => rows.get(id)) } }) },
      WAWebDBMessageSerialization: { messageFromDbRow: row => {
        if (row.broken) throw new TypeError('cannot decrypt 201000000009');
        return row.model } },
      WAWebSchemaReactions: { getReactionsTable: () => ({ all: async () => DATA.reactions }) },
      WAWebPollsVotesSchema: { getTable: () => ({ all: async () => DATA.votes
        .map(v => ({ ...v, selectedOptionLocalIds: new Uint8Array(v.selectedOptionLocalIds).buffer })) }) },
      WAWebDownloadManager: { downloadManager: { downloadAndMaybeDecrypt: async options => {
        downloads.push(options.directPath);
        const [what, value] = options.directPath.split(':');
        if (what !== 'size') {
          const e = new Error('invented failure');
          if (what === 'status') e.status = Number(value); else e.name = value;
          throw e }
        if (!options.mediaKey || !options.downloadQpl.addAnnotations({})) throw new TypeError('not enough to decrypt');
        const bytes = new Uint8Array(Number(value));
        for (let i = 0; i < bytes.length; i++) bytes[i] = i % 251;
        return bytes.buffer } } } };
    if (!DATA.votes) delete modules.WAWebPollsVotesSchema;
    var downloads = [];
    var require = name => { if (!(name in modules)) throw new Error('unknown module'); return modules[name] };
    """#
}
