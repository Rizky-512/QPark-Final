"""Transactional SQLite repository. One connection/transaction per API request."""
from contextlib import contextmanager
from pathlib import Path
import hashlib
import hmac
import json
import secrets
import sqlite3
import time
import uuid
from .management import ManagementMixin
from .customer_access import CustomerAccessMixin
from .rules import (RuleError, plate, charge, CAPACITY, RATE, QUOTE_SECONDS,
                    WINDOW_SECONDS, AUTH_SECONDS, LOGIN_SECONDS)

def uid(prefix):
    return prefix + '-' + uuid.uuid4().hex

def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()

def password_hash(password, salt):
    return hashlib.pbkdf2_hmac('sha256', password.encode(), bytes.fromhex(salt), 310000).hex()

class Store(ManagementMixin, CustomerAccessMixin):
    def __init__(self, path, clock=time.time, simulation=True, environment='demo'):
        if environment not in ('demo', 'test'):
            raise ValueError('Environment harus demo atau test.')
        self.environment = environment
        existing = Path(path).is_file() and Path(path).stat().st_size > 0
        self.path, self.clock = str(path), clock
        self.simulation = simulation
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        with self.connection() as db:
            if existing:
                try:
                    marker = db.execute("SELECT value FROM metadata WHERE key='environment'").fetchone()
                except sqlite3.Error:
                    raise ValueError('Database bukan database QPark yang dikenali.') from None
                previous = marker['value'] if marker else 'demo'
                if previous != environment:
                    raise ValueError('Database environment berbeda. Pilih database terpisah.')
            db.executescript(Path(__file__).with_name('schema.sql').read_text())
            db.execute("INSERT OR IGNORE INTO metadata VALUES('environment',?)", (environment,))
            db.execute('INSERT OR IGNORE INTO migrations VALUES(1,?)', (self.clock(),))
            db.execute('INSERT OR IGNORE INTO metadata VALUES(?,?)', ('qr_secret', secrets.token_hex(32)))
            self.migrate_v4(db)
            self.migrate_customer_access(db)
            from .locations_wallet import migrate_v5
            migrate_v5(self, db)
            from .ev_promos import migrate_v6
            migrate_v6(self, db)
            from .retail_qr import migrate_v7
            migrate_v7(self, db)
            self.secret = bytes.fromhex(db.execute("SELECT value FROM metadata WHERE key='qr_secret'").fetchone()[0])

    @contextmanager
    def connection(self):
        db = sqlite3.connect(self.path, timeout=10, isolation_level=None)
        db.row_factory = sqlite3.Row
        db.execute('PRAGMA foreign_keys=ON')
        db.execute('PRAGMA journal_mode=WAL')
        db.execute('PRAGMA busy_timeout=10000')
        try:
            yield db
        finally:
            db.close()

    def has_officers(self):
        with self.connection() as db:
            return db.execute('SELECT count(*) FROM officers').fetchone()[0] > 0

    def add_officer(self, username, password, role='PETUGAS'):
        if len(password) < 8 or not username.strip():
            raise RuleError('Username wajib diisi dan password minimum 8 karakter.')
        salt = secrets.token_hex(16)
        with self.connection() as db:
            db.execute('INSERT INTO officers(id,username,password_hash,salt,active,role) VALUES(?,?,?,?,1,?)',
                       (uid('OFF'), username.strip().lower(), password_hash(password, salt), salt, role))

    def audit(self, db, event, entity, actor, now, result='OK', location_id=None):
        db.execute(
            'INSERT INTO audit(id,entity_id,event_type,actor,server_time,result,location_id) VALUES(?,?,?,?,?,?,?)',
            (uid('AUD'), entity, event, actor, now, result, location_id),
        )

    def _officer_row(self, db, token, now):
        found = db.execute('''SELECT o.* FROM logins l JOIN officers o ON o.id=l.officer_id
                              WHERE l.digest=? AND l.revoked=0 AND l.expires_at>? AND o.active=1''',
                           (digest(token), now)).fetchone()
        if not found:
            raise RuleError('Sesi petugas tidak sah atau telah berakhir. Login kembali.', 'unauthorized', 401)
        return dict(found)

    def _officer(self, db, token, now):
        return self._officer_row(db, token, now)['id']

    def _location_for_staff(self, officer, requested=None):
        from .locations_wallet import DEFAULT_LOCATION_ID
        if officer['role'] == 'SUPERADMIN':
            return requested or DEFAULT_LOCATION_ID
        loc_id = officer.get('location_id') or DEFAULT_LOCATION_ID
        if requested and requested != loc_id:
            raise RuleError('Akun ini hanya dapat mengelola lokasi yang ditugaskan.', 'location_forbidden', 403)
        return loc_id

    def _check_session_location(self, officer, session):
        from .locations_wallet import DEFAULT_LOCATION_ID
        if officer['role'] == 'SUPERADMIN':
            return
        staff_loc = officer.get('location_id') or DEFAULT_LOCATION_ID
        sess_loc = session.get('location_id') or DEFAULT_LOCATION_ID
        if staff_loc != sess_loc:
            raise RuleError('Kendaraan ini terdaftar di lokasi parkir lain.', 'location_mismatch', 403)

    def qr(self, window_id):
        # Secret never leaves server. Persist only digest, rederive for authorized ticket lookup.
        return 'QPX.' + window_id + '.' + hmac.new(self.secret, window_id.encode(), hashlib.sha256).hexdigest()

    def _session(self, db, session_id):
        found = db.execute('SELECT * FROM sessions WHERE id=?', (session_id,)).fetchone()
        if not found:
            raise RuleError('Sesi parkir tidak ditemukan.', 'not_found', 404)
        return dict(found)

    def _window(self, db, sid):
        row = db.execute('SELECT * FROM windows WHERE session_id=? ORDER BY sequence DESC LIMIT 1', (sid,)).fetchone()
        return dict(row) if row else None

    def _maintain(self, db, now):
        from .ev_promos import maintain_ev_bookings
        maintain_ev_bookings(db, now)
        for a in db.execute("SELECT * FROM authorizations WHERE state='ACTIVE' AND expires_at<=?", (now,)).fetchall():
            db.execute("UPDATE authorizations SET state='EXPIRED' WHERE id=?", (a['id'],))
            db.execute("UPDATE sessions SET state='IN_AREA' WHERE id=? AND state='EXIT_AUTHORIZED'", (a['session_id'],))
            self.audit(db, 'AUTH_EXPIRED', a['id'], 'SYSTEM', now)
        db.execute("UPDATE invoices SET state='EXPIRED' WHERE kind='BASE' AND state='PENDING' AND expires_at<=?", (now,))
        for s in db.execute("SELECT * FROM sessions WHERE state='IN_AREA'").fetchall():
            w = self._window(db, s['id'])
            if w and now > w['deadline']:
                exists = db.execute('SELECT id FROM invoices WHERE window_id=?', (w['id'],)).fetchone()
                if not exists:
                    invoice_id = uid('INV')
                    db.execute('INSERT INTO invoices(id,session_id,kind,amount,hours,duration,issued_at,expires_at,state,window_id,paid_at) VALUES(?,?,?,?,?,?,?,?,?,?,NULL)',
                               (invoice_id, s['id'], 'PENALTY', s['hourly_rate'], 1, 0, now, None, 'PENDING', w['id']))
                    self.audit(db, 'PENALTY_CREATED', invoice_id, 'SYSTEM', now)

    def _view(self, db, sid, now, include_qr=True):
        from .locations_wallet import DEFAULT_LOCATION_ID
        s = self._session(db, sid)
        loc_id = s.get('location_id') or DEFAULT_LOCATION_ID
        loc = db.execute('SELECT name, address FROM locations WHERE id=?', (loc_id,)).fetchone()
        s['location_id'] = loc_id
        s['location_name'] = loc['name'] if loc else 'QPark'
        s['location_address'] = loc['address'] if loc else ''
        w = self._window(db, sid)
        invoices = [dict(x) for x in db.execute('SELECT * FROM invoices WHERE session_id=? ORDER BY issued_at,id', (sid,))]
        auth = db.execute("SELECT * FROM authorizations WHERE session_id=? AND state='ACTIVE'", (sid,)).fetchone()
        s.update(invoices=invoices, window=None, authorization=dict(auth) if auth else None,
                 server_time=now, amount_paid=sum(i['amount'] for i in invoices if i['state']=='PAID'))
        s['duration_seconds'] = max(0, (s['exited_at'] or now) - s['entered_at'])
        s['window_status'] = 'NONE' if not w else ('CONSUMED' if s['state']=='COMPLETED' else ('VALID' if now <= w['deadline'] or auth else 'EXPIRED'))
        if w:
            s['window'] = {k:v for k,v in w.items() if k!='token_digest'}
        if s['state']=='COMPLETED':
            s['payment_status']='Selesai'
        elif any(i['kind']=='PENALTY' and i['state']=='PENDING' for i in invoices):
            s['payment_status']='Tambahan belum dibayar'
        elif w:
            s['payment_status']='Lunas'
        else:
            s['payment_status']='Belum dibayar'
        s['exit_qr'] = self.qr(w['id']) if w and s['window_status']=='VALID' and include_qr else None
        return s

    def _token_window(self, db, token):
        if not isinstance(token, str) or not token.startswith('QPX.'):
            raise RuleError('QR keluar tidak dikenal. Jangan gunakan QR pembayaran.', 'invalid_qr')
        w = db.execute('SELECT * FROM windows WHERE token_digest=?', (digest(token),)).fetchone()
        if not w:
            raise RuleError('QR keluar tidak dikenal.', 'invalid_qr')
        s = self._session(db, w['session_id'])
        if s['state']=='COMPLETED':
            raise RuleError('Sesi sudah selesai; QR tidak berlaku.', 'completed')
        if self._window(db, s['id'])['id'] != w['id']:
            raise RuleError('QR versi lama. Minta QR keluar terbaru.', 'old_qr')
        return dict(w), s

    def _operation(self, db, action, data, actor, now, function):
        key = data.get('operation_key')
        if not isinstance(key, str) or len(key) < 8 or len(key) > 128:
            raise RuleError('Kunci operasi wajib 8–128 karakter.', 'operation_key', 400)
        fingerprint = digest(json.dumps(data, sort_keys=True, separators=(',', ':')))
        old = db.execute('SELECT * FROM operations WHERE key=?', (key,)).fetchone()
        if old:
            if old['action']!=action or old['actor']!=actor or old['fingerprint']!=fingerprint:
                raise RuleError('Kunci operasi telah dipakai untuk permintaan berbeda.', 'operation_conflict')
            result = json.loads(old['result'])
        else:
            result = function()
            db.execute('INSERT INTO operations VALUES(?,?,?,?,?,?)',
                       (key, action, fingerprint, actor, json.dumps(result), now))
        result = dict(result)
        if result.get('session_id'):
            result['session'] = self._view(db, result['session_id'], now)
        return result

    def dispatch(self, method, path, data=None, token='', *, customer_key=None):
        # None is reserved for trusted in-process callers/tests. HTTP always
        # supplies a string (including empty) and cannot bypass authorization.
        data = {} if data is None else data
        if not isinstance(data, dict):
            raise RuleError('Payload JSON harus objek.', 'payload', 400)
        with self.connection() as db:
            db.execute('BEGIN IMMEDIATE')
            now = self.clock()
            try:
                self._maintain(db, now)
                result = (self._dispatch(db, method, path, data, token, now)
                          if customer_key is None else
                          self.customer_dispatch(db, method, path, data, token, now, customer_key))
                db.commit()
                return {**result, 'server_time': now}
            except RuleError as e:
                # Maintenance/denial audit must persist even if business request is rejected.
                self.audit(db, 'REQUEST_REJECTED', path.split('?')[0], 'CLIENT', now, e.code)
                db.commit()
                raise
            except Exception:
                db.rollback()
                raise

    def _dispatch(self, db, method, path, data, token, now):
        from urllib.parse import urlsplit, parse_qs
        parts = urlsplit(path)
        path, query = parts.path, parse_qs(parts.query)
        if method=='GET' and path=='/api/health':
            return {'service':'qpark', 'version':5, 'simulation':self.simulation, 'environment':self.environment}
        if method=='POST' and path=='/api/login':
            username, password = data.get('username',''), data.get('password','')
            if not isinstance(username,str) or not isinstance(password,str):
                raise RuleError('Kredensial tidak valid.', 'credentials', 401)
            o = db.execute('SELECT * FROM officers WHERE username=? AND active=1', (username.strip().lower(),)).fetchone()
            salt = o['salt'] if o else '00'*16
            hashed = password_hash(password,salt)
            if not o or not hmac.compare_digest(hashed,o['password_hash']):
                raise RuleError('Nama pengguna atau kata sandi tidak valid.', 'credentials', 401)
            raw = secrets.token_urlsafe(32)
            db.execute('INSERT INTO logins VALUES(?,?,?,0)', (digest(raw),o['id'],now+LOGIN_SECONDS))
            self.audit(db,'LOGIN',o['id'],o['id'],now)
            loc_id = o['location_id']
            loc_row = db.execute('SELECT name FROM locations WHERE id=?', (loc_id,)).fetchone() if loc_id else None
            return {
                'token': raw, 'username': o['username'], 'role': o['role'],
                'location_id': loc_id, 'location_name': loc_row['name'] if loc_row else None,
                'expires_at': now + LOGIN_SECONDS,
            }
        if method=='POST' and path=='/api/logout':
            # Idempotent revoke even if already expired/revoked, but no leak of login details.
            login = db.execute('SELECT * FROM logins WHERE digest=?', (digest(token),)).fetchone()
            if login and not login['revoked']:
                db.execute('UPDATE logins SET revoked=1 WHERE digest=?',(digest(token),))
                self.audit(db,'LOGOUT',login['officer_id'],login['officer_id'],now)
            return {'revoked':True}
        if method=='GET' and path=='/api/capacity':
            from .vehicle_categories import capacity_view
            from .locations_wallet import DEFAULT_LOCATION_ID, get_location, list_locations_with_capacity
            from .ev_promos import ev_summary, active_promos_list
            req_loc = query.get('location_id', [''])[0] or None
            if not req_loc and token:
                try:
                    staff = self._officer_row(db, token, now)
                    req_loc = staff.get('location_id')
                except RuleError:
                    pass
            loc = get_location(db, req_loc or DEFAULT_LOCATION_ID)
            view = capacity_view(db, self.settings(db, loc['id']), loc['id'])
            view['ev'] = ev_summary(db, loc)
            view['location'] = {'id': loc['id'], 'name': loc['name'], 'address': loc['address'], 'active': bool(loc['active'])}
            view['locations'] = list_locations_with_capacity(db, include_inactive=False)
            view['promos'] = active_promos_list(db, now)
            return view
        if method=='GET' and path=='/api/ticket':
            p=plate(query.get('plate',[''])[0])
            found=db.execute("SELECT id FROM sessions WHERE plate=? AND state!='COMPLETED'",(p,)).fetchone()
            # Completed ticket only when explicitly tracking that exact previous session.
            previous=query.get('previous',[''])[0]
            if not found and previous:
                found=db.execute('SELECT id FROM sessions WHERE id=? AND plate=?',(previous,p)).fetchone()
            return {'session':self._view(db,found['id'],now) if found else None}
        if method=='POST' and path=='/api/invoice':
            sid=data.get('session_id')
            s=self._session(db,sid)
            if s['state']=='COMPLETED':raise RuleError('Sesi telah selesai.','completed')
            pending=db.execute("SELECT * FROM invoices WHERE session_id=? AND state='PENDING'",(sid,)).fetchone()
            if not pending and not self._window(db,sid):
                duration=now-s['entered_at'];hours,amount=charge(duration, s['hourly_rate']);inv=uid('INV')
                db.execute('INSERT INTO invoices(id,session_id,kind,amount,hours,duration,issued_at,expires_at,state,window_id,paid_at) VALUES(?,?,?,?,?,?,?,?,?,?,NULL)',
                           (inv,sid,'BASE',amount,hours,duration,now,now+QUOTE_SECONDS,'PENDING',None))
                self.audit(db,'INVOICE_CREATED',inv,'DRIVER',now)
                pending=db.execute('SELECT * FROM invoices WHERE id=?',(inv,)).fetchone()
            return {'invoice':dict(pending) if pending else None,'session':self._view(db,sid,now)}
        if method=='POST' and path=='/api/payment':
            if not self.simulation:
                raise RuleError('Simulator pembayaran dinonaktifkan pada server ini.', 'simulation_disabled', 403)
            def pay():
                inv=db.execute('SELECT * FROM invoices WHERE id=?',(data.get('invoice_id'),)).fetchone()
                if not inv:raise RuleError('Tagihan tidak ditemukan.','invoice',404)
                sid=inv['session_id']
                # Invoice success is globally idempotent, also for a second device/key.
                if inv['state']=='PAID':
                    a=db.execute("SELECT * FROM attempts WHERE invoice_id=? AND outcome='SUCCESS'",(inv['id'],)).fetchone()
                    return {'session_id':sid,'invoice_id':inv['id'],'outcome':'SUCCESS','attempt_id':a['id'],'paid_at':inv['paid_at']}
                if inv['state']=='EXPIRED' or (inv['expires_at'] is not None and now>=inv['expires_at']):
                    raise RuleError('Tagihan kedaluwarsa. Buka tagihan baru.','invoice_expired')
                if self._session(db,sid)['state']!='IN_AREA':raise RuleError('Sesi tidak dapat dibayar saat ini.','state')
                outcome=data.get('outcome')
                if outcome not in ('PENDING','SUCCESS','FAILED'):raise RuleError('Hasil simulasi tidak valid.','outcome',400)
                return self.settle(db, inv, outcome, data['operation_key'], 'DRIVER', 'QR_SIMULASI', now)
            return self._operation(db,'payment',data,'DRIVER',now,pay)
        from .locations_wallet import wallet_dispatch
        loc_wallet = wallet_dispatch(self, db, method, path, query, data, token, now, None)
        if loc_wallet is not None:
            return loc_wallet
        from .ev_promos import ev_promo_dispatch
        ev_promo = ev_promo_dispatch(self, db, method, path, query, data, token, now, None)
        if ev_promo is not None:
            return ev_promo
        from .retail_qr import retail_qr_dispatch
        retail_res = retail_qr_dispatch(self, db, method, path, query, data, token, now, None)
        if retail_res is not None:
            return retail_res
        extra=self.extra_dispatch(db, method, path, query, data, token, now)
        if extra is not None:return extra
        if path.startswith('/api/officer/'):
            officer = self._officer_row(db, token, now)
            actor = officer['id']
            if method=='GET' and path=='/api/officer/monitor':
                q=query.get('q',[''])[0].upper().replace(' ','')
                req_loc = query.get('location_id', [''])[0] or None
                if officer['role'] == 'SUPERADMIN' and not req_loc:
                    rows=db.execute("SELECT id FROM sessions WHERE state!='COMPLETED' AND instr(plate,?)>0 ORDER BY entered_at DESC",(q,)).fetchall()
                else:
                    loc_id = self._location_for_staff(officer, req_loc)
                    rows=db.execute("SELECT id FROM sessions WHERE state!='COMPLETED' AND location_id=? AND instr(plate,?)>0 ORDER BY entered_at DESC",(loc_id, q)).fetchall()
                return {'sessions':[self._view(db,s['id'],now,False) for s in rows]}
            if method=='POST' and path=='/api/officer/entry':
                def enter():
                    loc_id = self._location_for_staff(officer, data.get('location_id'))
                    p=plate(data.get('plate'))
                    if data.get('verified') is not True or not (data.get('image_source')=='manual' or (data.get('image_readable') is True and data.get('image_source') in ('test_photo','camera'))):
                        raise RuleError('Kendaraan wajib diverifikasi. Jika menggunakan gambar, pastikan gambar terbaca.','verification',400)
                    if db.execute("SELECT 1 FROM sessions WHERE plate=? AND state!='COMPLETED'",(p,)).fetchone():
                        raise RuleError('Nopol masih memiliki sesi aktif.','duplicate_plate')
                    from .retail_qr import overdue_postpaid_for_plate
                    overdue = overdue_postpaid_for_plate(db, p, now)
                    if overdue['blocked']:
                        amt_str = f"Rp{overdue['overdue_postpaid_amount']:,}".replace(',', '.')
                        raise RuleError(
                            f'Akses masuk diblokir: pemilik nopol memiliki tunggakan Bayar Nanti melewati batas 1×24 jam ({amt_str}). Lunasi di aplikasi QPark (otomatis terpotong saat Top Up).',
                            'postpaid_overdue',
                            409,
                        )
                    registered=db.execute('SELECT owner, vehicle_type FROM vehicle_categories WHERE plate=? LIMIT 1',(p,)).fetchone()
                    kind=registered['vehicle_type'] if registered else data.get('vehicle_type','MOBIL')
                    if kind not in ('MOBIL','MOTOR'):raise RuleError('Pilih Mobil atau Motor.','vehicle',400)
                    settings=self.settings(db, loc_id)
                    if db.execute("SELECT count(*) FROM sessions WHERE state!='COMPLETED' AND vehicle_type=? AND location_id=?",(kind, loc_id)).fetchone()[0]>=settings['motor_capacity' if kind=='MOTOR' else 'car_capacity']:
                        raise RuleError('Area parkir penuh. Kendaraan ditolak.','full')
                    sid=uid('QP')
                    db.execute("INSERT INTO sessions(id,plate,entered_at,entered_by,state,vehicle_type,hourly_rate,location_id) VALUES(?,?,?,?,'IN_AREA',?,?,?)",(sid,p,now,actor,kind,settings['motor_rate' if kind=='MOTOR' else 'car_rate'],loc_id))
                    auto_linked = False
                    if registered and registered['owner']:
                        db.execute('INSERT OR IGNORE INTO customer_links(session_id, owner) VALUES(?,?)', (sid, registered['owner']))
                        auto_linked = True
                    self.audit(db,'ENTRY',sid,actor,now,data['image_source'],location_id=loc_id)
                    return {'session_id':sid,'auto_linked':auto_linked}
                return self._operation(db,'entry',data,actor,now,enter)
            if method=='POST' and path=='/api/officer/scan':
                w,s=self._token_window(db,data.get('qr',''))
                self._check_session_location(officer, s)
                if s['state']!='EXIT_AUTHORIZED' and now>w['deadline']:
                    raise RuleError('Izin 15 menit habis. Lunasi tagihan tambahan sesuai tarif kendaraan.','window_expired')
                return {'session':self._view(db,s['id'],now)}
            if method=='POST' and path=='/api/officer/authorize':
                def authorize():
                    w,s=self._token_window(db,data.get('qr',''))
                    self._check_session_location(officer, s)
                    if data.get('verified') is not True or plate(data.get('plate'))!=s['plate']:
                        raise RuleError('Nopol kendaraan harus cocok dan diverifikasi petugas.','plate_mismatch')
                    existing=db.execute("SELECT id FROM authorizations WHERE session_id=? AND state='ACTIVE'",(s['id'],)).fetchone()
                    if existing:return {'session_id':s['id'],'authorization_id':existing['id']}
                    if now>w['deadline']:raise RuleError('Izin 15 menit habis. Lunasi tagihan tambahan sesuai tarif kendaraan.','window_expired')
                    aid=uid('AUTH')
                    db.execute("INSERT INTO authorizations VALUES(?,?,?,?,?,?,'ACTIVE')",(aid,s['id'],w['id'],actor,now,now+AUTH_SECONDS))
                    db.execute("UPDATE sessions SET state='EXIT_AUTHORIZED' WHERE id=?",(s['id'],))
                    self.audit(db,'AUTHORIZE',aid,actor,now)
                    return {'session_id':s['id'],'authorization_id':aid}
                return self._operation(db,'authorize',data,actor,now,authorize)
            if method=='POST' and path in ('/api/officer/complete','/api/officer/cancel'):
                complete=path.endswith('/complete')
                def finish():
                    sid=data.get('session_id');s=self._session(db,sid)
                    self._check_session_location(officer, s)
                    a=db.execute('SELECT * FROM authorizations WHERE id=? AND session_id=?',(data.get('authorization_id'),sid)).fetchone()
                    if not a:raise RuleError('Persetujuan keluar tidak ditemukan.','authorization')
                    if complete and s['state']=='COMPLETED' and a['state']=='COMPLETED':return {'session_id':sid,'authorization_id':a['id']}
                    if not complete and a['state']=='CANCELLED':return {'session_id':sid,'authorization_id':a['id']}
                    if a['state']!='ACTIVE' or now>=a['expires_at']:
                        raise RuleError('Persetujuan 120 detik sudah habis. Verifikasi ulang.','authorization_expired')
                    if complete and data.get('passed') is not True:
                        raise RuleError('Konfirmasi kendaraan benar-benar sudah lewat.','verification',400)
                    db.execute('UPDATE authorizations SET state=? WHERE id=?',('COMPLETED' if complete else 'CANCELLED',a['id']))
                    if complete:db.execute("UPDATE sessions SET state='COMPLETED',exited_at=?,exited_by=? WHERE id=?",(now,actor,sid))
                    else:db.execute("UPDATE sessions SET state='IN_AREA' WHERE id=?",(sid,))
                    self.audit(db,'EXIT' if complete else 'AUTH_CANCELLED',sid,actor,now)
                    self._maintain(db,now)
                    return {'session_id':sid,'authorization_id':a['id']}
                return self._operation(db,'complete' if complete else 'cancel',data,actor,now,finish)
        raise RuleError('Endpoint tidak ditemukan.','not_found',404)
