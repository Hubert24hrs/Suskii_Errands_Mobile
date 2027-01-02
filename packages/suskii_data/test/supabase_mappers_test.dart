import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// M9.1: wire-row → domain mappings for the catalog/bootstrap slice. Pure
/// functions over the exact payload shapes in contracts v1 (get_bootstrap's
/// jsonb envelope comes from 20260916120700_auth_hooks_and_bootstrap.sql).
void main() {
  group('serviceCategoryFromRow', () {
    test('maps the row; id stays the KEY and proof zeros drop out', () {
      final category = serviceCategoryFromRow(<String, dynamic>{
        'id': '3f2a91c4-0000-4000-8000-000000000001',
        'key': 'document_delivery',
        'name_key': 'catDocumentDelivery',
        'icon_key': 'document',
        'allows_custom': false,
        'offer_ttl_seconds': 600,
        'max_counter_rounds': 5,
        'proof_requirements': <String, dynamic>{'photo': 1, 'receipt': 0},
      });
      expect(category.id, 'document_delivery');
      expect(category.labelKey, 'catDocumentDelivery');
      expect(category.proofRequirements, <String, int>{'photo': 1});
      expect(category.offerTtlSeconds, 600);
    });
  });

  group('priceBandFromRow', () {
    test('numeric minor units arrive as strings; basis maps', () {
      final band = priceBandFromRow(<String, dynamic>{
        'p25_minor': '150000',
        'p50_minor': '300000',
        'p75_minor': '500000',
        'currency': 'NGN',
        'sample_size': 214,
        'basis': 'history',
      });
      expect(band.p50, const Money(300000, 'NGN'));
      expect(band.sampleSize, 214);
      expect(band.basis, PriceBandBasis.history);
      expect(band.confidence, PriceBandConfidence.high);
    });

    test('rules basis + tiny sample reads as low confidence', () {
      final band = priceBandFromRow(<String, dynamic>{
        'p25_minor': 100000,
        'p50_minor': 200000,
        'p75_minor': 350000,
        'currency': 'UGX',
        'sample_size': 4,
        'basis': 'rules',
      });
      expect(band.basis, PriceBandBasis.rules);
      expect(band.confidence, PriceBandConfidence.low);
      expect(band.p75.currencyCode, 'UGX');
    });
  });

  group('countryPackFromBootstrap', () {
    test('maps the get_bootstrap country_pack envelope', () {
      final pack = countryPackFromBootstrap(
        <String, dynamic>{
          'code': 'NG',
          'status': 'live',
          'currency': <String, dynamic>{'code': 'NGN', 'exponent': 2},
          'calling_code': '234',
          'default_language': 'en',
          'supported_languages': <dynamic>['en', 'pcm'],
          'client': <String, dynamic>{
            'accepted_id_types': <dynamic>['nin'],
            'emergency_numbers': <dynamic>[
              <String, dynamic>{'label_key': 'sosPolice', 'number': '199'},
            ],
          },
        },
        launchCities: const <String>['Lagos', 'Abuja'],
      );
      expect(pack.countryCode, 'NG');
      expect(pack.status, CountryStatus.live);
      expect(pack.currencyCode, 'NGN');
      expect(pack.supportedLanguages, <String>['en', 'pcm']);
      expect(pack.launchCities, <String>['Lagos', 'Abuja']);
      expect(pack.emergencyNumbers.single.number, '199');
      expect(pack.acceptedIdTypes, <String>['nin']);
    });

    test('ID kinds come from the pack, in its order (2026-12-20)', () {
      final rwanda = countryPackFromBootstrap(<String, dynamic>{
        'code': 'RW',
        'status': 'beta',
        'currency': <String, dynamic>{'code': 'RWF', 'exponent': 0},
        'client': <String, dynamic>{
          'accepted_id_types': <dynamic>['national_id', 'passport'],
        },
      });
      expect(rwanda.acceptedIdTypes, <String>['national_id', 'passport']);
      // Exactly the pack's kinds: none of Nigeria's are offered in Rwanda.
      expect(rwanda.offeredIdTypes, <String>['national_id', 'passport']);
    });

    CountryPack packSaying(Object? details, {List<dynamic>? kinds}) =>
        countryPackFromBootstrap(<String, dynamic>{
          'code': 'NG',
          'status': 'live',
          'currency': <String, dynamic>{'code': 'NGN', 'exponent': 2},
          'client': <String, dynamic>{
            'accepted_id_types': kinds ?? <dynamic>['nin', 'passport'],
            'id_type_details': details,
          },
        });

    test('what the server says about a kind of ID is read', () {
      final pack = packSaying(
        <String, dynamic>{
          'nin': <String, dynamic>{
            'photo_hint': 'Take a photo of the page with your number.',
          },
          'alien_id': <String, dynamic>{
            'label': 'Alien ID card',
            'number_label': 'Alien number',
            'keyboard': 'digits',
            'photo': 'none',
          },
        },
        kinds: <dynamic>['nin', 'alien_id', 'forest_id'],
      );
      expect(
        pack.idTypeDetails['nin'],
        const IdTypeDetails(
          photoHint: 'Take a photo of the page with your number.',
        ),
      );
      expect(pack.idTypeDetails['alien_id']?.keyboard, IdKeyboard.digits);
      // A kind that nobody has words for is not offered.
      expect(pack.offeredIdTypes, <String>['nin', 'alien_id']);
      expect(pack.idTypeNeedsPhoto('nin'), isTrue);
      expect(pack.idTypeNeedsPhoto('alien_id'), isFalse);
    });

    test('the app starts on whatever stands there', () {
      for (final broken in <Object?>[
        null,
        'nin',
        7,
        true,
        <dynamic>[],
        <dynamic>['nin', <String, dynamic>{}],
        <String, dynamic>{},
        <String, dynamic>{'nin': null},
        <String, dynamic>{'nin': 'NIN'},
        <String, dynamic>{
          'nin': <dynamic>[1, 2],
        },
        <dynamic, dynamic>{
          1: <String, dynamic>{'label': 'One'},
        },
        <String, dynamic>{
          'nin': <String, dynamic>{
            'label': 7,
            'number_label': <dynamic>[],
            'number_hint': '   ',
            'keyboard': 'morse',
            'photo': false,
            'photo_hint': <String, dynamic>{'en': 'x'},
            'colour': 'blue',
          },
        },
      ]) {
        final pack = packSaying(broken);
        expect(pack.offeredIdTypes, <String>['nin', 'passport']);
        expect(pack.idTypeNeedsPhoto('nin'), isTrue, reason: '$broken');
        // Nothing readable was said, so the app's own words stay.
        expect(
          pack.idTypeDetails['nin'] ?? const IdTypeDetails(),
          const IdTypeDetails(),
          reason: '$broken',
        );
      }
    });

    test('a pack without ID kinds offers the fallback list', () {
      final old = countryPackFromBootstrap(<String, dynamic>{
        'code': 'NG',
        'status': 'live',
        'currency': <String, dynamic>{'code': 'NGN', 'exponent': 2},
        'client': <String, dynamic>{},
      });
      expect(old.acceptedIdTypes, isEmpty);
      expect(old.offeredIdTypes, fallbackIdTypes);
      expect(old.offeredIdTypes, <String>[
        'nin',
        'passport',
        'drivers_licence',
      ]);

      // A malformed list is read as no list, never as a crash; blanks and
      // anything but text drop out of a list that is there.
      final malformed = countryPackFromBootstrap(<String, dynamic>{
        'code': 'KE',
        'status': 'beta',
        'currency': <String, dynamic>{'code': 'KES', 'exponent': 2},
        'client': <String, dynamic>{'accepted_id_types': 'national_id'},
      });
      expect(malformed.offeredIdTypes, fallbackIdTypes);
      final untidy = countryPackFromBootstrap(<String, dynamic>{
        'code': 'KE',
        'status': 'beta',
        'currency': <String, dynamic>{'code': 'KES', 'exponent': 2},
        'client': <String, dynamic>{
          'accepted_id_types': <dynamic>[' national_id ', '', 7, 'passport'],
        },
      });
      expect(untidy.offeredIdTypes, <String>['national_id', 'passport']);
    });

    test('a client subset without extras falls back to spec defaults', () {
      final pack = countryPackFromBootstrap(<String, dynamic>{
        'code': 'KE',
        'status': 'beta',
        'currency': <String, dynamic>{'code': 'KES', 'exponent': 2},
      });
      expect(pack.status, CountryStatus.beta);
      expect(pack.emergencyNumbers, isEmpty);
      expect(pack.offerTtlSeconds, 600);
      expect(pack.maxNegotiationRounds, 5);
      // A pack that names no methods offers card alone, never mobile money.
      expect(pack.offeredPaymentMethods, <PaymentMethod>[PaymentMethod.card]);
    });

    test('payment methods come from the pack, in its order (2026-12-08)', () {
      final nigeria = countryPackFromBootstrap(<String, dynamic>{
        'code': 'NG',
        'status': 'live',
        'currency': <String, dynamic>{'code': 'NGN', 'exponent': 2},
        'client': <String, dynamic>{
          'payment_methods': <dynamic>['card', 'bank_transfer', 'ussd'],
        },
      });
      expect(nigeria.offeredPaymentMethods, <PaymentMethod>[
        PaymentMethod.card,
        PaymentMethod.bankTransfer,
        PaymentMethod.ussd,
      ]);
      expect(
        nigeria.offeredPaymentMethods,
        isNot(contains(PaymentMethod.mobileMoney)),
      );

      final rwanda = countryPackFromBootstrap(<String, dynamic>{
        'code': 'RW',
        'status': 'beta',
        'currency': <String, dynamic>{'code': 'RWF', 'exponent': 0},
        'client': <String, dynamic>{
          // A method this app does not know is dropped, never shown as card.
          'payment_methods': <dynamic>['mobile_money', 'card', 'paypal'],
          'mobile_money_networks': <dynamic>['MTN MoMo', 'Airtel Money'],
        },
      });
      expect(rwanda.offeredPaymentMethods, <PaymentMethod>[
        PaymentMethod.mobileMoney,
        PaymentMethod.card,
      ]);
      expect(rwanda.mobileMoneyNetworks, <String>['MTN MoMo', 'Airtel Money']);
    });

    test('sign-in methods come from the pack; none named offers every way', () {
      final nigeria = countryPackFromBootstrap(<String, dynamic>{
        'code': 'NG',
        'status': 'live',
        'currency': <String, dynamic>{'code': 'NGN', 'exponent': 2},
        'client': <String, dynamic>{
          'sign_in_methods': <dynamic>['email', 'google'],
        },
      });
      expect(nigeria.offersSignIn('email'), isTrue);
      expect(nigeria.offersSignIn('google'), isTrue);
      expect(nigeria.offersSignIn('phone'), isFalse);

      final kenya = countryPackFromBootstrap(<String, dynamic>{
        'code': 'KE',
        'status': 'beta',
        'currency': <String, dynamic>{'code': 'KES', 'exponent': 2},
      });
      expect(kenya.offersSignIn('phone'), isTrue);
    });
  });

  group('paymentQuoteFromRow', () {
    test('every line the customer is shown, in minor units (ADR-0040)', () {
      final quote = paymentQuoteFromRow(<String, dynamic>{
        'price_minor': 10000000,
        'discount_minor': 0,
        'service_charge_bps': 500,
        'service_charge_minor': '500000',
        'float_minor': 0,
        'float_surcharge_minor': 0,
        'total_minor': 10500000,
        'currency': 'NGN',
      });
      expect(quote.price, const Money(10000000, 'NGN'));
      expect(quote.serviceChargeBps, 500);
      expect(quote.serviceCharge, const Money(500000, 'NGN'));
      expect(quote.total, const Money(10500000, 'NGN'));
    });
  });

  group('appNotificationFromRow', () {
    test('wire keys map through; read comes from read_at', () {
      final notification = appNotificationFromRow(<String, dynamic>{
        'id': 9223372036854775807, // bigint beyond 2^53
        'kind': 'job_status',
        'title_key': 'notifJobStatusTitle',
        'body_key': 'notifJobStatusBody',
        'params': <String, dynamic>{'status': 'en_route'},
        'deep_link': '/customer/requests/abc',
        'read_at': null,
        'created_at': '2026-09-23T10:00:00.000Z',
      });
      expect(notification.id, '9223372036854775807');
      expect(notification.title, 'notifJobStatusTitle');
      expect(notification.read, isFalse);
      expect(notification.deeplink, '/customer/requests/abc');
    });
  });

  group('appUserFromProfileRow', () {
    test('bootstrap-shaped map (id, no created_at) still maps', () {
      final user = appUserFromProfileRow(<String, dynamic>{
        'id': '3f2a91c4-0000-4000-8000-0000000000aa',
        'display_name': 'Ada',
        'country_code': 'NG',
        'language': 'pcm',
        'active_mode': 'provider',
        'customer_verification': 'verified',
        'provider_verification': 'in_review',
        'trust_level': 'new',
      });
      expect(user.id, '3f2a91c4-0000-4000-8000-0000000000aa');
      expect(user.activeMode, UserMode.provider);
      expect(user.customerVerification, VerificationStatus.verified);
      expect(user.providerVerification, VerificationStatus.inReview);
      expect(user.trustLevel, TrustLevel.new_);
    });
  });

  requestMapperTests();
  offerRankingMapperTests();
  paymentProgressMapperTests();
  walletDisputeMapperTests();
  providerFeedMapperTests();
  chatMapperTests();
  geoPointMapperTests();
}

// ---------------------------------------------------------------------------
// M9.2: requests/offers rows (contracts v1: requests, jobs, offers,
// request_media, get_provider_card).
// ---------------------------------------------------------------------------

Map<String, dynamic> _requestRow() => <String, dynamic>{
  'id': 'req-uuid-1',
  'customer_id': 'cust-uuid-1',
  'is_custom_category': false,
  'custom_category_label': null,
  'description': 'Pick up my order',
  'urgency': 'urgent',
  'status': 'paid_held',
  'pickup_point': <String, dynamic>{
    'type': 'Point',
    'coordinates': <dynamic>[3.4219, 6.4281],
  },
  'pickup_label': 'Chicken Republic, Admiralty Way',
  'pickup_landmark_note': 'Blue gate',
  'destination_point': null,
  'destination_label': null,
  'destination_landmark_note': null,
  'scheduled_at': null,
  // numeric minor units arrive as strings (bigint/numeric columns).
  'preferred_price_minor': '300000',
  'item_float_minor': null,
  'declared_value_minor': null,
  'currency': 'NGN',
  'expires_at': '2026-09-23T14:00:00.000Z',
  'created_at': '2026-09-23T10:00:00.000Z',
  'service_categories': <String, dynamic>{'key': 'food_pickup'},
  'jobs': null,
};

Map<String, dynamic> _jobRow() => <String, dynamic>{
  'provider_id': 'prov-uuid-1',
  'agreed_amount_minor': '320000',
  'currency': 'NGN',
  'commission_rate_bps': 1250,
  'commission_minor': '40000',
  'net_minor': '280000',
  'estimated_gateway_fee_minor': '4800',
  'actual_gateway_fee_minor': null,
  'tip_minor': null,
};

void requestMapperTests() {
  group('jobRequestFromRow', () {
    test('maps a row with category embed and GeoJSON pickup point', () {
      final request = jobRequestFromRow(
        _requestRow(),
        mediaPaths: const <String>['req-uuid-1/photo.jpg'],
      );
      expect(request.id, 'req-uuid-1');
      expect(request.categoryId, 'food_pickup');
      expect(request.urgency, Urgency.urgent);
      expect(request.status, JobStatus.paidHeld);
      expect(request.pickup.label, 'Chicken Republic, Admiralty Way');
      expect(
        request.pickup.point,
        const GeoPoint(latitude: 6.4281, longitude: 3.4219),
      );
      expect(request.pickup.landmarkNote, 'Blue gate');
      expect(request.destination, isNull);
      expect(request.preferredPrice, const Money(300000, 'NGN'));
      expect(request.mediaPaths, <String>['req-uuid-1/photo.jpg']);
      expect(request.agreedPrice, isNull);
      expect(request.agreedBreakdown, isNull);
      expect(request.providerId, isNull);
      expect(request.expiresAt, DateTime.utc(2026, 9, 23, 14));
    });

    test('agreed money + breakdown come from the embedded jobs row', () {
      final row = _requestRow()..['jobs'] = _jobRow();
      final request = jobRequestFromRow(row);
      expect(request.agreedPrice, const Money(320000, 'NGN'));
      expect(request.providerId, 'prov-uuid-1');
      final breakdown = request.agreedBreakdown!;
      expect(breakdown.gross, const Money(320000, 'NGN'));
      expect(breakdown.platformCommission, const Money(40000, 'NGN'));
      expect(breakdown.net, const Money(280000, 'NGN'));
      expect(breakdown.providerPayout, const Money(280000, 'NGN'));
      expect(breakdown.commissionRateBps, 1250);
      expect(breakdown.estimatedGatewayFee, const Money(4800, 'NGN'));
      expect(breakdown.actualGatewayFee, isNull);
      expect(breakdown.tip, isNull);
    });

    test('jobs embed as single-element array (PostgREST variant) maps too', () {
      final row = _requestRow()..['jobs'] = <dynamic>[_jobRow()];
      expect(jobRequestFromRow(row).agreedPrice, const Money(320000, 'NGN'));
    });

    test('money null until the payment phase → no breakdown', () {
      final row = _requestRow()
        ..['jobs'] = (_jobRow()
          ..['commission_minor'] = null
          ..['net_minor'] = null);
      final request = jobRequestFromRow(row);
      // The job exists (agreed), but the commission is not computed yet.
      expect(request.agreedPrice, const Money(320000, 'NGN'));
      expect(request.agreedBreakdown, isNull);
    });

    test('custom category rows carry the key custom regardless of embed', () {
      final row = _requestRow()
        ..['is_custom_category'] = true
        ..['custom_category_label'] = 'Queue for me'
        ..['service_categories'] = null;
      final request = jobRequestFromRow(row);
      expect(request.isCustomCategory, isTrue);
      expect(request.categoryId, 'custom');
    });

    test('unknown status/urgency degrade to safe defaults', () {
      final row = _requestRow()
        ..['status'] = 'some_future_status'
        ..['urgency'] = 'some_future_urgency';
      final request = jobRequestFromRow(row);
      expect(request.status, JobStatus.cancelled);
      expect(request.status.isTerminal, isTrue);
      expect(request.urgency, Urgency.standard);
    });

    // Direct payment is gone (2026-12-15). Its four jobs columns stay only
    // until the builds that still select them are retired, and are then
    // dropped (ADR-0040 §4): a read naming one would fail every request list.
    test('the request read never selects the retired direct columns', () {
      for (final column in <String>[
        'direct_payment',
        'goods_spent_minor',
        'goods_receipt_path',
        'goods_recorded_at',
      ]) {
        expect(requestRowColumns, isNot(contains(column)), reason: column);
      }
    });
  });

  group('offerFromRow', () {
    Map<String, dynamic> offerRow() => <String, dynamic>{
      'id': 'offer-uuid-1',
      'request_id': 'req-uuid-1',
      'provider_id': 'prov-uuid-1',
      'amount_minor': '350000',
      'currency': 'NGN',
      'message': 'Can do it now',
      'status': 'pending',
      'round': 2,
      'expires_at': '2026-09-23T10:10:00.000Z',
      'created_at': '2026-09-23T10:00:00.000Z',
    };

    test('maps the row with the provider card display fields', () {
      final offer = offerFromRow(
        offerRow(),
        card: <String, dynamic>{
          'display_name': 'Musa K.',
          'trust_level': 'trusted',
          'rating_avg_milli': 4250,
          'rating_count': 7,
          'jobs_completed': 12,
        },
      );
      expect(offer.providerJobsCompleted, 12);
      expect(offer.providerRatingCount, 7);
      expect(offer.id, 'offer-uuid-1');
      expect(offer.requestId, 'req-uuid-1');
      expect(offer.providerName, 'Musa K.');
      expect(offer.providerRating, 4.25);
      expect(offer.providerTrustLevel, TrustLevel.trusted);
      expect(offer.amount, const Money(350000, 'NGN'));
      expect(offer.status, OfferStatus.pending);
      expect(offer.round, 2);
      expect(offer.expiresAt, DateTime.utc(2026, 9, 23, 10, 10));
    });

    test('no card → blank name, zero rating, new trust level', () {
      final offer = offerFromRow(offerRow());
      expect(offer.providerName, '');
      expect(offer.providerRating, 0);
      expect(offer.providerTrustLevel, TrustLevel.new_);
      // Unknown, which is not the same as none.
      expect(offer.providerJobsCompleted, isNull);
      expect(offer.providerRatingCount, isNull);
    });

    test('only a card that says so makes a provider verified', () {
      Offer said(Object? verified) => offerFromRow(
        offerRow(),
        card: <String, dynamic>{'display_name': 'Musa', 'verified': verified},
      );
      expect(said(true).providerVerified, isTrue);
      expect(said(false).providerVerified, isFalse);
      expect(said(null).providerVerified, isFalse);
      expect(
        offerFromRow(
          offerRow(),
          card: <String, dynamic>{
            'display_name': 'Musa',
            // Another word, which the staff set by hand.
            'trust_level': 'verified',
          },
        ).providerVerified,
        isFalse,
      );
      expect(offerFromRow(offerRow()).providerVerified, isFalse);
    });

    test('author_side says whose turn it is', () {
      final customerCounter = offerFromRow(
        offerRow()..['author_side'] = 'customer',
      );
      expect(customerCounter.authorSide, UserMode.customer);
      expect(customerCounter.awaitsAnswerFrom(UserMode.provider), isTrue);
      expect(customerCounter.awaitsAnswerFrom(UserMode.customer), isFalse);

      final providerOffer = offerFromRow(
        offerRow()
          ..['author_side'] = 'provider'
          ..['round'] = 3,
      );
      expect(providerOffer.authorSide, UserMode.provider);
      expect(providerOffer.isOwnPendingFor(UserMode.provider), isTrue);
    });

    test('without author_side the side follows the round parity', () {
      expect(offerFromRow(offerRow()).authorSide, UserMode.customer); // 2
      expect(
        offerFromRow(offerRow()..['round'] = 1).authorSide,
        UserMode.provider,
      );
    });

    test('unknown offer status degrades to expired (terminal)', () {
      final offer = offerFromRow(offerRow()..['status'] = 'some_future_status');
      expect(offer.status, OfferStatus.expired);
    });
  });
}

// ---------------------------------------------------------------------------
// M9.10: rank_offers rows (contracts v1: score numeric-as-string, milli
// rating, bps completion rate, factors jsonb).
// ---------------------------------------------------------------------------

void offerRankingMapperTests() {
  group('rankedOfferFromRow', () {
    Map<String, dynamic> rankRow() => <String, dynamic>{
      'offer_id': 'offer-uuid-1',
      'provider_id': 'prov-uuid-1',
      'display_name': 'Musa K.',
      'amount_minor': '350000',
      'currency': 'NGN',
      'score': '0.732051',
      'rating_avg_milli': 4730,
      'rating_count': 212,
      'completion_rate_bps': 9500,
      'factors': <String, dynamic>{
        'cheapest': true,
        'new_provider': false,
        'offers_compared': 3,
      },
    };

    test('maps the row; score is numeric-as-string, rating is milli, '
        'completion is bps', () {
      final ranked = rankedOfferFromRow(rankRow());
      expect(ranked.offerId, 'offer-uuid-1');
      expect(ranked.providerId, 'prov-uuid-1');
      expect(ranked.displayName, 'Musa K.');
      expect(ranked.amount, const Money(350000, 'NGN'));
      expect(ranked.score, 0.732051);
      expect(ranked.ratingAvg, 4.73);
      expect(ranked.ratingCount, 212);
      expect(ranked.completionRate, 0.95);
      expect(ranked.factors.cheapest, isTrue);
      expect(ranked.factors.newProvider, isFalse);
      expect(ranked.factors.offersCompared, 3);
    });

    test('minor units also map when they arrive as an int', () {
      final ranked = rankedOfferFromRow(rankRow()..['amount_minor'] = 350000);
      expect(ranked.amount, const Money(350000, 'NGN'));
    });

    test('score maps when it arrives as a num', () {
      final ranked = rankedOfferFromRow(rankRow()..['score'] = 0.5);
      expect(ranked.score, 0.5);
    });

    test('missing factors object degrades to neutral defaults', () {
      final ranked = rankedOfferFromRow(rankRow()..['factors'] = null);
      expect(ranked.factors.cheapest, isFalse);
      expect(ranked.factors.newProvider, isFalse);
      expect(ranked.factors.offersCompared, 1);
    });

    test(
      'wrongly-shaped factors degrade too, and unknown keys are ignored',
      () {
        final ranked = rankedOfferFromRow(
          rankRow()..['factors'] = 'not-an-object',
        );
        expect(ranked.factors.cheapest, isFalse);
        expect(ranked.factors.offersCompared, 1);
        final withExtra = rankedOfferFromRow(
          rankRow()
            ..['factors'] = <String, dynamic>{
              'cheapest': true,
              'some_future_factor': 'x',
            },
        );
        expect(withExtra.factors.cheapest, isTrue);
        expect(withExtra.factors.newProvider, isFalse);
        expect(withExtra.factors.offersCompared, 1);
      },
    );

    test('missing rating/completion columns degrade to zero, not a throw', () {
      final ranked = rankedOfferFromRow(
        rankRow()
          ..['rating_avg_milli'] = null
          ..['rating_count'] = null
          ..['completion_rate_bps'] = null,
      );
      expect(ranked.ratingAvg, 0);
      expect(ranked.ratingCount, 0);
      expect(ranked.completionRate, 0);
    });
  });
}

// ---------------------------------------------------------------------------
// M9.3: payments, proofs, ratings, SOS, PIN verification.
// ---------------------------------------------------------------------------

void paymentProgressMapperTests() {
  group('paymentFromRow', () {
    test('maps the row; method null on the wire defaults to card', () {
      final payment = paymentFromRow(<String, dynamic>{
        'id': 'pay-uuid-1',
        'request_id': 'req-uuid-1',
        'amount_minor': '320000',
        'currency': 'NGN',
        'method': null,
        'status': 'held',
        'gateway_reference': 'FLW-123',
        'confirmed_at': '2026-09-23T10:05:00.000Z',
        'expires_at': '2026-09-23T10:15:00.000Z',
        'failed_reason_key': null,
        'created_at': '2026-09-23T10:00:00.000Z',
      });
      expect(payment.amount, const Money(320000, 'NGN'));
      expect(payment.method, PaymentMethod.card);
      expect(payment.status, PaymentStatus.held);
      expect(payment.paidAt, DateTime.utc(2026, 9, 23, 10, 5));
      expect(payment.failureReasonKey, isNull);
      // A row read without the snapshot columns has no lines to show.
      expect(payment.charge, isNull);
    });

    test('the snapshot gives back the lines the customer was charged', () {
      final payment = paymentFromRow(<String, dynamic>{
        'id': 'pay-uuid-3',
        'request_id': 'req-uuid-3',
        'amount_minor': 475000,
        'currency': 'NGN',
        'method': 'ussd',
        'status': 'pending',
        'created_at': '2026-12-08T10:00:00.000Z',
        'job_amount_minor': 450000,
        'discount_minor': 50000,
        'float_minor': 0,
        'float_surcharge_minor': 0,
        'service_charge_bps': 500,
        'service_charge_minor': 25000,
      });
      final charge = payment.charge!;
      expect(payment.method, PaymentMethod.ussd);
      expect(charge.price, const Money(500000, 'NGN'));
      expect(charge.discount, const Money(50000, 'NGN'));
      expect(charge.serviceCharge, const Money(25000, 'NGN'));
      expect(charge.total, const Money(475000, 'NGN'));
    });

    test('failed payments carry the localizable reason key', () {
      final payment = paymentFromRow(<String, dynamic>{
        'id': 'pay-uuid-2',
        'request_id': 'req-uuid-1',
        'amount_minor': 320000,
        'currency': 'NGN',
        'method': 'bank_transfer',
        'status': 'failed',
        'failed_reason_key': 'paymentDeclined',
        'created_at': '2026-09-23T10:00:00.000Z',
      });
      expect(payment.method, PaymentMethod.bankTransfer);
      expect(payment.status, PaymentStatus.failed);
      expect(payment.failureReasonKey, 'paymentDeclined');
      expect(payment.paidAt, isNull);
    });
  });

  group('proofFromRow', () {
    test('device_point GeoJSON maps to lat/lng doubles', () {
      final proof = proofFromRow(<String, dynamic>{
        'id': 'proof-uuid-1',
        'request_id': 'req-uuid-1',
        'uploaded_by': 'prov-uuid-1',
        'kind': 'receipt',
        'storage_path': 'req-uuid-1/receipt.jpg',
        'device_point': <String, dynamic>{
          'type': 'Point',
          'coordinates': <dynamic>[3.4219, 6.4281],
        },
        'device_captured_at': '2026-09-23T09:58:00.000Z',
        'server_received_at': '2026-09-23T10:00:00.000Z',
      });
      expect(proof.kind, ProofKind.receipt);
      expect(proof.providerId, 'prov-uuid-1');
      expect(proof.lat, 6.4281);
      expect(proof.lng, 3.4219);
      expect(proof.capturedAt, DateTime.utc(2026, 9, 23, 9, 58));
      expect(proof.createdAt, DateTime.utc(2026, 9, 23, 10));
    });

    test('missing device data maps to nulls', () {
      final proof = proofFromRow(<String, dynamic>{
        'id': 'proof-uuid-2',
        'request_id': 'req-uuid-1',
        'uploaded_by': 'prov-uuid-1',
        'kind': 'photo',
        'storage_path': 'req-uuid-1/photo.jpg',
        'device_point': null,
        'device_captured_at': null,
        'server_received_at': '2026-09-23T10:00:00.000Z',
      });
      expect(proof.lat, isNull);
      expect(proof.lng, isNull);
      expect(proof.capturedAt, isNull);
    });
  });

  group('ratingFromRow', () {
    test('tags map through as localization keys', () {
      final rating = ratingFromRow(<String, dynamic>{
        'id': 'rating-uuid-1',
        'request_id': 'req-uuid-1',
        'rater_id': 'cust-uuid-1',
        'ratee_id': 'prov-uuid-1',
        'stars': 5,
        'tags': <dynamic>['ratingTagPunctual', 'ratingTagProfessional'],
        'comment': 'Great',
        'created_at': '2026-09-23T12:00:00.000Z',
      });
      expect(rating.stars, 5);
      expect(rating.tagKeys, <String>[
        'ratingTagPunctual',
        'ratingTagProfessional',
      ]);
    });
  });

  group('sosAlertFromRow', () {
    test('the three in-flight wire statuses all read as active', () {
      for (final wire in <String>['open', 'acknowledged', 'dispatched']) {
        final alert = sosAlertFromRow(<String, dynamic>{
          'id': 'sos-uuid-1',
          'request_id': 'req-uuid-1',
          'raised_by': 'cust-uuid-1',
          'status': wire,
          'point': null,
          'trusted_contacts_notified': 2,
          'created_at': '2026-09-23T11:00:00.000Z',
        });
        expect(alert.status, SosStatus.active, reason: wire);
        expect(alert.trustedContactsNotified, 2);
      }
    });

    test('resolved and false_alarm read as resolved; jobless alerts get an empty job id', () {
      for (final wire in <String>['resolved', 'false_alarm']) {
        final alert = sosAlertFromRow(<String, dynamic>{
          'id': 'sos-uuid-2',
          'request_id': null,
          'raised_by': 'cust-uuid-1',
          'status': wire,
          'point': null,
          'trusted_contacts_notified': 0,
          'created_at': '2026-09-23T11:00:00.000Z',
        });
        expect(alert.status, SosStatus.resolved, reason: wire);
        expect(alert.jobId, '');
      }
    });
  });

  group('pinVerificationFromWire', () {
    test('wrong PIN is a result, not an error', () {
      final result = pinVerificationFromWire(<String, dynamic>{
        'verified': false,
        'status': 'arrived',
        'attempts_remaining': 4,
      });
      expect(result.verified, isFalse);
      expect(result.status, JobStatus.arrived);
      expect(result.attemptsRemaining, 4);
    });

    test('a verified pickup PIN reports the in_progress transition', () {
      final result = pinVerificationFromWire(<String, dynamic>{
        'verified': true,
        'status': 'in_progress',
        'attempts_remaining': 5,
      });
      expect(result.verified, isTrue);
      expect(result.status, JobStatus.inProgress);
    });
  });
}

// ---------------------------------------------------------------------------
// M9.4: disputes, withdrawals, referral totals.
// ---------------------------------------------------------------------------

void walletDisputeMapperTests() {
  group('disputeFromRow', () {
    Map<String, dynamic> disputeRow() => <String, dynamic>{
      'id': 'disp-uuid-1',
      'request_id': 'req-uuid-1',
      'opened_by': 'cust-uuid-1',
      'reason_code': 'disputeReasonItemNotDelivered',
      'description': 'Package never arrived',
      'status': 'under_review',
      'sla_due_at': '2026-09-25T10:00:00.000Z',
      'resolution_key': null,
      'refund_minor': null,
      'created_at': '2026-09-23T12:00:00.000Z',
      'requests': <String, dynamic>{'currency': 'NGN'},
    };

    test('maps the row; refund money uses the embedded request currency', () {
      final dispute = disputeFromRow(
        disputeRow()
          ..['refund_minor'] = '160000'
          ..['status'] = 'resolved'
          ..['resolution_key'] = 'disputeResolvedPartialRefund',
        evidencePaths: const <String>['disp-uuid-1/photo.jpg'],
      );
      expect(dispute.id, 'disp-uuid-1');
      expect(dispute.jobId, 'req-uuid-1');
      expect(dispute.reasonKey, 'disputeReasonItemNotDelivered');
      expect(dispute.status, DisputeStatus.resolved);
      expect(dispute.resolutionNoteKey, 'disputeResolvedPartialRefund');
      expect(dispute.refundAmount, const Money(160000, 'NGN'));
      expect(dispute.evidencePaths, <String>['disp-uuid-1/photo.jpg']);
      expect(dispute.slaDeadline, DateTime.utc(2026, 9, 25, 10));
    });

    test(
      'reason and resolution codes come back as the keys the app labels',
      () {
        final dispute = disputeFromRow(
          disputeRow()
            ..['reason_code'] = 'not_delivered'
            ..['resolution_key'] = 'released_to_provider',
        );
        expect(dispute.reasonKey, 'disputeReasonNotDelivered');
        expect(dispute.resolutionNoteKey, 'disputeResolvedReleased');
        expect(disputeReasonToWire('disputeReasonDamaged'), 'damaged');
        // Every app key becomes a code open_dispute accepts.
        for (final key in <String>[
          'disputeReasonNotDelivered',
          'disputeReasonDamaged',
          'disputeReasonLate',
          'disputeReasonOther',
        ]) {
          expect(
            disputeReasonToWire(key),
            matches(RegExp(r'^[a-z0-9_]{3,60}$')),
          );
          expect(disputeReasonFromWire(disputeReasonToWire(key)), key);
        }
      },
    );

    test(
      'wire statuses fold: under_review → inReview, withdrawn stays distinct',
      () {
        expect(
          disputeFromRow(disputeRow()..['status'] = 'under_review').status,
          DisputeStatus.inReview,
        );
        expect(
          disputeFromRow(disputeRow()..['status'] = 'withdrawn').status,
          DisputeStatus.withdrawn,
        );
        // Unknown stays open (still active) rather than closing the dispute.
        expect(
          disputeFromRow(disputeRow()..['status'] = 'some_future_status')
              .status,
          DisputeStatus.open,
        );
      },
    );

    test('no embed and no refund → currency fallback, refund null', () {
      final row = disputeRow()..['requests'] = null;
      final dispute = disputeFromRow(row);
      expect(dispute.refundAmount, isNull);
      expect(dispute.evidencePaths, isNull);
    });
  });

  group('withdrawalTransactionFromRow', () {
    test('paid maps completed; awaiting_approval gets its label key', () {
      final paid = withdrawalTransactionFromRow(<String, dynamic>{
        'id': 'wd-1',
        'amount_minor': '500000',
        'currency': 'NGN',
        'status': 'paid',
        'created_at': '2026-09-23T12:00:00.000Z',
      }, kind: WalletTransactionKind.payout);
      expect(paid.status, WalletTransactionStatus.completed);
      expect(paid.descriptionKey, 'txnWithdrawal');

      final awaiting = withdrawalTransactionFromRow(<String, dynamic>{
        'id': 'wd-2',
        'amount_minor': 700000,
        'currency': 'NGN',
        'status': 'awaiting_approval',
        'created_at': '2026-09-23T12:00:00.000Z',
      }, kind: WalletTransactionKind.referral);
      expect(awaiting.status, WalletTransactionStatus.pending);
      expect(awaiting.descriptionKey, 'txnWithdrawalAwaitingApproval');
      expect(awaiting.kind, WalletTransactionKind.referral);
      // Money going out reads negative, the way the screens draw it.
      expect(awaiting.amount, const Money(-700000, 'NGN'));
    });

    test('failed and rejected both read as failed', () {
      for (final wire in <String>['failed', 'rejected']) {
        final txn = withdrawalTransactionFromRow(<String, dynamic>{
          'id': 'wd-3',
          'amount_minor': 1000,
          'currency': 'NGN',
          'status': wire,
          'created_at': '2026-09-23T12:00:00.000Z',
        }, kind: WalletTransactionKind.payout);
        expect(txn.status, WalletTransactionStatus.failed, reason: wire);
      }
    });
  });

  group('referralTotalsFromRows', () {
    test('available is withdrawable; everything else counts as holding', () {
      final totals = referralTotalsFromRows(<Map<String, dynamic>>[
        <String, dynamic>{'status': 'available', 'amount_minor': '50000'},
        <String, dynamic>{'status': 'holding', 'amount_minor': 20000},
        <String, dynamic>{'status': 'pending', 'amount_minor': 10000},
        <String, dynamic>{'status': 'reversed', 'amount_minor': 5000},
        // Unknown statuses count toward holding rather than vanishing.
        <String, dynamic>{'status': 'some_future_status', 'amount_minor': 1},
      ], 'NGN');
      expect(totals.available, const Money(50000, 'NGN'));
      expect(totals.holding, const Money(30001, 'NGN'));
      expect(totals.earnedTotal, const Money(80001, 'NGN'));
    });

    test('empty rows zero out in the requested currency', () {
      final totals = referralTotalsFromRows(
        const <Map<String, dynamic>>[],
        'KES',
      );
      expect(totals.available, const Money(0, 'KES'));
      expect(totals.holding, const Money(0, 'KES'));
      expect(totals.earnedTotal, const Money(0, 'KES'));
    });
  });
}

// ---------------------------------------------------------------------------
// M9.5: provider feed.
// ---------------------------------------------------------------------------

void providerFeedMapperTests() {
  group('jobRequestFromFeedRow', () {
    test('maps the feed row with approximate coordinates only', () {
      final request = jobRequestFromFeedRow(<String, dynamic>{
        'request_id': 'req-uuid-9',
        'category_key': 'food_pickup',
        'is_custom_category': false,
        'custom_category_label': null,
        'description': 'Pick up my order',
        'urgency': 'urgent',
        'pickup_area': 'Lekki Phase 1',
        'pickup_approx_lat': 6.44,
        'pickup_approx_lng': 3.47,
        'has_destination': true,
        'destination_approx_lat': 6.45,
        'destination_approx_lng': 3.43,
        'distance_m': 1200,
        'media_paths': <dynamic>['req-uuid-9/photo.jpg'],
        'scheduled_at': null,
        'preferred_price_minor': '300000',
        'item_float_minor': null,
        'currency': 'NGN',
        'created_at': '2026-09-23T10:00:00.000Z',
        'expires_at': '2026-09-23T14:00:00.000Z',
        'already_offered': false,
      });
      expect(request.id, 'req-uuid-9');
      // The feed never exposes the customer id.
      expect(request.customerId, '');
      expect(request.categoryId, 'food_pickup');
      expect(request.status, JobStatus.published);
      expect(request.pickup.label, 'Lekki Phase 1');
      expect(
        request.pickup.point,
        const GeoPoint(latitude: 6.44, longitude: 3.47),
      );
      expect(request.destination, isNotNull);
      expect(request.destination!.point!.latitude, 6.45);
      expect(request.preferredPrice, const Money(300000, 'NGN'));
      expect(request.mediaPaths, <String>['req-uuid-9/photo.jpg']);
      expect(request.agreedPrice, isNull);
    });

    test('no destination and no approx point → nulls, not fake zeros', () {
      final request = jobRequestFromFeedRow(<String, dynamic>{
        'request_id': 'req-uuid-10',
        'category_key': null,
        'is_custom_category': true,
        'custom_category_label': 'Queue for me',
        'description': 'Queue at the bank',
        'urgency': 'standard',
        'pickup_area': 'Ikoyi',
        'pickup_approx_lat': null,
        'pickup_approx_lng': null,
        'has_destination': false,
        'media_paths': <dynamic>[],
        'currency': 'NGN',
        'created_at': '2026-09-23T10:00:00.000Z',
      });
      expect(request.isCustomCategory, isTrue);
      expect(request.categoryId, 'custom');
      expect(request.destination, isNull);
      expect(request.pickup.point, isNull);
      expect(request.preferredPrice, isNull);
    });
  });
}

// ---------------------------------------------------------------------------
// M9.6: chat.
// ---------------------------------------------------------------------------

void chatMapperTests() {
  group('chatMessageFromRow', () {
    test('maps the row; job id comes from the conversations embed', () {
      final message = chatMessageFromRow(<String, dynamic>{
        'id': 9223372036854775807, // bigint beyond 2^53
        'sender_id': 'cust-uuid-1',
        'type': 'location',
        'body': null,
        'media_path': null,
        'offer_id': null,
        // As PostgREST sends a geography column: hex EWKB, not GeoJSON.
        'location': '0101000020E61000008E75711B0D600B409FABADD85FB61940',
        'created_at': '2026-09-23T10:00:00.000Z',
        'conversations': <String, dynamic>{'request_id': 'req-uuid-1'},
      }, readAt: DateTime.utc(2026, 9, 23, 10, 5));
      expect(message.id, '9223372036854775807');
      expect(message.jobId, 'req-uuid-1');
      expect(message.type, ChatMessageType.location);
      expect(
        message.location,
        const GeoPoint(latitude: 6.4281, longitude: 3.4219),
      );
      expect(message.readAt, DateTime.utc(2026, 9, 23, 10, 5));
    });

    test('without the embed the explicit job id wins; unknown type → text', () {
      final message = chatMessageFromRow(<String, dynamic>{
        'id': 1,
        'sender_id': 'prov-uuid-1',
        'type': 'some_future_type',
        'body': 'On my way',
        'created_at': '2026-09-23T10:00:00.000Z',
      }, jobId: 'req-uuid-2');
      expect(message.jobId, 'req-uuid-2');
      expect(message.type, ChatMessageType.text);
      expect(message.text, 'On my way');
      expect(message.readAt, isNull);
    });

    test('wire names round-trip (voiceNote/offerCard are snake_case)', () {
      expect(chatMessageTypeToWire(ChatMessageType.voiceNote), 'voice_note');
      expect(chatMessageTypeToWire(ChatMessageType.offerCard), 'offer_card');
      expect(chatMessageTypeFromWire('voice_note'), ChatMessageType.voiceNote);
      expect(chatMessageTypeFromWire('offer_card'), ChatMessageType.offerCard);
    });
  });

  group('supportTicketStatusFromWire', () {
    test('folds every wire value; unknown → open', () {
      expect(supportTicketStatusFromWire('open'), SupportTicketStatus.open);
      expect(
        supportTicketStatusFromWire('waiting_on_user'),
        SupportTicketStatus.awaitingUser,
      );
      expect(
        supportTicketStatusFromWire('waiting_on_support'),
        SupportTicketStatus.awaitingSupport,
      );
      expect(
        supportTicketStatusFromWire('resolved'),
        SupportTicketStatus.resolved,
      );
      expect(supportTicketStatusFromWire('closed'), SupportTicketStatus.closed);
      expect(
        supportTicketStatusFromWire('some_future_status'),
        SupportTicketStatus.open,
      );
    });
  });

  group('supportTicketFromRow', () {
    test('category plays the subject role', () {
      final ticket = supportTicketFromRow(<String, dynamic>{
        'id': 'ticket-uuid-1',
        'category': 'payment_issue',
        'status': 'waiting_on_support',
        'created_at': '2026-09-23T10:00:00.000Z',
      });
      expect(ticket.id, 'ticket-uuid-1');
      expect(ticket.subject, 'payment_issue');
      expect(ticket.status, SupportTicketStatus.awaitingSupport);
      expect(ticket.messages, isEmpty);
    });
  });

  group('supportMessageFromRow', () {
    Map<String, dynamic> row(String authorId) => <String, dynamic>{
      'id': 42,
      'ticket_id': 'ticket-uuid-1',
      'author_id': authorId,
      'body': 'Where is my refund?',
      'created_at': '2026-09-23T10:00:00.000Z',
    };

    test('fromUser compares author_id with the signed-in user', () {
      expect(
        supportMessageFromRow(row('me-uuid'), myId: 'me-uuid').fromUser,
        isTrue,
      );
      expect(
        supportMessageFromRow(row('agent-uuid'), myId: 'me-uuid').fromUser,
        isFalse,
      );
    });

    test('aiTriage is always false (triage lives on the ticket jsonb)', () {
      expect(
        supportMessageFromRow(row('me-uuid'), myId: 'me-uuid').aiTriage,
        isFalse,
      );
    });
  });

  group('trustedContactFromRow', () {
    test(
      'phoneE164 is empty (wire carries only ciphertext, CR-20260923-06)',
      () {
        final contact = trustedContactFromRow(<String, dynamic>{
          'id': 'contact-uuid-1',
          'name': 'Mama Ngozi',
        });
        expect(contact.id, 'contact-uuid-1');
        expect(contact.name, 'Mama Ngozi');
        expect(contact.phoneE164, isEmpty);
      },
    );
  });

  group('notificationPreferencesFromRows / notificationPreferenceRows', () {
    test('round-trips the flat model through the row explosion', () {
      const prefs = NotificationPreferences(
        push: true,
        sms: false,
        email: true,
        marketing: false,
        quietStartMinutes: 1320, // 22:00
        quietEndMinutes: 360, // 06:00
      );
      final rows = notificationPreferenceRows('user-uuid-1', prefs);
      expect(rows, hasLength(4));
      expect(
        rows.firstWhere(
          (r) => r['channel'] == 'push' && r['category'] == 'marketing',
        )['enabled'],
        isFalse,
      );
      expect(rows.every((r) => r['quiet_start'] == '22:00:00'), isTrue);
      expect(rows.every((r) => r['quiet_end'] == '06:00:00'), isTrue);
      expect(rows.every((r) => r['user_id'] == 'user-uuid-1'), isTrue);
      expect(notificationPreferencesFromRows(rows), prefs);
    });

    test('without rows only pushes are on, as on the server', () {
      const untouched = NotificationPreferences(
        push: true,
        sms: false,
        email: false,
        marketing: false,
      );
      expect(
        notificationPreferencesFromRows(const <Map<String, dynamic>>[]),
        untouched,
      );
    });

    test('the first switch a person changes stores nothing else as on', () {
      final untouched = notificationPreferencesFromRows(
        const <Map<String, dynamic>>[],
      );
      final rows = notificationPreferenceRows(
        'user-uuid-1',
        untouched.copyWith(push: false),
      );
      expect(rows, hasLength(4));
      for (final row in rows) {
        expect(
          row['enabled'],
          isFalse,
          reason: '${row['channel']} ${row['category']}',
        );
      }
    });

    test('quiet minutes parse both directions', () {
      expect(quietMinutesFromWire('07:30:00'), 450);
      expect(quietMinutesFromWire(null), isNull);
      expect(quietMinutesToWire(450), '07:30:00');
      expect(quietMinutesToWire(null), isNull);
    });
  });

  group('kycStepKindFromWire / kycStepKindToWire', () {
    test('round-trips every kind', () {
      for (final kind in KycStepKind.values) {
        expect(kycStepKindFromWire(kycStepKindToWire(kind)), kind);
      }
    });

    test('unknown wire value → credentials (safe default)', () {
      expect(kycStepKindFromWire('some_future_step'), KycStepKind.credentials);
    });
  });

  group('kycStepStatusFromWire', () {
    test('folds every wire value; unknown → notStarted', () {
      expect(kycStepStatusFromWire('not_started'), KycStepStatus.notStarted);
      expect(
        kycStepStatusFromWire('consent_pending'),
        KycStepStatus.consentPending,
      );
      expect(kycStepStatusFromWire('in_progress'), KycStepStatus.inProgress);
      expect(kycStepStatusFromWire('in_review'), KycStepStatus.inReview);
      expect(kycStepStatusFromWire('verified'), KycStepStatus.verified);
      expect(kycStepStatusFromWire('rejected'), KycStepStatus.rejected);
      expect(kycStepStatusFromWire('expired'), KycStepStatus.expired);
      expect(
        kycStepStatusFromWire('some_future_status'),
        KycStepStatus.notStarted,
      );
    });
  });

  group('vehicleTypeFromWire / vehicleTypeToWire', () {
    test('round-trips every type; unknown → walking', () {
      for (final type in VehicleType.values) {
        expect(vehicleTypeFromWire(vehicleTypeToWire(type)), type);
      }
      expect(vehicleTypeFromWire('hovercraft'), VehicleType.walking);
    });
  });

  group('kycStepFromProfileRow', () {
    test('maps a get_my_kyc_profile row', () {
      final step = kycStepFromProfileRow(<String, dynamic>{
        'kind': 'police_clearance',
        'status': 'in_review',
        'rejection_reason_key': null,
        'attempt_count': 2,
        'expires_at': '2027-01-01T00:00:00.000Z',
        'required': true,
      });
      expect(step.kind, KycStepKind.policeClearance);
      expect(step.status, KycStepStatus.inReview);
      expect(step.attemptCount, 2);
      expect(step.rejectionReasonKey, isNull);
      expect(step.submittedAt, isNull);
      expect(step.reviewedAt, isNull);
      expect(step.idType, isNull);
    });

    test('says which ID is on file', () {
      String? kind(Object? value) => kycStepFromProfileRow(<String, dynamic>{
        'kind': 'government_id',
        'status': 'in_progress',
        'attempt_count': 1,
        'id_type': value,
      }).idType;
      expect(kind('nin'), 'nin');
      // Also one that Nigeria no longer offers.
      expect(kind('voters_card'), 'voters_card');
      expect(kind(null), isNull);
      expect(kind(' '), isNull);
      expect(kind(7), isNull);
    });
  });

  group('kycOverallRollup', () {
    KycStep step(KycStepStatus status) =>
        KycStep(kind: KycStepKind.address, status: status, attemptCount: 0);

    test('rejected wins over everything', () {
      expect(
        kycOverallRollup(<KycStep>[
          step(KycStepStatus.verified),
          step(KycStepStatus.rejected),
        ], submittedForReviewAt: DateTime.utc(2026)),
        KycStepStatus.rejected,
      );
    });

    test('submitted for review → inReview', () {
      expect(
        kycOverallRollup(<KycStep>[
          step(KycStepStatus.verified),
        ], submittedForReviewAt: DateTime.utc(2026)),
        KycStepStatus.inReview,
      );
    });

    test('all notStarted → notStarted; any inReview → inReview; '
        'all verified → verified; mixed → inProgress', () {
      expect(
        kycOverallRollup(<KycStep>[step(KycStepStatus.notStarted)]),
        KycStepStatus.notStarted,
      );
      expect(
        kycOverallRollup(<KycStep>[
          step(KycStepStatus.verified),
          step(KycStepStatus.inReview),
        ]),
        KycStepStatus.inReview,
      );
      expect(
        kycOverallRollup(<KycStep>[step(KycStepStatus.verified)]),
        KycStepStatus.verified,
      );
      expect(
        kycOverallRollup(<KycStep>[
          step(KycStepStatus.verified),
          step(KycStepStatus.inProgress),
        ]),
        KycStepStatus.inProgress,
      );
    });
  });

  // Contracts 2.0.0: the reads Kimi's change requests asked for.
  group('walletTransactionFromFeedRow', () {
    test('keeps the server sign: money in positive, money out negative', () {
      final credit = walletTransactionFromFeedRow(<String, dynamic>{
        'id': 'ledger:41',
        'kind': 'credit',
        'status': 'completed',
        'amount_minor': 168000,
        'currency': 'NGN',
        'reference_id': '3f2a91c4-0000-4000-8000-0000000000aa',
        'description_key': 'txnJobEarnings',
        'created_at': '2026-10-12T09:00:00.000Z',
      });
      expect(credit.kind, WalletTransactionKind.credit);
      expect(credit.status, WalletTransactionStatus.completed);
      expect(credit.amount, const Money(168000, 'NGN'));
      expect(credit.referenceId, '3f2a91c4-0000-4000-8000-0000000000aa');
      expect(credit.descriptionKey, 'txnJobEarnings');

      final out = walletTransactionFromFeedRow(<String, dynamic>{
        'id': 'withdrawal:9',
        'kind': 'payout',
        'status': 'pending',
        'amount_minor': -500,
        'currency': 'NGN',
        'reference_id': null,
        'description_key': 'txnWithdrawalAwaitingApproval',
        'created_at': '2026-10-12T09:01:00.000Z',
      });
      expect(out.kind, WalletTransactionKind.payout);
      expect(out.status, WalletTransactionStatus.pending);
      expect(out.amount.isNegative, isTrue);
    });

    test('keeps why staff refused a withdrawal', () {
      final refused = walletTransactionFromFeedRow(<String, dynamic>{
        'id': 'withdrawal:9',
        'kind': 'payout',
        'status': 'failed',
        'amount_minor': -500,
        'currency': 'NGN',
        'description_key': 'txnWithdrawal',
        'rejection_reason_key': 'withdrawal_name_mismatch',
        'created_at': '2026-12-22T09:01:00.000Z',
      });
      expect(refused.status, WalletTransactionStatus.failed);
      expect(refused.rejectionReasonKey, 'withdrawal_name_mismatch');
    });

    test('maps every kind the feed can send', () {
      const kinds = <String, WalletTransactionKind>{
        'credit': WalletTransactionKind.credit,
        'debit': WalletTransactionKind.debit,
        'refund': WalletTransactionKind.refund,
        'payout': WalletTransactionKind.payout,
        'referral': WalletTransactionKind.referral,
        'tip': WalletTransactionKind.tip,
        'item_float': WalletTransactionKind.itemFloat,
      };
      for (final entry in kinds.entries) {
        final txn = walletTransactionFromFeedRow(<String, dynamic>{
          'id': 'ledger:1',
          'kind': entry.key,
          'status': 'completed',
          'amount_minor': 1,
          'currency': 'NGN',
          'created_at': '2026-10-12T09:00:00.000Z',
        });
        expect(txn.kind, entry.value, reason: entry.key);
      }
    });
  });

  group('providerHomeSummaryFromRow', () {
    test('maps the card, warnings included', () {
      final summary = providerHomeSummaryFromRow(<String, dynamic>{
        'online': true,
        'verification_status': 'verified',
        'today_earnings_minor': 168000,
        'currency': 'NGN',
        'completed_today': 2,
        'nearby_open_requests': 5,
        'document_warnings': <Map<String, dynamic>>[
          <String, dynamic>{
            'document_type_key': 'docPoliceClearance',
            'days_remaining': 10,
          },
        ],
      });
      expect(summary.online, isTrue);
      expect(summary.verificationStatus, VerificationStatus.verified);
      expect(summary.todayEarnings, const Money(168000, 'NGN'));
      expect(summary.completedToday, 2);
      expect(summary.nearbyOpenRequests, 5);
      expect(
        summary.documentWarnings.single.documentTypeKey,
        'docPoliceClearance',
      );
      expect(summary.documentWarnings.single.daysRemaining, 10);
    });
  });

  test('a step says whether the country asks for it', () {
    KycStep read(Map<String, dynamic> more) =>
        kycStepFromProfileRow(<String, dynamic>{
          'kind': 'police_clearance',
          'status': 'expired',
          ...more,
        });
    expect(read({'required': false}).isRequired, isFalse);
    expect(read({'required': true}).isRequired, isTrue);
    // A server that does not say lists only what it asks for.
    expect(read({}).isRequired, isTrue);
  });

  group('kycOverallFromProfileRows', () {
    const steps = <KycStep>[
      KycStep(
        kind: KycStepKind.policeClearance,
        status: KycStepStatus.inReview,
        attemptCount: 1,
      ),
    ];
    Map<String, dynamic> row(String overall, {String? submitted}) =>
        <String, dynamic>{
          'overall_status': overall,
          'submitted_for_review_at': submitted,
        };

    test('reads the server status, not a client rollup', () {
      expect(
        kycOverallFromProfileRows([row('verified')], steps),
        KycStepStatus.verified,
      );
      expect(
        kycOverallFromProfileRows([row('in_review')], steps),
        KycStepStatus.inReview,
      );
      expect(
        kycOverallFromProfileRows([row('expired')], steps),
        KycStepStatus.expired,
      );
    });

    test('pending reads as in review once the person has asked', () {
      expect(
        kycOverallFromProfileRows([row('pending')], steps),
        KycStepStatus.inProgress,
      );
      expect(
        kycOverallFromProfileRows([
          row('pending', submitted: '2026-10-12T09:00:00.000Z'),
        ], steps),
        KycStepStatus.inReview,
      );
      expect(
        kycSubmittedForReviewAt([
          row('pending', submitted: '2026-10-12T09:00:00.000Z'),
        ]),
        DateTime.utc(2026, 10, 12, 9),
      );
    });

    test('step rows carry their dates', () {
      final step = kycStepFromProfileRow(<String, dynamic>{
        'kind': 'police_clearance',
        'status': 'in_review',
        'attempt_count': 1,
        'submitted_at': '2026-10-12T09:00:00.000Z',
        'reviewed_at': null,
      });
      expect(step.submittedAt, DateTime.utc(2026, 10, 12, 9));
      expect(step.reviewedAt, isNull);
    });
  });

  test('trustedContactFromRow carries the masked number for display', () {
    final contact = trustedContactFromRow(<String, dynamic>{
      'id': '3f2a91c4-0000-4000-8000-0000000000bb',
      'name': 'Mama',
      'phone_masked': '+234••••••4567',
    });
    expect(contact.phoneE164, '+234••••••4567');
  });

  test('dateToWire is a Postgres date', () {
    expect(dateToWire(DateTime(2026, 3, 7, 23, 59)), '2026-03-07');
  });

  group('business console rows', () {
    test('organizationFromRow reads my_organization', () {
      final org = organizationFromRow(<String, dynamic>{
        'id': '3f2a91c4-0000-4000-8000-0000000000c1',
        'name': 'Lagos Dash Ltd',
        'owner_id': '3f2a91c4-0000-4000-8000-0000000000c2',
        'country_code': 'NG',
        'verification_status': 'in_review',
        'payout_account_set': false,
        'member_count': 3,
        'active_vehicle_count': 1,
        'my_role': 'owner',
      });
      expect(org.name, 'Lagos Dash Ltd');
      expect(org.verificationStatus, VerificationStatus.inReview);
      expect(org.memberCount, 3);
      expect(org.activeVehicleCount, 1);
      expect(org.myRole, BusinessRole.owner);
    });

    test('a role this app does not know may do nothing', () {
      final org = organizationFromRow(<String, dynamic>{
        'id': '3f2a91c4-0000-4000-8000-0000000000c1',
        'owner_id': '3f2a91c4-0000-4000-8000-0000000000c2',
        'verification_status': 'verified',
        'my_role': 'some_future_role',
      });
      expect(org.myRole, isNull);
      expect(org.canManageTeam, isFalse);
      expect(org.canDispatch, isFalse);
    });

    test('orgMemberFromRow has earnings for the owner only', () {
      final owner = orgMemberFromRow(<String, dynamic>{
        'user_id': '3f2a91c4-0000-4000-8000-0000000000c3',
        'display_name': 'Ada',
        'role': 'worker',
        'status': 'active',
        'verification_status': 'verified',
        'jobs_completed': 12,
        'earnings_minor': 845000,
        'currency': 'NGN',
      });
      expect(owner.role, BusinessRole.worker);
      expect(owner.earningsToDate, const Money(845000, 'NGN'));

      final dispatcher = orgMemberFromRow(<String, dynamic>{
        'user_id': '3f2a91c4-0000-4000-8000-0000000000c3',
        'display_name': '+234••••••4567',
        'role': 'dispatcher',
        'status': 'invited',
        'verification_status': 'unverified',
        'jobs_completed': 0,
        'earnings_minor': null,
        'currency': null,
      });
      expect(dispatcher.earningsToDate, isNull);
      expect(dispatcher.displayName, '+234••••••4567');
    });

    test('vehicleFromRow shows the masked plate', () {
      final vehicle = vehicleFromRow(<String, dynamic>{
        'id': '3f2a91c4-0000-4000-8000-0000000000c4',
        'organization_id': '3f2a91c4-0000-4000-8000-0000000000c1',
        'type': 'motorcycle',
        'plate_masked': '•••-123AB',
        'assigned_worker_id': null,
        'documents_expire_on': '2027-01-31',
      });
      expect(vehicle.type, VehicleType.motorcycle);
      expect(vehicle.plate, '•••-123AB');
      expect(vehicle.assignedWorkerId, isNull);
      expect(vehicle.documentExpiry, DateTime(2027, 1, 31));
    });
  });

  group('provider tools rows', () {
    test('availability round-trips, midnight included', () {
      final slot = availabilitySlotFromRow(<String, dynamic>{
        'weekday': 5,
        'start_time': '18:30:00',
        'end_time': '23:59:59',
      });
      expect(slot.dayOfWeek, 5);
      expect(slot.startMinutes, 18 * 60 + 30);
      expect(slot.endMinutes, 1440);
      expect(availabilitySlotToWire(slot), <String, Object>{
        'weekday': 5,
        'start_minutes': 1110,
        'end_minutes': 1440,
      });
    });

    test('earningsGoalFromRow keeps minor units in the goal currency', () {
      final goal = earningsGoalFromRow(<String, dynamic>{
        'target_minor': 5000000,
        'currency': 'UGX',
        'period': 'weekly',
        'progress_minor': 1250000,
        'period_start': '2026-10-12T00:00:00+03:00',
      });
      expect(goal.target, const Money(5000000, 'UGX'));
      expect(goal.progress, const Money(1250000, 'UGX'));
      expect(goal.period, GoalPeriod.weekly);
    });

    test(
      'demandZoneFromRow keeps the cell centre and labels a nameless cell',
      () {
        final named = demandZoneFromRow(<String, dynamic>{
          'cell_id': '325:168',
          'center_lat': 6.51,
          'center_lng': 3.37,
          'open_requests': 6,
          'intensity': '1.00',
          'label': 'Yaba',
        });
        expect(named.id, '325:168');
        expect(named.center, const GeoPoint(latitude: 6.51, longitude: 3.37));
        expect(named.openRequests, 6);
        expect(named.intensity, 1.0);
        expect(named.label, 'Yaba');
        final nameless = demandZoneFromRow(<String, dynamic>{
          'cell_id': '330:167',
          'center_lat': 6.61,
          'center_lng': 3.35,
          'open_requests': 2,
          'intensity': '0.33',
          'label': '',
        });
        expect(nameless.label, '6.61, 3.35');
      },
    );

    test('providerInsightsFromRow reads numeric rates', () {
      final insights = providerInsightsFromRow(<String, dynamic>{
        'acceptance_rate': '0.75',
        'completion_rate': 1,
        'avg_rating': '4.50',
        'five_star_share': '0.5',
        'avg_response_time_seconds': 95,
        'period_days': 30,
        'rating_count': 2,
      });
      expect(insights.acceptanceRate, 0.75);
      expect(insights.completionRate, 1.0);
      expect(insights.avgRating, 4.5);
      expect(insights.ratingCount, 2);
      expect(insights.fiveStarShare, 0.5);
      expect(insights.avgResponseTimeSeconds, 95);
    });
  });

  group('nearest first (ADR-0022)', () {
    test('rank_offers carries distance_km, and null when unknown', () {
      final row = <String, dynamic>{
        'offer_id': 'o-1',
        'provider_id': 'p-1',
        'display_name': 'Musa',
        'amount_minor': 500000,
        'currency': 'NGN',
        'score': '0.8100',
        'rating_avg_milli': 4500,
        'rating_count': 3,
        'completion_rate_bps': 9000,
        'factors': <String, dynamic>{},
        'distance_km': '1.5',
      };
      expect(rankedOfferFromRow(row).distanceKm, 1.5);
      expect(
        rankedOfferFromRow(row..['distance_km'] = null).distanceKm,
        isNull,
      );
    });

    test('nearby_providers maps the total and the blurred areas', () {
      final nearby = nearbyProvidersFromRow(<String, dynamic>{
        'total': 4,
        'radius_m': 5000,
        'areas': <dynamic>[
          <String, dynamic>{'lat': 6.445, 'lng': 3.475, 'providers': 3},
        ],
      });
      expect(nearby.total, 4);
      expect(nearby.areas.single.providers, 3);
      expect(nearby.areas.single.center.latitude, 6.445);
    });

    test('cities become service areas sorted by name', () {
      final areas = serviceAreasFromRows(<Map<String, dynamic>>[
        <String, dynamic>{'code': 'lagos', 'name': 'Lagos'},
        <String, dynamic>{'code': 'abia', 'name': 'Abia'},
      ]);
      expect(areas.map((a) => a.code), <String>['abia', 'lagos']);
    });
  });

  group('conciergeMessageFromRow', () {
    test('reads the draft the concierge function stores', () {
      final message = conciergeMessageFromRow(<String, dynamic>{
        'id': 42,
        'conversation_id': 'c0c00000-0000-4000-8000-000000000001',
        'role': 'assistant',
        'body': 'Tap Use the form to drop the pin and post it.',
        'created_at': '2026-10-26T05:00:00+00:00',
        'proposed_action': 'handoff_to_form',
        'structured_draft': <String, dynamic>{
          'category_key': 'document_delivery',
          'category_id': 'cat-doc',
          'is_custom_category': false,
          'description': 'Deliver an envelope',
          'pickup_label': 'Yaba',
          'pickup_landmark_note': 'office',
          'destination_label': 'Ikeja GRA',
          'urgency': 'urgent',
          'missing_slots': <String>[],
        },
      });
      expect(message.id, '42');
      expect(message.role, ConciergeRole.assistant);
      expect(message.proposedAction, ConciergeProposedAction.handoffToForm);
      final draft = message.structuredDraft!;
      // The key, as the app's catalogue and create_request name a service.
      expect(draft.categoryId, 'document_delivery');
      expect(draft.pickup!.label, 'Yaba');
      expect(draft.pickup!.landmarkNote, 'office');
      expect(draft.destination!.label, 'Ikeja GRA');
      expect(draft.urgency, Urgency.urgent);
      expect(draft.missingSlots, isEmpty);
      // The concierge never sets money; the form does.
      expect(draft.preferredPrice, isNull);
    });

    test('a user line has no draft, and an unknown action is none', () {
      final message = conciergeMessageFromRow(<String, dynamic>{
        'id': '7',
        'conversation_id': 'c',
        'role': 'user',
        'body': 'call me <PHONE_1>',
        'created_at': '2026-10-26T05:00:00Z',
        'proposed_action': 'something_new',
        'structured_draft': null,
      });
      expect(message.role, ConciergeRole.user);
      expect(message.structuredDraft, isNull);
      expect(message.proposedAction, ConciergeProposedAction.none);
    });

    test('reads the cards that open a page, and the request to open', () {
      ConciergeMessage row(String action, [String? target]) =>
          conciergeMessageFromRow(<String, dynamic>{
            'id': '8',
            'conversation_id': 'c',
            'role': 'assistant',
            'body': 'Here.',
            'created_at': '2026-12-02T05:00:00Z',
            'proposed_action': action,
            'action_target': target,
          });
      expect(
        row('open_requests').proposedAction,
        ConciergeProposedAction.openRequests,
      );
      expect(
        row('open_support').proposedAction,
        ConciergeProposedAction.openSupport,
      );
      expect(
        row('open_settings').proposedAction,
        ConciergeProposedAction.openSettings,
      );
      expect(
        row('show_publish_card').proposedAction,
        ConciergeProposedAction.showPublishCard,
      );
      final open = row('open_request', 'req-uuid-1');
      expect(open.proposedAction, ConciergeProposedAction.openRequest);
      expect(open.actionTarget, 'req-uuid-1');
      expect(row('open_requests').actionTarget, isNull);
    });

    test("a custom service keeps the customer's words", () {
      final draft = conciergeDraftFromWire(<String, dynamic>{
        'category_key': 'custom',
        'is_custom_category': true,
        'custom_category_label': 'Queue at the embassy',
        'description': 'Hold my place in the visa queue',
        'pickup_label': 'Victoria Island',
        'missing_slots': <String>[],
      })!;
      expect(draft.isCustomCategory, isTrue);
      expect(draft.customCategoryLabel, 'Queue at the embassy');
    });
  });
}

// ---------------------------------------------------------------------------
// Audit 2026-12-19b, A.17: a point as the server sends it.
// ---------------------------------------------------------------------------

void geoPointMapperTests() {
  group('geoPointFromWire', () {
    test('reads hex EWKB, as PostgREST sends any geography column', () {
      // Read from staging's requests.pickup_point shape: SRID 4326, little-endian.
      expect(
        geoPointFromWire('0101000020E61000003333333333330B409A99999999991940'),
        const GeoPoint(latitude: 6.4, longitude: 3.4),
      );
      expect(
        geoPointFromWire('0101000020e61000003333333333330b409a99999999991940'),
        const GeoPoint(latitude: 6.4, longitude: 3.4),
      );
    });

    test('reads big-endian WKB without an SRID, and ISO WKB with a Z', () {
      expect(
        geoPointFromWire('0000000001400B333333333333401999999999999A'),
        const GeoPoint(latitude: 6.4, longitude: 3.4),
      );
      expect(
        geoPointFromWire(
          '01E90300003333333333330B409A999999999919400000000000002840',
        ),
        const GeoPoint(latitude: 6.4, longitude: 3.4),
      );
    });

    test('still reads GeoJSON, which RPCs build with ST_AsGeoJSON', () {
      expect(
        geoPointFromWire(<String, dynamic>{
          'type': 'Point',
          'coordinates': <dynamic>[3.4, 6.4],
        }),
        const GeoPoint(latitude: 6.4, longitude: 3.4),
      );
    });

    test('anything that is not one point is no point', () {
      for (final Object? value in <Object?>[
        null,
        '',
        'POINT(3.4 6.4)',
        '0101000020E6100000',
        '0101000020E61000003333333333330B409A9999999999194',
        // A linestring, an empty point and a latitude of 96.4.
        '0102000000020000003333333333330B409A999999999919400000000000000C400000000000001A40',
        '0101000020E6100000000000000000F87F000000000000F87F',
        '0101000020E61000003333333333330B409A99999999195840',
        // Not a byte-order byte.
        '0201000020E61000003333333333330B409A99999999991940',
        <String, dynamic>{
          'type': 'Point',
          'coordinates': <dynamic>[3.4],
        },
      ]) {
        expect(geoPointFromWire(value), isNull, reason: '$value');
      }
    });
  });
}
