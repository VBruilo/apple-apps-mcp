/// JavaScript for Automation (JXA) run by osascript. It talks to Mail.app.
/// Input arrives as one JSON string in argv, so no user text is ever spliced into script source.
/// Output is one JSON object: {"result": …} or {"error": …, "kind": …, "number": …}.
let mailScript = #"""
function run(argv) {
  const p = JSON.parse(argv[0]);
  const Mail = Application('Mail');
  try {
    const op = OPS[p.op];
    if (!op) fail('invalid', 'unknown operation ' + p.op);
    return JSON.stringify({ result: op(Mail, p) });
  } catch (e) {
    return JSON.stringify({ error: String((e && e.message) || e), kind: (e && e.kind) || null, number: (e && e.errorNumber) || null });
  }
}

function fail(kind, message) { const e = new Error(message); e.kind = kind; throw e; }

const SEP = '::';

function pad(n) { return (n < 10 ? '0' : '') + n; }
function fmt(d) {
  if (!d) return null;
  return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate()) + ' ' + pad(d.getHours()) + ':' + pad(d.getMinutes());
}

function accounts(Mail) { return Mail.accounts().filter(a => a.enabled()); }

// Full path of a mailbox inside its account, e.g. "Projects/2026". Top-level boxes have the account as container.
function pathOf(mb) {
  const names = [mb.name()];
  let c = mb.container();
  for (let i = 0; i < 20; i++) {
    let cls = null;
    try { cls = c.class(); } catch (e) { break; }
    if (cls !== 'mailbox') break;
    names.unshift(c.name());
    c = c.container();
  }
  return names.join('/');
}

function boxesOf(account) { return account.mailboxes().map(mb => ({ mb: mb, path: pathOf(mb) })); }

function accountNamed(Mail, name) {
  const all = accounts(Mail);
  const a = all.find(x => x.name().toLowerCase() === String(name).toLowerCase());
  if (!a) fail('notFound', "account '" + name + "'. Available: " + all.map(x => x.name()).join(', '));
  return a;
}

// Finds mailboxes by path (case-insensitive). Without account, every enabled account is searched.
function findBoxes(Mail, accountName, path) {
  const accts = accountName ? [accountNamed(Mail, accountName)] : accounts(Mail);
  const out = [];
  accts.forEach(a => boxesOf(a).forEach(b => {
    if (b.path.toLowerCase() === String(path).toLowerCase()) out.push({ account: a.name(), path: b.path, mb: b.mb });
  }));
  return out;
}

function oneBox(Mail, accountName, path) {
  const found = findBoxes(Mail, accountName, path);
  if (found.length === 0) fail('notFound', "mailbox '" + path + "'" + (accountName ? " in account '" + accountName + "'" : '') + '. Use mail_list_mailboxes.');
  if (found.length > 1) fail('invalid', "mailbox '" + path + "' exists in several accounts (" + found.map(f => f.account).join(', ') + '). Pass account.');
  return found[0];
}

function parseId(id) {
  const parts = String(id).split(SEP);
  const n = parseInt(parts[parts.length - 1], 10);
  if (parts.length < 3 || isNaN(n)) fail('invalid', "'" + id + "' is not a message id from this server");
  return { account: parts[0], path: parts.slice(1, -1).join(SEP), n: n };
}

function messageById(Mail, id) {
  const ref = parseId(id);
  const box = oneBox(Mail, ref.account, ref.path);
  const m = box.mb.messages.byId(ref.n);
  if (!m.exists()) fail('notFound', 'message ' + id + ' (it may have been moved or deleted; list again)');
  return { m: m, box: box, id: id };
}

function addressOf(s) {
  const m = /<([^>]+)>/.exec(String(s || ''));
  return (m ? m[1] : String(s || '')).trim();
}

function uniq(list) {
  const seen = {};
  return list.filter(a => { const k = a.toLowerCase(); if (seen[k]) return false; seen[k] = true; return true; });
}

function makeId(account, path, n) { return account + SEP + path + SEP + n; }

const OPS = {
  mailboxes: function (Mail, p) {
    return accounts(Mail).map(a => ({
      account: a.name(),
      addresses: a.emailAddresses(),
      mailboxes: boxesOf(a).map(b => ({ path: b.path, messages: b.mb.messages.length, unread: b.mb.unreadCount() })),
    }));
  },

  list: function (Mail, p) {
    let targets;
    if (p.mailbox === '*') {
      const accts = p.account ? [accountNamed(Mail, p.account)] : accounts(Mail);
      targets = [];
      accts.forEach(a => boxesOf(a).forEach(b => targets.push({ account: a.name(), path: b.path, mb: b.mb })));
    } else {
      targets = findBoxes(Mail, p.account, p.mailbox || 'INBOX');
      if (targets.length === 0) fail('notFound', "mailbox '" + (p.mailbox || 'INBOX') + "'. Use mail_list_mailboxes.");
    }
    const fromQ = p.from ? p.from.toLowerCase() : null;
    const subjQ = p.subject ? p.subject.toLowerCase() : null;
    const rows = [];
    const skipped = [];
    targets.forEach(t => {
      const msgs = t.mb.messages;
      let ids, subjects, senders, dates, read, flagged;
      try {
        ids = msgs.id();
        if (ids.length === 0) return;
        subjects = msgs.subject(); senders = msgs.sender(); dates = msgs.dateReceived();
        read = msgs.readStatus(); flagged = msgs.flaggedStatus();
      } catch (e) {
        // Some special mailboxes (e.g. "Notes") cannot be read through scripting.
        skipped.push(t.account + '/' + t.path);
        return;
      }
      for (let i = 0; i < ids.length; i++) {
        const d = dates[i], t0 = d ? d.getTime() : 0;
        if (p.unread_only && read[i]) continue;
        if (p.flagged_only && !flagged[i]) continue;
        if (p.since != null && t0 < p.since) continue;
        if (p.before != null && t0 >= p.before) continue;
        if (fromQ && String(senders[i] || '').toLowerCase().indexOf(fromQ) < 0) continue;
        if (subjQ && String(subjects[i] || '').toLowerCase().indexOf(subjQ) < 0) continue;
        rows.push({ t: t0, row: {
          id: makeId(t.account, t.path, ids[i]), subject: subjects[i], from: senders[i], date: fmt(d),
          read: read[i], flagged: flagged[i], account: t.account, mailbox: t.path } });
      }
    });
    rows.sort((a, b) => b.t - a.t);
    const limit = p.limit || 25;
    const res = { total_matches: rows.length, returned: Math.min(limit, rows.length),
      mailboxes_scanned: targets.length - skipped.length, messages: rows.slice(0, limit).map(r => r.row) };
    if (skipped.length) res.mailboxes_skipped = skipped;
    return res;
  },

  get: function (Mail, p) {
    const x = messageById(Mail, p.id), m = x.m;
    let body = m.content() || '';
    const max = p.max_chars || 20000;
    const truncated = body.length > max;
    if (truncated) body = body.slice(0, max);
    const atts = m.mailAttachments;
    const attNames = atts.name();
    let attSizes = [];
    try { attSizes = atts.fileSize(); } catch (e) {}
    return {
      id: x.id, subject: m.subject(), from: m.sender(), reply_to: m.replyTo(),
      to: m.toRecipients.address(), cc: m.ccRecipients.address(),
      date_received: fmt(m.dateReceived()), date_sent: fmt(m.dateSent()),
      read: m.readStatus(), flagged: m.flaggedStatus(), account: x.box.account, mailbox: x.box.path,
      message_id: m.messageId(),
      attachments: attNames.map((n, i) => ({ name: n, bytes: attSizes[i] == null ? null : attSizes[i] })),
      body: body, body_truncated: truncated,
    };
  },

  update: function (Mail, p) {
    let target = null;
    if (p.move_to) target = p.move_to_account ? oneBox(Mail, p.move_to_account, p.move_to) : null;
    const results = [];
    p.ids.forEach(id => {
      const x = messageById(Mail, id), m = x.m;
      if (p.read != null) m.readStatus = p.read;
      if (p.flagged != null) m.flaggedStatus = p.flagged;
      if (!p.move_to) { results.push({ id: id, read: m.readStatus(), flagged: m.flaggedStatus() }); return; }
      const dest = target || oneBox(Mail, x.box.account, p.move_to);
      if (dest.account === x.box.account && dest.path === x.box.path) { results.push({ id: id, note: 'already in ' + dest.path }); return; }
      const mid = m.messageId();
      Mail.move(m, { to: dest.mb });
      let newId = null;
      for (let i = 0; i < 10 && newId === null; i++) {
        const hits = dest.mb.messages.whose({ messageId: mid }).id();
        if (hits.length) newId = makeId(dest.account, dest.path, hits[hits.length - 1]);
        else delay(0.3);
      }
      results.push({ id: newId, previous_id: id, moved_to: dest.account + '/' + dest.path, note: newId ? undefined : 'moved, but the new id is not known yet; list the mailbox' });
    });
    return results;
  },

  draft: function (Mail, p) {
    let to = (p.to || []).slice(), cc = (p.cc || []).slice();
    let subject = p.subject || '', body = p.body || '', from = p.from || null;
    if (p.reply_to_id) {
      // Built as a plain new message: Mail ignores body text set on a scripted reply.
      const x = messageById(Mail, p.reply_to_id), m = x.m;
      const acct = accountNamed(Mail, x.box.account);
      const own = acct.emailAddresses().map(a => a.toLowerCase());
      const notOwn = a => own.indexOf(a.toLowerCase()) < 0;
      const origFrom = addressOf(m.replyTo() || m.sender());
      const origSubject = m.subject() || '';
      let rcpt = notOwn(origFrom) ? [origFrom] : m.toRecipients.address();
      let rcptCc = [];
      if (p.reply_all) {
        rcpt = rcpt.concat(m.toRecipients.address().filter(notOwn));
        rcptCc = m.ccRecipients.address().filter(notOwn);
      }
      to = uniq(rcpt.concat(to));
      cc = uniq(rcptCc.concat(cc)).filter(a => to.indexOf(a) < 0);
      if (!subject) subject = /^(re|aw|antw):/i.test(origSubject) ? origSubject : 'Re: ' + origSubject;
      const quoted = (m.content() || '').split('\n').map(l => '> ' + l).join('\n');
      body = body + '\n\nOn ' + fmt(m.dateReceived()) + ', ' + m.sender() + ' wrote:\n' + quoted;
      if (!from) from = acct.emailAddresses()[0];
    }
    const props = { subject: subject, content: body, visible: true };
    if (from) props.sender = from;
    const o = Mail.OutgoingMessage(props);
    Mail.outgoingMessages.push(o);
    to.forEach(a => o.toRecipients.push(Mail.ToRecipient({ address: a })));
    cc.forEach(a => o.ccRecipients.push(Mail.CcRecipient({ address: a })));
    (p.bcc || []).forEach(a => o.bccRecipients.push(Mail.BccRecipient({ address: a })));
    o.save();
    Mail.activate();
    return {
      status: 'Draft opened in a Mail window and saved to Drafts. It was NOT sent; the user reviews and sends it in Mail.',
      subject: o.subject(), from: o.sender(),
      to: o.toRecipients.address(), cc: o.ccRecipients.address(), bcc: o.bccRecipients.address(),
    };
  },
};
"""#
