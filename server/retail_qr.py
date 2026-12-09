"""Retail/Tenant QR, Cashier validation, and Bayar Nanti (Postpaid) safeguards."""
import re
from .rules import RuleError, plate, charge, QUOTE_SECONDS, WINDOW_SECONDS
from .locations_wallet import get_location, parse_payment_qr, wallet_view
from .ev_promos import compute_promo_discount

POSTPAID_LIMIT = 25000
POSTPAID_DUE_SECONDS = 86400  # 1x24 jam


def normalize_phone(raw):
    if not isinstance(raw, str):
        raise RuleError('Masukkan nomor HP aktif yang valid (contoh: 08123456789).', 'phone', 400)
    digits = re.sub(r'[^0-9+]', '', raw.strip())
    if digits.startswith('+62'):
        digits = '0' + digits[3:]
    elif digits.startswith('62') and len(digits) >= 11:
        digits = '0' + digits[2:]
    if not re.fullmatch(r'08\d{7,12}', digits):
        raise RuleError('Format nomor HP tidak valid. Gunakan nomor Indonesia aktif (08xxxxxxxxxx).', 'phone', 400)
    return digits


def overdue_postpaid_for_plate(db, norm_plate, now):
    """Returns overdue (>24h unpaid) Bayar Nanti OR plate-level unpaid-exit blacklist status."""
    blk_amt = 0
    blk_reason = None
    try:
        brow = db.execute(
            'SELECT amount, reason FROM blocked_plates WHERE plate=? AND cleared_at IS NULL',
            (norm_plate,),
        ).fetchone()
        if brow:
            blk_amt = int(brow['amount'])
            blk_reason = brow['reason']
    except Exception:
        pass
    reg = db.execute('SELECT owner FROM vehicle_categories WHERE plate=? LIMIT 1', (norm_plate,)).fetchone()
    rows = []
    if reg:
        try:
            rows = db.execute(
                '''SELECT amount, coalesce(due_at, created_at + ?) AS due_at
                   FROM postpaid_bills
                   WHERE owner=? AND status='UNPAID' AND coalesce(due_at, created_at + ?) <= ?''',
                (POSTPAID_DUE_SECONDS, reg['owner'], POSTPAID_DUE_SECONDS, now),
            ).fetchall()
        except Exception:
            rows = []
    if not rows and blk_amt <= 0:
        return {'blocked': False, 'overdue_postpaid_count': 0, 'overdue_postpaid_amount': 0, 'overdue_due_at': None}
    total = max(sum(int(r['amount']) for r in rows), blk_amt)
    earliest = min((float(r['due_at']) for r in rows), default=None)
    return {
        'blocked': True,
        'overdue_postpaid_count': max(len(rows), 1 if blk_amt > 0 else 0),
        'overdue_postpaid_amount': total,
        'overdue_due_at': earliest,
        'blocked_reason': blk_reason,
    }


def auto_debit_postpaid_on_topup(store, db, owner, now):
    """Automatically settles unpaid Bayar Nanti bills using newly topped-up wallet balance."""
    from .store import uid
    try:
        unpaid = db.execute(
            "SELECT * FROM postpaid_bills WHERE owner=? AND status='UNPAID' ORDER BY created_at ASC",
            (owner,),
        ).fetchall()
    except Exception:
        return {'auto_debited_amount': 0, 'auto_debited_count': 0}
    if not unpaid:
        return {'auto_debited_amount': 0, 'auto_debited_count': 0}
    wrow = db.execute('SELECT balance FROM wallets WHERE owner=?', (owner,)).fetchone()
    bal = int(wrow['balance']) if wrow else 0
    debited_total = 0
    debited_count = 0
    for bill in unpaid:
        amt = int(bill['amount'])
        if bal < amt:
            break
        bal -= amt
        debited_total += amt
        debited_count += 1
        db.execute('UPDATE wallets SET balance=?, updated_at=? WHERE owner=?', (bal, now, owner))
        db.execute(
            "UPDATE postpaid_bills SET status='PAID', paid_at=?, paid_method='AUTO_DEBIT_TOPUP' WHERE id=?",
            (now, bill['id']),
        )
        db.execute(
            'INSERT INTO wallet_transactions VALUES(?,?,?,?,?,?,?,?)',
            (
                uid('WLT'),
                owner,
                'PAYMENT',
                amt,
                bal,
                f"Auto-debit pelunasan Bayar Nanti · {bill['plate']} ({bill['location_name']})",
                bill['id'],
                now,
            ),
        )
        store.audit(db, 'POSTPAID_AUTO_DEBIT', bill['id'], owner, now, str(amt), location_id=bill['location_id'])
    remaining_unpaid = db.execute(
        "SELECT count(*) FROM postpaid_bills WHERE owner=? AND status='UNPAID'", (owner,)
    ).fetchone()[0]
    if remaining_unpaid == 0:
        db.execute(
            "UPDATE blocked_plates SET cleared_at=? WHERE cleared_at IS NULL AND plate IN (SELECT plate FROM vehicle_categories WHERE owner=?)",
            (now, owner),
        )
    return {'auto_debited_amount': debited_total, 'auto_debited_count': debited_count}


def migrate_v7(store, db):
    """Add postpaid_bills table for Bayar Nanti (Postpaid) and promo target scope."""
    db.execute('BEGIN IMMEDIATE')
    db.executescript('''
      CREATE TABLE IF NOT EXISTS postpaid_bills (
        id TEXT PRIMARY KEY,
        owner TEXT NOT NULL,
        session_id TEXT NOT NULL REFERENCES sessions(id),
        invoice_id TEXT NOT NULL REFERENCES invoices(id),
        location_id TEXT NOT NULL,
        location_name TEXT NOT NULL DEFAULT 'QPark',
        plate TEXT NOT NULL,
        amount INTEGER NOT NULL CHECK(amount > 0),
        status TEXT NOT NULL CHECK(status IN ('UNPAID', 'PAID')),
        created_at REAL NOT NULL,
        paid_at REAL,
        paid_method TEXT
      );
      CREATE INDEX IF NOT EXISTS postpaid_owner_status ON postpaid_bills(owner, status, created_at DESC);
      CREATE TABLE IF NOT EXISTS customer_phones (
        owner TEXT PRIMARY KEY,
        phone TEXT NOT NULL,
        updated_at REAL NOT NULL
      );
      CREATE TABLE IF NOT EXISTS blocked_plates (
        plate TEXT PRIMARY KEY,
        session_id TEXT,
        location_id TEXT,
        location_name TEXT,
        amount INTEGER NOT NULL DEFAULT 0,
        reason TEXT NOT NULL DEFAULT 'Keluar tanpa melunasi tagihan parkir (Free-Flow).',
        created_at REAL NOT NULL,
        cleared_at REAL
      );
    ''')
    pb_cols = {x['name'] for x in db.execute('PRAGMA table_info(postpaid_bills)')}
    if 'due_at' not in pb_cols:
        db.execute('ALTER TABLE postpaid_bills ADD COLUMN due_at REAL')
        db.execute('UPDATE postpaid_bills SET due_at = created_at + ? WHERE due_at IS NULL', (POSTPAID_DUE_SECONDS,))
    promo_cols = {x['name'] for x in db.execute('PRAGMA table_info(promos)')}
    if 'target' not in promo_cols:
        db.execute("ALTER TABLE promos ADD COLUMN target TEXT NOT NULL DEFAULT 'PARKING'")
    ev_cols = {x['name'] for x in db.execute('PRAGMA table_info(ev_bookings)')}
    if 'promo_id' not in ev_cols:
        db.execute('ALTER TABLE ev_bookings ADD COLUMN promo_id TEXT')
    if 'promo_title' not in ev_cols:
        db.execute("ALTER TABLE ev_bookings ADD COLUMN promo_title TEXT NOT NULL DEFAULT ''")
    now = store.clock()
    if not db.execute('SELECT 1 FROM migrations WHERE version=6').fetchone():
        # Seed sample Gratis Charge EV & Gratis Parkir Resto promos for demo locations.
        for pid, lid, title, desc, code, dtype, dval, target in [
            (
                'PRM-SEED-EV1',
                'LOC-DEFAULT',
                'Gratis Charge EV 1 Jam · Mall Sentral',
                'Gratis biaya EV Charging untuk pengunjung mall (validasi transaksi/promo pengelola).',
                'EVGRATIS',
                'PERCENT',
                100,
                'EV',
            ),
            (
                'PRM-SEED-RESTO',
                'LOC-5',
                'Gratis Parkir Pengunjung Resto',
                'Parkir Rp0 khusus pelanggan kuliner Ruko Kaliurang (validasi kasir atau klaim promo).',
                'RESTOFREE',
                'PERCENT',
                100,
                'PARKING',
            ),
        ]:
            if db.execute('SELECT 1 FROM locations WHERE id=?', (lid,)).fetchone():
                db.execute(
                    '''INSERT OR IGNORE INTO promos
                       (id, location_id, title, description, code, discount_type, discount_value, starts_at, ends_at, active, created_by, created_at, target)
                       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 'SYSTEM', ?, ?)''',
                    (pid, lid, title, desc, code, dtype, dval, now - 3600, now + 30 * 86400, now, target),
                )
        db.execute('INSERT INTO migrations VALUES(6, ?)', (now,))
    db.commit()


def postpaid_view(db, owner, now=None):
    import time as _time
    current = _time.time() if now is None else now
    phone_val = None
    try:
        prow = db.execute('SELECT phone FROM customer_phones WHERE owner=?', (owner,)).fetchone()
        if prow:
            phone_val = prow['phone']
    except Exception:
        pass
    try:
        rows = db.execute(
            '''SELECT id, session_id, invoice_id, location_id, location_name, plate, amount, status, created_at,
                      coalesce(due_at, created_at + ?) AS due_at, paid_at, paid_method
               FROM postpaid_bills WHERE owner=? ORDER BY (status='UNPAID') DESC, created_at DESC LIMIT 30''',
            (POSTPAID_DUE_SECONDS, owner),
        ).fetchall()
    except Exception:
        return {
            'phone': phone_val,
            'postpaid_limit': POSTPAID_LIMIT,
            'postpaid_total': 0,
            'postpaid_unpaid_count': 0,
            'postpaid_overdue_count': 0,
            'postpaid_overdue_amount': 0,
            'postpaid_bills': [],
        }
    bills = []
    unpaid_total = 0
    unpaid_count = 0
    overdue_count = 0
    overdue_amount = 0
    for r in rows:
        item = dict(r)
        is_overdue = item['status'] == 'UNPAID' and float(item['due_at']) <= current
        item['overdue'] = is_overdue
        bills.append(item)
        if item['status'] == 'UNPAID':
            unpaid_total += int(item['amount'])
            unpaid_count += 1
            if is_overdue:
                overdue_count += 1
                overdue_amount += int(item['amount'])
    return {
        'phone': phone_val,
        'postpaid_limit': POSTPAID_LIMIT,
        'postpaid_total': unpaid_total,
        'postpaid_unpaid_count': unpaid_count,
        'postpaid_overdue_count': overdue_count,
        'postpaid_overdue_amount': overdue_amount,
        'postpaid_bills': bills,
    }


def parse_location_qr(raw):
    """Extract location_id from `QPARK-LOC:<id>` or direct location id."""
    if not isinstance(raw, str):
        raise RuleError('Kode QR lokasi parkir tidak valid.', 'invalid_qr', 400)
    text = raw.strip()
    if text.upper().startswith('QPARK-LOC:'):
        loc_id = text[len('QPARK-LOC:'):].strip()
    else:
        loc_id = text
    if not loc_id or len(loc_id) > 80:
        raise RuleError('Kode QR lokasi parkir tidak valid.', 'invalid_qr', 400)
    return loc_id


def parse_cashier_qr(db, raw):
    """Resolve active session_id from QPK.<session_id>, QPP.<invoice_id>, session_id, or plate."""
    if not isinstance(raw, str) or not raw.strip():
        raise RuleError('Masukkan atau pindai QR tiket parkir pelanggan.', 'invalid_qr', 400)
    text = raw.strip()
    if text.startswith('QPK.'):
        sid = text[len('QPK.'):].strip()
        row = db.execute('SELECT * FROM sessions WHERE id=?', (sid,)).fetchone()
        if not row:
            raise RuleError('Tiket parkir tidak ditemukan.', 'not_found', 404)
        return dict(row)
    if text.startswith('QPP.'):
        inv_id = parse_payment_qr(text)
        inv = db.execute('SELECT session_id FROM invoices WHERE id=?', (inv_id,)).fetchone()
        if not inv:
            raise RuleError('Tagihan parkir tidak ditemukan.', 'invoice', 404)
        row = db.execute('SELECT * FROM sessions WHERE id=?', (inv['session_id'],)).fetchone()
        if not row:
            raise RuleError('Sesi parkir tidak ditemukan.', 'not_found', 404)
        return dict(row)
    by_id = db.execute('SELECT * FROM sessions WHERE id=?', (text,)).fetchone()
    if by_id:
        return dict(by_id)
    try:
        p = plate(text)
    except RuleError:
        raise RuleError('QR tiket parkir tidak dikenali. Gunakan QR Tiket (QPK) atau nomor polisi.', 'invalid_qr', 400)
    by_plate = db.execute("SELECT * FROM sessions WHERE plate=? AND state!='COMPLETED'", (p,)).fetchone()
    if not by_plate:
        raise RuleError(f'Tidak ada sesi parkir aktif untuk nopol {p}.', 'not_found', 404)
    return dict(by_plate)


def retail_qr_dispatch(store, db, method, path, query, data, token, now, owner):
    from .store import uid, digest

    if path == '/api/customer/checkin' and method == 'POST':
        if owner is None:
            raise RuleError('Identitas pelanggan diperlukan.', 'customer_identity', 401)

        def do_checkin():
            raw_loc = data.get('qr') or data.get('location_id') or ''
            loc_id = parse_location_qr(raw_loc)
            loc = get_location(db, loc_id)
            if not loc['active']:
                raise RuleError('Lokasi parkir sedang nonaktif.', 'location_inactive', 409)

            p = plate(data.get('plate'))
            if db.execute("SELECT 1 FROM sessions WHERE plate=? AND state!='COMPLETED'", (p,)).fetchone():
                raise RuleError('Kendaraan ini masih memiliki sesi parkir aktif.', 'duplicate_plate', 409)

            registered = db.execute(
                'SELECT vehicle_type FROM vehicle_categories WHERE owner=? AND plate=?',
                (owner, p),
            ).fetchone()
            global_reg = db.execute(
                'SELECT vehicle_type FROM vehicle_categories WHERE plate=? LIMIT 1',
                (p,),
            ).fetchone()
            kind = data.get('vehicle_type') or (registered['vehicle_type'] if registered else None) or (global_reg['vehicle_type'] if global_reg else 'MOBIL')
            if kind not in ('MOBIL', 'MOTOR'):
                raise RuleError('Pilih kategori Mobil atau Motor.', 'vehicle', 400)
            if not registered:
                db.execute(
                    'INSERT OR IGNORE INTO vehicle_categories(owner, plate, vehicle_type, is_ev) VALUES(?,?,?,0)',
                    (owner, p, kind),
                )

            cap_key = 'motor_capacity' if kind == 'MOTOR' else 'car_capacity'
            rate_key = 'motor_rate' if kind == 'MOTOR' else 'car_rate'
            used = db.execute(
                "SELECT count(*) FROM sessions WHERE state!='COMPLETED' AND vehicle_type=? AND location_id=?",
                (kind, loc['id']),
            ).fetchone()[0]
            if used >= loc[cap_key]:
                raise RuleError(f'Slot parkir {kind.title()} di {loc["name"]} sedang penuh.', 'full', 409)

            hourly_rate = int(loc[rate_key])
            loc_officer = (
                db.execute('SELECT id FROM officers WHERE location_id=? LIMIT 1', (loc['id'],)).fetchone()
                or db.execute('SELECT id FROM officers LIMIT 1').fetchone()
            )
            if not loc_officer:
                raise RuleError('Belum ada akun pengelola/petugas di sistem.', 'no_officer', 500)
            sid = uid('QP')
            db.execute(
                "INSERT INTO sessions(id,plate,entered_at,entered_by,state,vehicle_type,hourly_rate,location_id) VALUES(?,?,?,?,'IN_AREA',?,?,?)",
                (sid, p, now, loc_officer['id'], kind, hourly_rate, loc['id']),
            )
            db.execute('INSERT OR IGNORE INTO customer_links(session_id, owner) VALUES(?,?)', (sid, owner))
            store.audit(db, 'SELF_CHECKIN', sid, owner, now, loc['id'], location_id=loc['id'])

            pay_now = data.get('pay_now') is True
            paid_now = False
            payable = 0
            discount = 0
            invoice_id = None

            if pay_now:
                pay_method = data.get('pay_method') or 'EWALLET'
                if pay_method not in ('EWALLET', 'QR_SIMULASI'):
                    raise RuleError('Metode bayar instan tidak valid.', 'payment_method', 400)
                if pay_method == 'QR_SIMULASI' and not store.simulation:
                    raise RuleError('Simulator pembayaran dinonaktifkan pada server ini.', 'simulation_disabled', 403)
                promo_id = data.get('promo_id') or None
                discount, promo = compute_promo_discount(db, promo_id, loc['id'], hourly_rate, now)
                payable = max(0, hourly_rate - discount)
                invoice_id = uid('INV')
                db.execute(
                    'INSERT INTO invoices(id,session_id,kind,amount,hours,duration,issued_at,expires_at,state,window_id,paid_at) VALUES(?,?,?,?,?,?,?,?,?,?,NULL)',
                    (invoice_id, sid, 'BASE', payable, 1, 0, now, now + QUOTE_SECONDS, 'PENDING', None),
                )
                if pay_method == 'EWALLET':
                    wrow = db.execute('SELECT balance FROM wallets WHERE owner=?', (owner,)).fetchone()
                    bal = wrow['balance'] if wrow else 0
                    if bal < payable:
                        raise RuleError('Saldo Dompet QPark tidak mencukupi. Silakan Top Up atau pilih Bayar di Kasir.', 'insufficient_balance', 409)
                    new_bal = bal - payable
                    db.execute(
                        'INSERT INTO wallets(owner, balance, updated_at) VALUES(?,?,?) ON CONFLICT(owner) DO UPDATE SET balance=excluded.balance, updated_at=excluded.updated_at',
                        (owner, new_bal, now),
                    )
                    if payable > 0:
                        promo_note = f' (Promo: {promo["title"]})' if promo else ''
                        db.execute(
                            'INSERT INTO wallet_transactions VALUES(?,?,?,?,?,?,?,?)',
                            (uid('WLT'), owner, 'PAYMENT', payable, new_bal,
                             f'Check-in & bayar parkir {p} · {loc["name"]}{promo_note}', invoice_id, now),
                        )
                att_id = uid('PAY')
                db.execute('INSERT INTO attempts VALUES(?,?,?,?,?)', (att_id, invoice_id, data['operation_key'], 'SUCCESS', now))
                win_id = uid('WIN')
                db.execute(
                    'INSERT INTO windows VALUES(?,?,?,?,?,?,?)',
                    (win_id, sid, invoice_id, 1, now, now + WINDOW_SECONDS, digest(store.qr(win_id))),
                )
                db.execute(
                    "UPDATE invoices SET state='PAID', paid_at=?, payment_method=?, paid_by=? WHERE id=?",
                    (now, pay_method, owner, invoice_id),
                )
                store.audit(db, 'PAYMENT_SUCCESS', invoice_id, owner, now, pay_method, location_id=loc['id'])
                paid_now = True

            return {
                'session_id': sid,
                'invoice_id': invoice_id,
                'paid_now': paid_now,
                'payable': payable,
                'discount': discount,
            }

        res = store._operation(db, 'self_checkin', data, owner, now, do_checkin)
        return {**res, **wallet_view(db, owner)}

    if path == '/api/officer/cashier-inspect' and method == 'POST':
        officer = store._officer_row(db, token, now)
        raw = data.get('qr') or data.get('session_id') or data.get('plate') or ''
        s = parse_cashier_qr(db, str(raw))
        store._check_session_location(officer, s)
        if s['state'] == 'COMPLETED':
            raise RuleError('Sesi parkir ini sudah selesai.', 'completed', 409)
        view = store._view(db, s['id'], now, include_qr=False)
        pending = db.execute("SELECT * FROM invoices WHERE session_id=? AND state='PENDING'", (s['id'],)).fetchone()
        already_paid = view['window_status'] == 'VALID' and not pending
        if already_paid:
            due = 0
        elif pending:
            due = int(pending['amount'])
        else:
            _, due = charge(now - s['entered_at'], s['hourly_rate'])
        return {'session': view, 'due_amount': due, 'already_paid': already_paid}

    if path == '/api/officer/cashier-settle' and method == 'POST':
        officer = store._officer_row(db, token, now)
        actor = officer['id']

        def settle_cashier():
            sid = data.get('session_id')
            mode = data.get('mode', 'CASHIER_PAID')
            if mode not in ('CASHIER_PAID', 'CASHIER_FREE'):
                raise RuleError('Pilih mode Bayar di Kasir atau Gratis Parkir.', 'mode', 400)
            s = store._session(db, sid)
            store._check_session_location(officer, s)
            if s['state'] == 'COMPLETED':
                raise RuleError('Sesi parkir sudah selesai.', 'completed', 409)
            if s['state'] != 'IN_AREA':
                raise RuleError('Sesi tidak dapat diproses kasir saat ini.', 'state', 409)

            pending = db.execute("SELECT * FROM invoices WHERE session_id=? AND state='PENDING'", (sid,)).fetchone()
            view = store._view(db, sid, now, include_qr=False)
            if view['window_status'] == 'VALID' and not pending:
                return {'session_id': sid, 'mode': mode, 'amount_charged': 0, 'settled': True}

            duration = max(0, now - s['entered_at'])
            hours, computed_amount = charge(duration, s['hourly_rate'])
            is_free = mode == 'CASHIER_FREE'
            charged = 0 if is_free else (int(pending['amount']) if pending else computed_amount)
            method_label = 'GRATIS_KASIR' if is_free else 'KASIR'

            if pending:
                inv_id = pending['id']
                if is_free:
                    db.execute('UPDATE invoices SET amount=0 WHERE id=?', (inv_id,))
            else:
                inv_id = uid('INV')
                db.execute(
                    'INSERT INTO invoices(id,session_id,kind,amount,hours,duration,issued_at,expires_at,state,window_id,paid_at) VALUES(?,?,?,?,?,?,?,?,?,?,NULL)',
                    (inv_id, sid, 'BASE', charged, hours, duration, now, now + QUOTE_SECONDS, 'PENDING', None),
                )

            att_id = uid('PAY')
            db.execute('INSERT INTO attempts VALUES(?,?,?,?,?)', (att_id, inv_id, data['operation_key'], 'SUCCESS', now))
            seq = (db.execute('SELECT max(sequence) FROM windows WHERE session_id=?', (sid,)).fetchone()[0] or 0) + 1
            win_id = uid('WIN')
            db.execute(
                'INSERT INTO windows VALUES(?,?,?,?,?,?,?)',
                (win_id, sid, inv_id, seq, now, now + WINDOW_SECONDS, digest(store.qr(win_id))),
            )
            db.execute(
                "UPDATE invoices SET state='PAID', paid_at=?, payment_method=?, received=?, change_amount=0, paid_by=? WHERE id=?",
                (now, method_label, charged, actor, inv_id),
            )
            note = str(data.get('note', '')).strip()[:120]
            store.audit(db, 'CASHIER_SETTLED', sid, actor, now, f'{method_label}:{note}' if note else method_label, location_id=s.get('location_id'))
            return {'session_id': sid, 'invoice_id': inv_id, 'mode': mode, 'amount_charged': charged, 'settled': True}

        return store._operation(db, 'cashier_settle', data, actor, now, settle_cashier)

    if path == '/api/customer/pay-later' and method == 'POST':
        if owner is None:
            raise RuleError('Identitas pelanggan diperlukan.', 'customer_identity', 401)

        def do_pay_later():
            sid = data.get('session_id')
            if not db.execute('SELECT 1 FROM customer_links WHERE session_id=? AND owner=?', (sid, owner)).fetchone():
                raise RuleError('Tiket tidak tersedia untuk akun ini.', 'ticket_owner', 403)
            s = store._session(db, sid)
            if s['state'] != 'IN_AREA':
                raise RuleError('Sesi tidak dapat menggunakan Bayar Nanti saat ini.', 'state', 409)
            pending = db.execute("SELECT * FROM invoices WHERE session_id=? AND state='PENDING'", (sid,)).fetchone()
            view = store._view(db, sid, now, include_qr=False)
            if view['window_status'] == 'VALID' and not pending:
                return {'session_id': sid, 'deferred': True, 'amount': 0}

            duration = max(0, now - s['entered_at'])
            hours, computed_amount = charge(duration, s['hourly_rate'])
            amount = int(pending['amount']) if pending else computed_amount

            unpaid_rows = db.execute(
                "SELECT amount FROM postpaid_bills WHERE owner=? AND status='UNPAID'",
                (owner,),
            ).fetchall()
            if len(unpaid_rows) >= 1:
                raise RuleError(
                    'Masih ada 1 tagihan Bayar Nanti berjalan yang belum lunas. Lunasi terlebih dahulu di tab Dompet (atau Top Up untuk auto-debit).',
                    'postpaid_active_limit',
                    409,
                )
            unpaid_now = sum(int(r['amount']) for r in unpaid_rows)
            if unpaid_now + amount > POSTPAID_LIMIT:
                raise RuleError(
                    f'Batas Bayar Nanti Rp{POSTPAID_LIMIT:,} terlampaui (tagihan saat ini Rp{unpaid_now:,}). Lunasi dulu di tab Dompet.'.replace(',', '.'),
                    'postpaid_limit',
                    409,
                )

            if pending:
                inv_id = pending['id']
            else:
                inv_id = uid('INV')
                db.execute(
                    'INSERT INTO invoices(id,session_id,kind,amount,hours,duration,issued_at,expires_at,state,window_id,paid_at) VALUES(?,?,?,?,?,?,?,?,?,?,NULL)',
                    (inv_id, sid, 'BASE', amount, hours, duration, now, now + QUOTE_SECONDS, 'PENDING', None),
                )

            att_id = uid('PAY')
            db.execute('INSERT INTO attempts VALUES(?,?,?,?,?)', (att_id, inv_id, data['operation_key'], 'SUCCESS', now))
            seq = (db.execute('SELECT max(sequence) FROM windows WHERE session_id=?', (sid,)).fetchone()[0] or 0) + 1
            win_id = uid('WIN')
            db.execute(
                'INSERT INTO windows VALUES(?,?,?,?,?,?,?)',
                (win_id, sid, inv_id, seq, now, now + WINDOW_SECONDS, digest(store.qr(win_id))),
            )
            db.execute(
                "UPDATE invoices SET state='PAID', paid_at=?, payment_method='BAYAR_NANTI', paid_by=? WHERE id=?",
                (now, owner, inv_id),
            )
            loc_id = s.get('location_id') or 'LOC-DEFAULT'
            loc = db.execute('SELECT name FROM locations WHERE id=?', (loc_id,)).fetchone()
            loc_name = loc['name'] if loc else 'QPark'
            bill_id = uid('PBL')
            due_at = now + POSTPAID_DUE_SECONDS
            db.execute(
                '''INSERT INTO postpaid_bills
                   (id, owner, session_id, invoice_id, location_id, location_name, plate, amount, status, created_at, due_at, paid_at, paid_method)
                   VALUES(?,?,?,?,?,?,?,?,?,?,?,NULL,NULL)''',
                (bill_id, owner, sid, inv_id, loc_id, loc_name, s['plate'], amount, 'UNPAID', now, due_at),
            )
            store.audit(db, 'PAY_LATER', bill_id, owner, now, str(amount), location_id=loc_id)
            return {'session_id': sid, 'invoice_id': inv_id, 'bill_id': bill_id, 'deferred': True, 'amount': amount, 'due_at': due_at}

        res = store._operation(db, 'pay_later', data, owner, now, do_pay_later)
        return {**res, **wallet_view(db, owner, now)}

    if path == '/api/customer/postpaid/settle' and method == 'POST':
        if owner is None:
            raise RuleError('Identitas pelanggan diperlukan.', 'customer_identity', 401)

        def do_settle_postpaid():
            method_used = data.get('method') or 'EWALLET'
            if method_used not in ('EWALLET', 'QR_SIMULASI'):
                raise RuleError('Pilih metode pelunasan Dompet QPark atau QRIS simulasi.', 'payment_method', 400)
            if method_used == 'QR_SIMULASI' and not store.simulation:
                raise RuleError('Simulator pembayaran dinonaktifkan pada server ini.', 'simulation_disabled', 403)
            bill_id = data.get('bill_id')
            if bill_id:
                rows = db.execute(
                    "SELECT * FROM postpaid_bills WHERE id=? AND owner=? AND status='UNPAID'",
                    (bill_id, owner),
                ).fetchall()
            else:
                rows = db.execute(
                    "SELECT * FROM postpaid_bills WHERE owner=? AND status='UNPAID' ORDER BY created_at",
                    (owner,),
                ).fetchall()
            if not rows:
                return {'settled_count': 0, 'settled_amount': 0}
            total = sum(int(r['amount']) for r in rows)
            if method_used == 'EWALLET':
                wrow = db.execute('SELECT balance FROM wallets WHERE owner=?', (owner,)).fetchone()
                bal = wrow['balance'] if wrow else 0
                if bal < total:
                    raise RuleError('Saldo Dompet QPark tidak mencukupi untuk melunasi tagihan tertunda.', 'insufficient_balance', 409)
                new_bal = bal - total
                db.execute(
                    'INSERT INTO wallets(owner, balance, updated_at) VALUES(?,?,?) ON CONFLICT(owner) DO UPDATE SET balance=excluded.balance, updated_at=excluded.updated_at',
                    (owner, new_bal, now),
                )
                db.execute(
                    'INSERT INTO wallet_transactions VALUES(?,?,?,?,?,?,?,?)',
                    (uid('WLT'), owner, 'PAYMENT', total, new_bal,
                     f'Pelunasan Bayar Nanti ({len(rows)} tagihan parkir)', data['operation_key'], now),
                )
            for r in rows:
                db.execute(
                    "UPDATE postpaid_bills SET status='PAID', paid_at=?, paid_method=? WHERE id=?",
                    (now, method_used, r['id']),
                )
            remaining_unpaid = db.execute(
                "SELECT count(*) FROM postpaid_bills WHERE owner=? AND status='UNPAID'", (owner,)
            ).fetchone()[0]
            if remaining_unpaid == 0:
                db.execute(
                    "UPDATE blocked_plates SET cleared_at=? WHERE cleared_at IS NULL AND plate IN (SELECT plate FROM vehicle_categories WHERE owner=?)",
                    (now, owner),
                )
            store.audit(db, 'POSTPAID_SETTLED', owner, owner, now, f'{len(rows)}:{total}:{method_used}')
            return {'settled_count': len(rows), 'settled_amount': total, 'method': method_used}

        res = store._operation(db, 'postpaid_settle', data, owner, now, do_settle_postpaid)
        return {**res, **wallet_view(db, owner, now)}

    if path == '/api/customer/phone' and method == 'POST':
        if owner is None:
            raise RuleError('Identitas pelanggan diperlukan.', 'customer_identity', 401)
        phone_norm = normalize_phone(data.get('phone', ''))
        db.execute(
            'INSERT INTO customer_phones(owner, phone, updated_at) VALUES(?,?,?) ON CONFLICT(owner) DO UPDATE SET phone=excluded.phone, updated_at=excluded.updated_at',
            (owner, phone_norm, now),
        )
        store.audit(db, 'PHONE_UPDATED', owner, owner, now, phone_norm[-4:])
        return {'phone': phone_norm, **wallet_view(db, owner, now)}

    if path == '/api/officer/quick-complete' and method == 'POST':
        officer = store._officer_row(db, token, now)
        actor = officer['id']

        def do_quick_complete():
            sid = data.get('session_id')
            s = store._session(db, sid)
            store._check_session_location(officer, s)
            if s['state'] == 'COMPLETED':
                return {'session_id': sid, 'completed': True}
            view = store._view(db, sid, now, include_qr=False)
            if view['window_status'] != 'VALID':
                raise RuleError('Tiket belum lunas atau batas waktu keluar sudah habis.', 'not_paid', 409)
            db.execute("UPDATE authorizations SET state='COMPLETED' WHERE session_id=? AND state='ACTIVE'", (sid,))
            db.execute("UPDATE sessions SET state='COMPLETED', exited_at=?, exited_by=? WHERE id=?", (now, actor, sid))
            store.audit(db, 'EXIT', sid, actor, now, 'QUICK_COMPLETE', location_id=s.get('location_id'))
            return {'session_id': sid, 'completed': True}

        return store._operation(db, 'quick_complete', data, actor, now, do_quick_complete)

    if path == '/api/customer/simulate-exit' and method == 'POST':
        if owner is None:
            raise RuleError('Identitas pelanggan diperlukan.', 'customer_identity', 401)

        def do_simulate_exit():
            sid = data.get('session_id')
            s = store._session(db, sid)
            owns_plate = db.execute(
                'SELECT 1 FROM vehicle_categories WHERE plate=? AND owner=?',
                (s['plate'], owner),
            ).fetchone() is not None
            if s.get('customer_key') and s['customer_key'] != owner and not owns_plate:
                raise RuleError('Tiket parkir ini bukan milik akun Anda.', 'forbidden', 403)
            if s['state'] == 'COMPLETED':
                return {'session_id': sid, 'completed': True}
            view = store._view(db, sid, now, include_qr=False)
            if view['window_status'] != 'VALID':
                raise RuleError('Selesaikan pembayaran atau aktifkan Bayar Nanti sebelum keluar.', 'not_paid', 409)
            db.execute("UPDATE authorizations SET state='COMPLETED' WHERE session_id=? AND state='ACTIVE'", (sid,))
            db.execute("UPDATE sessions SET state='COMPLETED', exited_at=?, exited_by=? WHERE id=?", (now, None, sid))
            store.audit(db, 'EXIT', sid, owner, now, 'FREEFLOW_SIMULATED', location_id=s.get('location_id'))
            return {'session_id': sid, 'completed': True}

        res = store._operation(db, 'customer_simulate_exit', data, owner, now, do_simulate_exit)
        return {**res, 'session': store._view(db, res['session_id'], now, include_qr=False), 'server_time': now}

    if path == '/api/officer/flag-unpaid-exit' and method == 'POST':
        from .store import uid
        officer = store._officer_row(db, token, now)
        actor = officer['id']

        def do_flag_unpaid():
            sid = data.get('session_id')
            s = store._session(db, sid)
            store._check_session_location(officer, s)
            loc = get_location(db, s.get('location_id') or 'LOC-DEFAULT')
            loc_name = loc['name'] if loc else (s.get('location_id') or 'QPark')
            hours, due_amt = charge(max(0.0, now - s['entered_at']), s['hourly_rate'])
            if s['state'] != 'COMPLETED':
                db.execute("UPDATE authorizations SET state='CANCELLED' WHERE session_id=? AND state='ACTIVE'", (sid,))
                db.execute("UPDATE sessions SET state='COMPLETED', exited_at=?, exited_by=? WHERE id=?", (now, actor, sid))
            db.execute(
                '''INSERT INTO blocked_plates(plate, session_id, location_id, location_name, amount, reason, created_at, cleared_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?, NULL)
                   ON CONFLICT(plate) DO UPDATE SET
                     session_id=excluded.session_id, location_id=excluded.location_id,
                     location_name=excluded.location_name, amount=blocked_plates.amount+excluded.amount,
                     reason=excluded.reason, created_at=excluded.created_at, cleared_at=NULL''',
                (s['plate'], sid, s.get('location_id') or 'LOC-DEFAULT', loc_name, due_amt,
                 'Keluar tanpa melunasi tagihan parkir (Free-Flow).', now),
            )
            reg = db.execute('SELECT owner FROM vehicle_categories WHERE plate=? LIMIT 1', (s['plate'],)).fetchone()
            if reg:
                inv_id = uid('INV')
                db.execute(
                    "INSERT INTO invoices(id,session_id,kind,amount,hours,duration,issued_at,expires_at,state,window_id,paid_at,payment_method,paid_by) VALUES(?,?,?,?,?,?,?,?,?,NULL,?,?,?)",
                    (inv_id, sid, 'BASE', due_amt, hours, max(0.0, now - s['entered_at']), now, now, 'PAID', now, 'BAYAR_NANTI', actor),
                )
                db.execute(
                    '''INSERT INTO postpaid_bills
                       (id, owner, session_id, invoice_id, location_id, location_name, plate, amount, status, created_at, due_at, paid_at, paid_method)
                       VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'UNPAID', ?, ?, NULL, NULL)''',
                    (uid('PBD'), reg['owner'], sid, inv_id, s.get('location_id') or 'LOC-DEFAULT', loc_name, s['plate'], due_amt, now, now),
                )
            store.audit(db, 'UNPAID_EXIT_FLAGGED', sid, actor, now, f"{s['plate']}:{due_amt}", location_id=s.get('location_id'))
            return {'session_id': sid, 'flagged': True, 'blocked_plate': s['plate'], 'amount': due_amt}

        res = store._operation(db, 'flag_unpaid_exit', data, actor, now, do_flag_unpaid)
        return {**res, 'session': store._view(db, res['session_id'], now, include_qr=False), 'server_time': now}

    return None
