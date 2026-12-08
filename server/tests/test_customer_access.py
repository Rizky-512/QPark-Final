import concurrent.futures
import unittest
from server.tests import test_http
from server.store import uid


class CustomerAccessTest(unittest.TestCase):
    setUp = test_http.HTTPTest.setUp
    request = test_http.HTTPTest.request
    enter = test_http.HTTPTest.enter

    def test_plate_is_not_a_credential_and_history_is_scoped(self):
        session = self.enter('PRIVATE1')
        invoice = self.request('POST', '/api/invoice', {'session_id': session['id']})[1]['invoice']
        self.customer_key = 'b' * 48
        self.assertIsNone(self.request('GET', '/api/ticket?plate=PRIVATE1')[1]['session'])
        self.assertEqual(self.request('GET', '/api/history?plate=PRIVATE1')[1]['total'], 0)
        for path, body in [('/api/invoice', {'session_id': session['id']}),
                           ('/api/payment', {'invoice_id': invoice['id'], 'outcome': 'SUCCESS', 'operation_key': uid('op')})]:
            self.assertEqual(self.request('POST', path, body)[0], 403)
        # Even a real staff token does not grant customer endpoints access.
        self.assertIsNone(self.request('GET', '/api/ticket?plate=PRIVATE1', token=self.token)[1]['session'])

    def test_legacy_link_endpoints_removed_and_autotiket_scoped(self):
        # Register vehicle under customer A -> Auto-Tiket binds automatically on officer entry
        self.assertEqual(self.request('POST', '/api/customer/vehicle-type', {'plate': 'OWNED1', 'vehicle_type': 'MOBIL'})[0], 200)
        entry = self.request('POST', '/api/officer/entry', {
            'plate': 'OWNED1', 'verified': True, 'image_source': 'manual', 'operation_key': uid('op'),
        }, self.token)[1]
        self.assertTrue(entry['auto_linked'])
        # Customer B cannot claim OWNED1 or call retired link endpoints
        self.customer_key = 'b' * 48
        self.assertEqual(self.request('POST', '/api/customer/vehicle-type', {'plate': 'OWNED1', 'vehicle_type': 'MOBIL'})[0], 409)
        self.assertEqual(self.request('POST', '/api/customer/code', {'plate': 'OWNED1'})[0], 404)
        self.assertEqual(self.request('POST', '/api/officer/link', {'plate': 'OWNED1', 'code': 'ABC', 'verified': True}, self.token)[0], 404)

    def test_missing_identity_rejected(self):
        self.enter('EXPIRE1')
        self.customer_key = ''
        self.assertEqual(self.request('GET', '/api/history?plate=EXPIRE1')[0], 401)

    def test_final_slot_race_only_one_entry(self):
        self.store.dispatch('POST', '/api/admin/settings', {'car_capacity': 1, 'motor_capacity': 0, 'car_rate': 7000, 'motor_rate': 2000},
                            self.store.dispatch('POST', '/api/login', {'username': 'admin', 'password': 'admin123'})['token'])
        def enter(i):
            return self.request('POST', '/api/officer/entry', {
                'plate': 'RACE' + str(i), 'verified': True, 'image_source': 'manual',
                'operation_key': uid('op'),
            }, self.token)[0]
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            statuses = list(pool.map(enter, range(2)))
        self.assertEqual(statuses.count(200), 1)
        self.assertEqual(self.request('GET', '/api/capacity')[1]['occupied'], 1)

    def test_diagnostic_log_does_not_expose_credentials(self):
        with self.assertLogs('qpark.requests', level='INFO') as logs:
            self.request('GET', '/api/ticket?plate=SECRETPLATE')
        output = '\n'.join(logs.output)
        self.assertIn('elapsed_ms', output)
        self.assertNotIn('SECRETPLATE', output)
        self.assertNotIn(self.customer_key, output)
        self.assertNotIn(self.token, output)
