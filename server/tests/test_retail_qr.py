"""Tests for retail/minimarket Location QR self check-in, instant pay, and cashier settlement."""
import tempfile
import unittest
from pathlib import Path
from server.store import Store
from server.rules import RuleError


class RetailQrTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.now = 1800000000.0
        self.store = Store(Path(self.tmp.name) / 'test.db', clock=lambda: self.now, environment='test')
        self.cust_a = 'a' * 48
        self.cust_b = 'b' * 48
        self.petugas_e = self.store.dispatch(
            'POST', '/api/login', {'username': 'petugas_e', 'password': 'petugas123'}
        )['token']
        self.petugas_b = self.store.dispatch(
            'POST', '/api/login', {'username': 'petugas_b', 'password': 'petugas123'}
        )['token']

    def tearDown(self):
        self.tmp.cleanup()

    def test_self_checkin_and_cashier_paid_flow(self):
        # 1. Customer scans Location QR Poster (`QPARK-LOC:LOC-5`) and checks in (pay later at cashier)
        res = self.store.dispatch(
            'POST',
            '/api/customer/checkin',
            {
                'qr': 'QPARK-LOC:LOC-5',
                'plate': 'AB 1234 XY',
                'vehicle_type': 'MOTOR',
                'pay_now': False,
                'operation_key': 'checkin-op-0001',
            },
            customer_key=self.cust_a,
        )
        self.assertFalse(res['paid_now'])
        session = res['session']
        self.assertEqual(session['location_id'], 'LOC-5')
        self.assertEqual(session['window_status'], 'NONE')

        # 2. Ticket is immediately visible to customer WITHOUT legacy staff link code!
        ticket = self.store.dispatch(
            'GET', '/api/ticket?plate=AB1234XY', customer_key=self.cust_a
        )['session']
        self.assertIsNotNone(ticket)
        self.assertEqual(ticket['id'], session['id'])

        # 3. Cashier at another store (LOC-2) is blocked from inspecting LOC-5 ticket
        with self.assertRaises(RuleError) as ctx:
            self.store.dispatch(
                'POST',
                '/api/officer/cashier-inspect',
                {'qr': f"QPK.{session['id']}"},
                token=self.petugas_b,
            )
        self.assertEqual(ctx.exception.code, 'location_mismatch')

        # 4. Cashier at LOC-5 inspects QPK.<session_id> and settles via CASHIER_PAID
        insp = self.store.dispatch(
            'POST',
            '/api/officer/cashier-inspect',
            {'qr': f"QPK.{session['id']}"},
            token=self.petugas_e,
        )
        self.assertFalse(insp['already_paid'])
        self.assertEqual(insp['due_amount'], 2000)

        settled = self.store.dispatch(
            'POST',
            '/api/officer/cashier-settle',
            {
                'session_id': session['id'],
                'mode': 'CASHIER_PAID',
                'note': 'Struk belanja #88',
                'operation_key': 'cashier-settle-001',
            },
            token=self.petugas_e,
        )
        self.assertTrue(settled['settled'])
        self.assertEqual(settled['amount_charged'], 2000)

        # 5. Customer ticket now shows LUNAS + valid exit QR
        after = self.store.dispatch(
            'GET', '/api/ticket?plate=AB1234XY', customer_key=self.cust_a
        )['session']
        self.assertEqual(after['window_status'], 'VALID')
        self.assertEqual(after['payment_status'], 'Lunas')
        self.assertTrue(after['exit_qr'].startswith('QPX.'))

    def test_self_checkin_and_cashier_free_validation(self):
        res = self.store.dispatch(
            'POST',
            '/api/customer/checkin',
            {
                'qr': 'QPARK-LOC:LOC-5',
                'plate': 'AB 9999 ZZ',
                'vehicle_type': 'MOBIL',
                'pay_now': False,
                'operation_key': 'checkin-op-0002',
            },
            customer_key=self.cust_b,
        )
        sid = res['session']['id']
        settled = self.store.dispatch(
            'POST',
            '/api/officer/cashier-settle',
            {
                'session_id': sid,
                'mode': 'CASHIER_FREE',
                'note': 'Belanja >= Rp50.000',
                'operation_key': 'cashier-free-001',
            },
            token=self.petugas_e,
        )
        self.assertEqual(settled['amount_charged'], 0)
        after = self.store.dispatch(
            'GET', '/api/ticket?plate=AB9999ZZ', customer_key=self.cust_b
        )['session']
        self.assertEqual(after['window_status'], 'VALID')
        self.assertEqual(after['amount_paid'], 0)
        self.assertEqual(after['invoices'][0]['payment_method'], 'GRATIS_KASIR')

    def test_self_checkin_instant_pay_with_wallet_and_promo(self):
        self.store.dispatch(
            'POST',
            '/api/wallet/topup',
            {'amount': 20000, 'operation_key': 'topup-instant-001'},
            customer_key=self.cust_a,
        )
        res = self.store.dispatch(
            'POST',
            '/api/customer/checkin',
            {
                'qr': 'QPARK-LOC:LOC-5',
                'plate': 'AB 7777 AA',
                'vehicle_type': 'MOBIL',
                'pay_now': True,
                'pay_method': 'EWALLET',
                'promo_id': 'PRM-SEED-4',  # Rp2.000 off at LOC-5 (4000 -> 2000)
                'operation_key': 'checkin-instant-001',
            },
            customer_key=self.cust_a,
        )
        self.assertTrue(res['paid_now'])
        self.assertEqual(res['discount'], 2000)
        self.assertEqual(res['payable'], 2000)
        self.assertEqual(res['balance'], 18000)
        self.assertEqual(res['session']['window_status'], 'VALID')
        self.assertTrue(res['session']['exit_qr'].startswith('QPX.'))

    def test_quota_2_cars_2_motors_unique_plate_and_auto_tiket(self):
        # Register 2 cars + 2 motors on cust_a
        for p, kind in [('AB1001AA', 'MOBIL'), ('AB1002AA', 'MOBIL'), ('AB2001AA', 'MOTOR'), ('AB2002AA', 'MOTOR')]:
            self.store.dispatch(
                'POST',
                '/api/customer/vehicle-type',
                {'plate': p, 'vehicle_type': kind, 'is_ev': False},
                customer_key=self.cust_a,
            )
        # 3rd car fails quota
        with self.assertRaises(RuleError) as ctx:
            self.store.dispatch(
                'POST',
                '/api/customer/vehicle-type',
                {'plate': 'AB1003AA', 'vehicle_type': 'MOBIL', 'is_ev': False},
                customer_key=self.cust_a,
            )
        self.assertEqual(ctx.exception.code, 'vehicle_quota')

        # 3rd motor fails quota
        with self.assertRaises(RuleError) as ctx2:
            self.store.dispatch(
                'POST',
                '/api/customer/vehicle-type',
                {'plate': 'AB2003AA', 'vehicle_type': 'MOTOR', 'is_ev': False},
                customer_key=self.cust_a,
            )
        self.assertEqual(ctx2.exception.code, 'vehicle_quota')

        # cust_b CANNOT register cust_a's plate
        with self.assertRaises(RuleError) as ctx3:
            self.store.dispatch(
                'POST',
                '/api/customer/vehicle-type',
                {'plate': 'AB1001AA', 'vehicle_type': 'MOBIL', 'is_ev': False},
                customer_key=self.cust_b,
            )
        self.assertEqual(ctx3.exception.code, 'plate_taken')

        # Officer enters AB1001AA -> AUTO-TIKET immediately visible to cust_a without /api/officer/link!
        entry = self.store.dispatch(
            'POST',
            '/api/officer/entry',
            {
                'plate': 'AB1001AA',
                'vehicle_type': 'MOBIL',
                'verified': True,
                'image_source': 'manual',
                'operation_key': 'auto-entry-001',
            },
            token=self.petugas_e,
        )
        self.assertTrue(entry['auto_linked'])
        ticket = self.store.dispatch(
            'GET', '/api/ticket?plate=AB1001AA', customer_key=self.cust_a
        )['session']
        self.assertIsNotNone(ticket)
        self.assertEqual(ticket['id'], entry['session']['id'])

        # Top up wallet first, then test Bayar Nanti -> manual settle with wallet
        self.store.dispatch(
            'POST',
            '/api/wallet/topup',
            {'amount': 10000, 'operation_key': 'topup-pl-001'},
            customer_key=self.cust_a,
        )
        pl = self.store.dispatch(
            'POST',
            '/api/customer/pay-later',
            {'session_id': ticket['id'], 'operation_key': 'pay-later-001'},
            customer_key=self.cust_a,
        )
        self.assertTrue(pl['deferred'])
        self.assertEqual(pl['postpaid_total'], 4000)
        self.assertEqual(pl['session']['window_status'], 'VALID')

        settled = self.store.dispatch(
            'POST',
            '/api/customer/postpaid/settle',
            {'method': 'EWALLET', 'operation_key': 'settle-pl-001'},
            customer_key=self.cust_a,
        )
        self.assertEqual(settled['settled_amount'], 4000)
        self.assertEqual(settled['postpaid_total'], 0)
        self.assertEqual(settled['balance'], 6000)

    def test_free_ev_charge_promo_booking(self):
        self.store.dispatch(
            'POST',
            '/api/customer/vehicle-type',
            {'plate': 'B9999EV', 'vehicle_type': 'MOBIL', 'is_ev': True},
            customer_key=self.cust_a,
        )
        booked = self.store.dispatch(
            'POST',
            '/api/ev/book',
            {
                'location_id': 'LOC-DEFAULT',
                'plate': 'B9999EV',
                'duration_hours': 1,
                'promo_id': 'PRM-SEED-EV1',
                'operation_key': 'ev-free-001',
            },
            customer_key=self.cust_a,
        )
        self.assertEqual(booked['booking']['estimated_cost'], 0)
        self.assertEqual(booked['booking']['promo_id'], 'PRM-SEED-EV1')

    def test_bayar_nanti_safeguards_max1_autodebit_overdue_autoblock_and_phone(self):
        # 1. Save active phone number
        ph = self.store.dispatch(
            'POST', '/api/customer/phone', {'phone': '+62 812-3456-7890'}, customer_key=self.cust_a
        )
        self.assertEqual(ph['phone'], '081234567890')

        # 2. Register 2 cars for cust_a, enter Car 1 -> Pay Later -> Quick Complete exit
        self.store.dispatch(
            'POST', '/api/customer/vehicle-type', {'plate': 'AB5501AA', 'vehicle_type': 'MOBIL'}, customer_key=self.cust_a
        )
        self.store.dispatch(
            'POST', '/api/customer/vehicle-type', {'plate': 'AB5502AA', 'vehicle_type': 'MOBIL'}, customer_key=self.cust_a
        )
        e1 = self.store.dispatch(
            'POST', '/api/officer/entry',
            {'plate': 'AB5501AA', 'vehicle_type': 'MOBIL', 'verified': True, 'image_source': 'manual', 'operation_key': 'bn-entry-0001'},
            token=self.petugas_e,
        )
        pl1 = self.store.dispatch(
            'POST', '/api/customer/pay-later',
            {'session_id': e1['session']['id'], 'operation_key': 'bn-paylater-01'},
            customer_key=self.cust_a,
        )
        self.assertEqual(pl1['postpaid_unpaid_count'], 1)
        self.assertEqual(pl1['postpaid_total'], 4000)

        # Quick exit releases slot immediately
        qc = self.store.dispatch(
            'POST', '/api/officer/quick-complete',
            {'session_id': e1['session']['id'], 'operation_key': 'bn-qcomplete-1'},
            token=self.petugas_e,
        )
        self.assertTrue(qc['completed'])
        self.assertEqual(qc['session']['state'], 'COMPLETED')

        # 3. Enter Car 2 within 24h (allowed because not yet overdue), but 2nd Bayar Nanti is BLOCKED (max 1 active)!
        e2 = self.store.dispatch(
            'POST', '/api/officer/entry',
            {'plate': 'AB5502AA', 'vehicle_type': 'MOBIL', 'verified': True, 'image_source': 'manual', 'operation_key': 'bn-entry-0002'},
            token=self.petugas_e,
        )
        with self.assertRaises(RuleError) as ctx_max1:
            self.store.dispatch(
                'POST', '/api/customer/pay-later',
                {'session_id': e2['session']['id'], 'operation_key': 'bn-paylater-02'},
                customer_key=self.cust_a,
            )
        self.assertEqual(ctx_max1.exception.code, 'postpaid_active_limit')

        # 4. Advance clock past 24 hours & re-login officer for next shift -> lookup & entry AUTO-BLOCKED!
        self.now += 86401
        self.petugas_e = self.store.dispatch(
            'POST', '/api/login', {'username': 'petugas_e', 'password': 'petugas123'}
        )['token']
        lookup = self.store.dispatch(
            'GET', '/api/officer/vehicle-type?plate=AB5501AA', token=self.petugas_e, customer_key=''
        )
        self.assertTrue(lookup['blocked'])
        self.assertEqual(lookup['overdue_postpaid_amount'], 4000)

        with self.assertRaises(RuleError) as ctx_block:
            self.store.dispatch(
                'POST', '/api/officer/entry',
                {'plate': 'AB5501AA', 'vehicle_type': 'MOBIL', 'verified': True, 'image_source': 'manual', 'operation_key': 'bn-entry-0003'},
                token=self.petugas_e,
            )
        self.assertEqual(ctx_block.exception.code, 'postpaid_overdue')

        # 5. Top Up Dompet QPark Rp10.000 -> AUTO-DEBIT Rp4.000 settles bill -> net balance Rp6.000 -> entry UNBLOCKED!
        tu = self.store.dispatch(
            'POST', '/api/wallet/topup',
            {'amount': 10000, 'operation_key': 'bn-topup-autodebit'},
            customer_key=self.cust_a,
        )
        self.assertEqual(tu['auto_debited_amount'], 4000)
        self.assertEqual(tu['balance'], 6000)
        self.assertEqual(tu['postpaid_total'], 0)
        self.assertEqual(tu['postpaid_overdue_count'], 0)

        lookup_after = self.store.dispatch(
            'GET', '/api/officer/vehicle-type?plate=AB5501AA', token=self.petugas_e, customer_key=''
        )
        self.assertFalse(lookup_after['blocked'])

    def test_customer_freeflow_simulate_exit_frees_slot(self):
        self.store.dispatch(
            'POST', '/api/customer/phone', {'phone': '081234567899'}, customer_key=self.cust_a
        )
        self.store.dispatch(
            'POST', '/api/customer/vehicle-type',
            {'plate': 'AB7788FF', 'vehicle_type': 'MOBIL', 'is_ev': False},
            customer_key=self.cust_a,
        )
        e = self.store.dispatch(
            'POST', '/api/officer/entry',
            {'plate': 'AB7788FF', 'vehicle_type': 'MOBIL', 'verified': True, 'image_source': 'manual', 'operation_key': 'ff-entry-01'},
            token=self.petugas_e,
        )
        # Cannot simulate exit before paying or activating Bayar Nanti
        with self.assertRaises(RuleError) as ctx_unpaid:
            self.store.dispatch(
                'POST', '/api/customer/simulate-exit',
                {'session_id': e['session']['id'], 'operation_key': 'ff-sim-fail'},
                customer_key=self.cust_a,
            )
        self.assertEqual(ctx_unpaid.exception.code, 'not_paid')

        # Activate Bayar Nanti -> simulate free-flow exit -> COMPLETED & slot +1
        self.store.dispatch(
            'POST', '/api/customer/pay-later',
            {'session_id': e['session']['id'], 'operation_key': 'ff-pl-01'},
            customer_key=self.cust_a,
        )
        sim = self.store.dispatch(
            'POST', '/api/customer/simulate-exit',
            {'session_id': e['session']['id'], 'operation_key': 'ff-sim-ok'},
            customer_key=self.cust_a,
        )
        self.assertTrue(sim['completed'])
        self.assertEqual(sim['session']['state'], 'COMPLETED')

    def test_flag_unpaid_exit_blocks_even_unregistered_plate_and_frees_slot(self):
        # Unregistered vehicle enters and escapes unpaid (free-flow without barrier)
        e = self.store.dispatch(
            'POST', '/api/officer/entry',
            {'plate': 'B9090ESC', 'vehicle_type': 'MOBIL', 'verified': True, 'image_source': 'manual', 'operation_key': 'esc-entry-01'},
            token=self.petugas_e,
        )
        flagged = self.store.dispatch(
            'POST', '/api/officer/flag-unpaid-exit',
            {'session_id': e['session']['id'], 'operation_key': 'esc-flag-01'},
            token=self.petugas_e,
        )
        self.assertTrue(flagged['flagged'])
        self.assertEqual(flagged['blocked_plate'], 'B9090ESC')
        self.assertEqual(flagged['session']['state'], 'COMPLETED')

        # Lookup & re-entry are immediately blocked even though vehicle has no Google account
        lookup = self.store.dispatch(
            'GET', '/api/officer/vehicle-type?plate=B9090ESC', token=self.petugas_e, customer_key=''
        )
        self.assertTrue(lookup['blocked'])
        with self.assertRaises(RuleError) as ctx_blk:
            self.store.dispatch(
                'POST', '/api/officer/entry',
                {'plate': 'B9090ESC', 'vehicle_type': 'MOBIL', 'verified': True, 'image_source': 'manual', 'operation_key': 'esc-entry-02'},
                token=self.petugas_e,
            )
        self.assertEqual(ctx_blk.exception.code, 'postpaid_overdue')


if __name__ == '__main__':
    unittest.main()
