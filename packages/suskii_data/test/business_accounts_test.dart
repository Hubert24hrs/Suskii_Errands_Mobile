import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase/supabase.dart' show SupabaseClient;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

void main() {
  late MockDatabase db;
  late MockBehavior behavior;

  setUp(() {
    db = MockDatabase();
    behavior = MockBehavior(latency: Duration.zero);
  });

  Future<void> expectThrows(Future<Object?> Function() fn, String code) =>
      expectLater(
        fn,
        throwsA(isA<AppError>().having((AppError e) => e.code, 'code', code)),
      );

  const acme = BusinessRegistrationInput(
    purpose: BusinessPurpose.customer,
    legalName: 'Acme Foods Ltd',
    registrationNumber: 'RC 765-4321',
    businessType: BusinessType.limitedCompany,
    taxId: '',
    addressLine: '4 Marina Road',
    city: 'Lagos Island',
    stateRegion: 'Lagos',
    contactEmail: 'ops@acme.example',
    contactPhone: '+2348099990000',
  );

  group('my_business_accounts parsing', () {
    test('maps every column and masks nothing it is not given', () {
      final account = businessAccountFromRow(<String, dynamic>{
        'organization_id': 'b8f3c1d2-0000-4000-8000-000000000001',
        'legal_name': 'Acme Foods Ltd',
        'role': 'owner',
        'verification_status': 'in_review',
        'business_type': 'sole_proprietorship',
        'is_customer': true,
        'is_provider': false,
        'suspended': false,
        'registration_masked': '****4321',
        'tax_id_masked': null,
        'industry': 'Food',
        'address_line': '4 Marina Road',
        'city': 'Lagos Island',
        'state_region': 'Lagos',
        'contact_email': 'ops@acme.example',
        'contact_phone': '+2348099990000',
      });
      expect(account.organizationId, 'b8f3c1d2-0000-4000-8000-000000000001');
      expect(account.role, BusinessRole.owner);
      expect(account.verificationStatus, VerificationStatus.inReview);
      expect(account.businessType, BusinessType.soleProprietorship);
      expect(account.isCustomer, isTrue);
      expect(account.isProvider, isFalse);
      expect(account.registrationMasked, '****4321');
      expect(account.taxIdMasked, isNull);
      expect(account.stateRegion, 'Lagos');
      expect(account.canOrder, isTrue);
    });

    test('dispatcher role, unknown type and a suspension', () {
      final account = businessAccountFromRow(<String, dynamic>{
        'organization_id': 'x',
        'legal_name': 'Fleet Co',
        'role': 'dispatcher',
        'verification_status': 'verified',
        'business_type': null,
        'suspended': true,
      });
      expect(account.role, BusinessRole.dispatcher);
      expect(account.businessType, isNull);
      expect(account.isCustomer, isFalse);
      expect(account.canOrder, isFalse);
    });

    test('register_business params: wire enum, purpose, blanks to null', () {
      final params = registerBusinessParams(acme, 'key-1');
      expect(params['p_idempotency_key'], 'key-1');
      expect(params['p_purpose'], 'customer');
      expect(params['p_business_type'], 'limited_company');
      expect(params['p_tax_id'], isNull);
      expect(params['p_industry'], isNull);
      expect(params['p_city'], 'Lagos Island');
      for (final type in BusinessType.values) {
        expect(businessTypeFromWire(businessTypeToWire(type)), type);
      }
    });

    test('set_request_business_details params: personal sends only null', () {
      final business = requestBusinessDetailsParams(
        'req-1',
        const RequestBusinessDetails(
          organizationId: 'org-1',
          poReference: ' PO-9 ',
          costCenter: '',
          invoiceRequired: true,
        ),
        'k',
      );
      expect(business['p_organization_id'], 'org-1');
      expect(business['p_po_reference'], 'PO-9');
      expect(business['p_cost_center'], isNull);
      expect(business['p_invoice_required'], isTrue);
      final personal = requestBusinessDetailsParams(
        'req-1',
        const RequestBusinessDetails(poReference: 'x', invoiceRequired: true),
        'k',
      );
      expect(personal['p_organization_id'], isNull);
      expect(personal['p_po_reference'], isNull);
      expect(personal['p_invoice_required'], isFalse);
    });

    // A server before 20261231210000 has no default for the business: a call
    // that leaves it out finds no function there.
    test('an errand that is personal again is sent with no business, not '
        'without a word about it', () async {
      final sent = <String, Object?>{};
      final requests = SupabaseRequestRepository(
        SupabaseGateway(
          SupabaseClient(
            'https://project.supabase.co',
            'publishable',
            httpClient: MockClient((http.Request request) async {
              sent[request.url.path] = jsonDecode(request.body);
              return http.Response('null', 200, request: request);
            }),
          ),
        ),
      );
      const path = '/rest/v1/rpc/set_request_business_details';
      await requests.setRequestBusinessDetails(
        'request-1',
        const RequestBusinessDetails(),
        idempotencyKey: 'key-1',
      );
      expect(sent, <String, Object?>{
        path: <String, Object?>{
          'p_idempotency_key': 'key-1',
          'p_request_id': 'request-1',
          'p_organization_id': null,
          'p_po_reference': null,
          'p_cost_center': null,
          'p_onsite_contact_name': null,
          'p_onsite_contact_phone': null,
          'p_invoice_required': false,
        },
      });

      await requests.setRequestBusinessDetails(
        'request-1',
        const RequestBusinessDetails(
          organizationId: 'org-1',
          poReference: ' ',
          costCenter: 'Stores',
        ),
        idempotencyKey: 'key-2',
      );
      expect(sent[path], <String, Object?>{
        'p_idempotency_key': 'key-2',
        'p_request_id': 'request-1',
        'p_organization_id': 'org-1',
        'p_po_reference': null,
        'p_cost_center': 'Stores',
        'p_onsite_contact_name': null,
        'p_onsite_contact_phone': null,
        'p_invoice_required': false,
      });
    });
  });

  group('mock business accounts', () {
    test('register, list, idempotent replay, purpose upgrade', () async {
      final repo = MockOrganizationRepository(db, behavior);
      expect(await repo.getMyBusinessAccounts(), isEmpty);
      final key = newIdempotencyKey();
      final id = await repo.registerBusiness(acme, idempotencyKey: key);
      expect(await repo.registerBusiness(acme, idempotencyKey: key), id);

      final accounts = await repo.getMyBusinessAccounts();
      expect(accounts.single.organizationId, id);
      expect(accounts.single.isCustomer, isTrue);
      expect(accounts.single.isProvider, isFalse);
      expect(accounts.single.verificationStatus, VerificationStatus.pending);
      expect(accounts.single.registrationMasked, '*****4321');

      // Same number again for providing adds the purpose to the same one.
      final again = await repo.registerBusiness(
        acme.copyWith(purpose: BusinessPurpose.provider),
        idempotencyKey: newIdempotencyKey(),
      );
      expect(again, id);
      final upgraded = (await repo.getMyBusinessAccounts()).single;
      expect(upgraded.isCustomer && upgraded.isProvider, isTrue);
    });

    test('a second business, a taken number, a bad email', () async {
      final repo = MockOrganizationRepository(db, behavior);
      await repo.registerBusiness(acme, idempotencyKey: newIdempotencyKey());
      await expectThrows(
        () => repo.registerBusiness(
          acme.copyWith(registrationNumber: 'RC999999'),
          idempotencyKey: newIdempotencyKey(),
        ),
        'ERR_ALREADY_IN_ORGANIZATION',
      );
      behavior.currentUserId = 'user-chidi';
      await expectThrows(
        () => repo.registerBusiness(
          acme.copyWith(registrationNumber: 'RC1234567'),
          idempotencyKey: newIdempotencyKey(),
        ),
        'ERR_ORGANIZATION_ALREADY_REGISTERED',
      );
      await expectThrows(
        () => repo.registerBusiness(
          acme.copyWith(registrationNumber: 'RC5', contactEmail: 'nope'),
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidArgument,
      );
    });

    test('a member of another business cannot register one', () async {
      behavior.currentUserId = 'user-tayo'; // worker at SwiftErrands
      final repo = MockOrganizationRepository(db, behavior);
      expect(await repo.getMyBusinessAccounts(), isEmpty);
      await expectThrows(
        () => repo.registerBusiness(acme, idempotencyKey: newIdempotencyKey()),
        'ERR_ALREADY_IN_ORGANIZATION',
      );
    });

    test('request business details: draft only, role, suspension', () async {
      final orgs = MockOrganizationRepository(db, behavior);
      final requests = MockRequestRepository(db, behavior);
      final orgId = await orgs.registerBusiness(
        acme,
        idempotencyKey: newIdempotencyKey(),
      );
      final draft = await requests.createRequest(
        CreateRequestInput(
          categoryId: db.categories.first.id,
          description: 'Office lunch for twelve',
          pickup: const PlaceRef(
            label: 'Marina',
            point: GeoPoint(latitude: 6.45, longitude: 3.39),
          ),
        ),
        idempotencyKey: newIdempotencyKey(),
      );
      final details = RequestBusinessDetails(
        organizationId: orgId,
        poReference: 'PO-1',
        invoiceRequired: true,
      );
      await requests.setRequestBusinessDetails(
        draft.id,
        details,
        idempotencyKey: newIdempotencyKey(),
      );
      expect(db.requestBusinessDetails[draft.id], details);

      // Personal again.
      await requests.setRequestBusinessDetails(
        draft.id,
        const RequestBusinessDetails(),
        idempotencyKey: newIdempotencyKey(),
      );
      expect(db.requestBusinessDetails[draft.id], isNull);

      db.suspendedOrganizations.add(orgId);
      expect((await orgs.getMyBusinessAccounts()).single.canOrder, isFalse);
      await expectThrows(
        () => requests.setRequestBusinessDetails(
          draft.id,
          details,
          idempotencyKey: newIdempotencyKey(),
        ),
        'ERR_ORGANIZATION_SUSPENDED',
      );
      db.suspendedOrganizations.remove(orgId);

      await expectThrows(
        () => requests.setRequestBusinessDetails(
          draft.id,
          const RequestBusinessDetails(organizationId: 'org-swift'),
          idempotencyKey: newIdempotencyKey(),
        ),
        'ERR_ORG_ROLE_REQUIRED',
      );

      await requests.publishRequest(
        draft.id,
        idempotencyKey: newIdempotencyKey(),
      );
      await expectThrows(
        () => requests.setRequestBusinessDetails(
          draft.id,
          details,
          idempotencyKey: newIdempotencyKey(),
        ),
        'ERR_ILLEGAL_TRANSITION',
      );
    });
  });
}
