import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:qpark/data/remote_repository.dart';
import 'package:qpark/logic/remote_service.dart';
import 'package:qpark/ui/pages/qr_pay_page.dart';
import 'package:qpark/ui/widgets/location_qr_poster.dart';
import 'package:qpark/ui/widgets/receipt_button.dart';

void main() {
  test('buildLocationQrPosterPdf outputs valid printable PDF bytes', () async {
    final bytes = await buildLocationQrPosterPdf(
      locationId: 'LOC-5',
      locationName: 'QPark Ruko Kuliner Kaliurang',
      address: 'Jl. Kaliurang KM 6,5',
      motorRate: 2000,
      carRate: 4000,
    );
    expect(bytes.length, greaterThan(1000));
    expect(utf8.decode(bytes.sublist(0, 5)), '%PDF-');
  });

  test('buildParkingReceiptPdf outputs valid PDF with location & time window', () async {
    final bytes = await buildParkingReceiptPdf({
      'id': 'QP-RECEIPT-1',
      'plate': 'AB1234XY',
      'vehicle_type': 'MOTOR',
      'location_name': 'QPark Ruko Kuliner Kaliurang',
      'location_address': 'Jl. Kaliurang KM 6,5',
      'entered_at': 1800000000,
      'exited_at': 1800003900,
      'hourly_rate': 2000,
      'invoices': [
        {
          'id': 'INV-1',
          'kind': 'BASE',
          'state': 'PAID',
          'hours': 1,
          'amount': 2000,
          'payment_method': 'BAYAR_NANTI',
          'paid_at': 1800003800,
        },
      ],
    });
    expect(bytes.length, greaterThan(1000));
    expect(utf8.decode(bytes.sublist(0, 5)), '%PDF-');
  });

  testWidgets('LocationQrPosterCard renders cleanly on phone width', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            padding: EdgeInsets.all(16),
            child: LocationQrPosterCard(
              locationId: 'LOC-5',
              locationName: 'QPark Ruko Kuliner Kaliurang',
              address: 'Jl. Kaliurang KM 6,5',
              motorRate: 2000,
              carRate: 4000,
            ),
          ),
        ),
      ),
    );

    expect(find.text('QPark Ruko Kuliner Kaliurang'), findsOneWidget);
    expect(find.text('Jl. Kaliurang KM 6,5'), findsOneWidget);
    expect(find.text('QPARK-LOC:LOC-5'), findsOneWidget);
    expect(find.byKey(const Key('download-location-qr-pdf')), findsOneWidget);
  });

  testWidgets('QrPayPage supports Location QR Self Check-in & Instant Pay', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});

    var checkinCalled = false;
    var payNowFlag = false;

    final client = MockClient((req) async {
      if (req.url.path == '/api/capacity') {
        return http.Response(
          jsonEncode({
            'total': 47,
            'occupied': 0,
            'available': 47,
            'full': false,
            'categories': {
              'MOBIL': {'total': 12, 'occupied': 0, 'available': 12, 'full': false},
              'MOTOR': {'total': 35, 'occupied': 0, 'available': 35, 'full': false},
            },
            'locations': [
              {
                'id': 'LOC-5',
                'name': 'QPark Ruko Kuliner Kaliurang',
                'address': 'Jl. Kaliurang KM 6,5',
                'active': true,
                'rates': {'MOBIL': 4000, 'MOTOR': 2000},
              },
            ],
            'promos': [],
            'server_time': 1800000100,
          }),
          200,
        );
      }
      if (req.url.path == '/api/wallet') {
        return http.Response(
          jsonEncode({'balance': 10000, 'transactions': [], 'server_time': 1800000100}),
          200,
        );
      }
      if (req.url.path == '/api/ev/bookings') {
        return http.Response(
          jsonEncode({'bookings': [], 'server_time': 1800000100}),
          200,
        );
      }
      if (req.url.path == '/api/customer/vehicle-type') {
        return http.Response(
          jsonEncode({'vehicle_type': 'MOTOR', 'is_ev': false, 'server_time': 1800000100}),
          200,
        );
      }
      if (req.url.path == '/api/customer/checkin') {
        final body = jsonDecode(req.body) as Json;
        checkinCalled = true;
        payNowFlag = body['pay_now'] == true;
        return http.Response(
          jsonEncode({
            'paid_now': payNowFlag,
            'balance': 8000,
            'session': {
              'id': 'QP-1',
              'plate': 'AB1234XY',
              'vehicle_type': 'MOTOR',
              'location_id': 'LOC-5',
              'location_name': 'QPark Ruko Kuliner Kaliurang',
              'state': 'IN_AREA',
              'window_status': payNowFlag ? 'VALID' : 'NONE',
              'payment_status': payNowFlag ? 'Lunas' : 'Belum dibayar',
              'invoices': [],
            },
            'server_time': 1800000100,
          }),
          200,
        );
      }
      return http.Response(jsonEncode({'server_time': 1800000100}), 200);
    });

    final prefs = await SharedPreferences.getInstance();
    final service = RemoteService(
      RemoteRepository('http://localhost:7357', client: client),
      prefs,
    );
    service.enterCustomerDemo();
    await service.sync();
    await service.savePlate('AB 1234 XY', vehicleType: 'MOTOR');

    var activityOpened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: QrPayPage(
          service: service,
          onOpenWallet: () {},
          onOpenActivity: () => activityOpened = true,
        ),
      ),
    );
    await tester.pump();

    // Tap quick location QR chip to simulate scanning store poster QR
    final chip = find.byKey(const Key('quick-loc-LOC-5'));
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();

    expect(find.text('Check-in Parkir Resmi'), findsOneWidget);
    expect(find.byKey(const Key('checkin-pay-now')), findsOneWidget);
    expect(find.byKey(const Key('checkin-pay-later')), findsOneWidget);

    final payNowBtn = find.byKey(const Key('checkin-pay-now'));
    await tester.ensureVisible(payNowBtn);
    await tester.tap(payNowBtn);
    await tester.pumpAndSettle();

    expect(checkinCalled, isTrue);
    expect(payNowFlag, isTrue);
    expect(activityOpened, isTrue);

    service.dispose();
  });
}
