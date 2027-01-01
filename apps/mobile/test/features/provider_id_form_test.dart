import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/external_links.dart';
import 'package:suskii_mobile/app/provider_standing.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/app/secure_screen.dart';
import 'package:suskii_mobile/features/customer/support_page.dart';
import 'package:suskii_mobile/features/provider/birth_date_field.dart';
import 'package:suskii_mobile/features/provider/issuing_country_page.dart';

import '../support/drive.dart';
import '../support/harness.dart';
import '../support/kyc.dart';

/// A provider sends their ID in one form (owner, 2026-12-30): choose the
/// kind, type the number, add the photo.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  final useAnother = find.byKey(const ValueKey<String>('id.another'));
  final changeCountry = find.byKey(const ValueKey<String>('id.country'));
  final birthDate = find.byType(BirthDateField);

  Future<void> openForm(WidgetTester tester) async {
    await tapOn(tester, kycNext);
    expect(idForm, findsOneWidget);
  }

  TextField field(WidgetTester tester, String label) =>
      tester.widget<TextField>(
        find.descendant(
          of: find.ancestor(
            of: find.text(label),
            matching: find.byType(STextField),
          ),
          matching: find.byType(TextField),
        ),
      );

  /// Every picture on the server, by its length.
  List<int> pictures(TestApp app) => app.database.uploadedObjects.values
      .where((int length) => length >= FakePicker.lengthOf(1))
      .toList();

  group('what it asks for', () {
    testWidgets('only the kind of ID, until there is one', (tester) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      expect(idKind, findsOneWidget);
      expect(find.text(l10n.idKindHint), findsOneWidget);
      expect(find.byType(STextField), findsNothing);
      expect(idPhoto, findsNothing);
      expect(idSend, findsNothing);

      await tapOn(tester, idKind);
      expect(
        tester
            .widgetList<Text>(
              find.descendant(
                of: find.byType(MenuItemButton),
                matching: find.byType(Text),
              ),
            )
            .map((Text t) => t.data),
        <String>[
          'National Identification Number (NIN)',
          'International passport',
          "Driver's licence",
        ],
      );
      await app.dispose(tester);
    });

    testWidgets('then its number and its photo, in the words for that kind', (
      tester,
    ) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      await chooseKind(tester, l10n.idNin);
      expect(find.text(l10n.idNumberNinHint), findsOneWidget);
      expect(find.text(l10n.idPhotoNin), findsOneWidget);
      expect(
        field(tester, l10n.idNumberNin).keyboardType,
        TextInputType.number,
      );
      expect(changeCountry, findsNothing);

      await chooseKind(tester, l10n.idDriversLicence);
      expect(find.text(l10n.idNumberLicenceHint), findsOneWidget);
      expect(find.text(l10n.idPhotoLicence), findsOneWidget);
      final number = field(tester, l10n.idNumberLicence);
      expect(number.keyboardType, TextInputType.text);
      // A keyboard that learns words would keep somebody's ID number.
      expect(number.autocorrect, isFalse);
      expect(number.enableSuggestions, isFalse);
      expect(number.enableIMEPersonalizedLearning, isFalse);
      expect(find.text(l10n.idIssuedBy('Nigeria')), findsOneWidget);
      expect(idSend, findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('another kind is another ID: number and picture go', (
      tester,
    ) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      await chooseKind(tester, l10n.idPassport);
      await enterInto(tester, l10n.idNumberPassport, 'A12345678');
      await takePhoto(tester);
      expect(idPicture, findsOneWidget);

      // The same one again changes nothing.
      await chooseKind(tester, l10n.idPassport);
      expect(
        field(tester, l10n.idNumberPassport).controller!.text,
        'A12345678',
      );
      expect(idPicture, findsOneWidget);

      await chooseKind(tester, l10n.idDriversLicence);
      expect(field(tester, l10n.idNumberLicence).controller!.text, isEmpty);
      expect(idPicture, findsNothing);
      await app.dispose(tester);
    });

    testWidgets('a country with other kinds of ID has those', (tester) async {
      final app = await openKyc(tester, idNotStarted, pack: kMockRwandaPack);
      await openForm(tester);
      await tapOn(tester, idKind);
      for (final label in <String>[
        l10n.idNationalId,
        l10n.idPassport,
        l10n.idDriversLicence,
        l10n.idResidentId,
        l10n.idRefugeeId,
      ]) {
        expect(find.widgetWithText(MenuItemButton, label), findsOneWidget);
      }
      expect(find.widgetWithText(MenuItemButton, l10n.idNin), findsNothing);
      await tester.tap(find.widgetWithText(MenuItemButton, l10n.idRefugeeId));
      await settle(tester);
      expect(find.text(l10n.idNumberCardHint), findsOneWidget);
      expect(find.text(l10n.idPhotoCard), findsOneWidget);

      await chooseKind(tester, l10n.idNationalId);
      await enterInto(tester, l10n.idNumberOther, '1 1990 8 0012345 6 78');
      await takePhoto(tester);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      final sent = app.database.identityDocuments[app.behavior.currentUserId]!;
      expect(sent.idType, 'national_id');
      expect(sent.number, '1199080012345678');
      expect(sent.issuingCountry, 'RW');
      await app.dispose(tester);
    });

    testWidgets("the server's words win, and a kind can go without a photo", (
      tester,
    ) async {
      final app = await openKyc(
        tester,
        idNotStarted,
        pack: MockDatabase().countryPacks['NG']!.copyWith(
          acceptedIdTypes: const <String>['nin', 'work_card', 'nobody_knows'],
          idTypeDetails: const <String, IdTypeDetails>{
            'nin': IdTypeDetails(photoHint: 'Photograph the blue slip.'),
            'work_card': IdTypeDetails(
              label: 'Work card',
              numberLabel: 'Card number',
              numberHint: 'Eight digits on the back',
              keyboard: IdKeyboard.digits,
              needsPhoto: false,
            ),
          },
        ),
      );
      await openForm(tester);
      await tapOn(tester, idKind);
      expect(find.byType(MenuItemButton), findsNWidgets(2));
      await tester.tap(find.widgetWithText(MenuItemButton, l10n.idNin));
      await settle(tester);
      expect(find.text('Photograph the blue slip.'), findsOneWidget);
      expect(find.text(l10n.idPhotoNin), findsNothing);

      await chooseKind(tester, 'Work card');
      expect(find.text('Eight digits on the back'), findsOneWidget);
      expect(field(tester, 'Card number').keyboardType, TextInputType.number);
      expect(idPhoto, findsNothing);
      await enterInto(tester, 'Card number', '12345678');
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(pictures(app), isEmpty);
      expect(
        app.database.identityDocuments[app.behavior.currentUserId]!.idType,
        'work_card',
      );
      await app.dispose(tester);
    });
  });

  group('the country that issued it', () {
    testWidgets('is the own one, and any other can be searched for', (
      tester,
    ) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      await chooseKind(tester, l10n.idPassport);
      await tapOn(tester, changeCountry);
      final search = find.byKey(const ValueKey<String>('idCountry.search'));
      expect(find.text(l10n.idCountryTitle), findsOneWidget);
      await tester.enterText(search, 'zzz');
      await settle(tester);
      expect(find.text(l10n.idCountryNone), findsOneWidget);
      await tester.enterText(search, 'ivory');
      await settle(tester);
      expect(find.byType(ListTile), findsOneWidget);
      await tester.enterText(search, 'ghan');
      await settle(tester);
      await tester.tap(find.widgetWithText(ListTile, 'Ghana'));
      await settle(tester);
      expect(find.byType(IssuingCountryPage), findsNothing);
      expect(find.text(l10n.idIssuedBy('Ghana')), findsOneWidget);

      await enterInto(tester, l10n.idNumberPassport, 'g1234567');
      await takePhoto(tester);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      final sent = app.database.identityDocuments[app.behavior.currentUserId]!;
      expect(sent.issuingCountry, 'GH');
      expect(sent.issuingCountryGiven, isTrue);
      await app.dispose(tester);
    });

    testWidgets('is sent as it stands there, untouched too', (tester) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      await chooseKind(tester, l10n.idPassport);
      await tapOn(tester, changeCountry);
      await tester.enterText(
        find.byKey(const ValueKey<String>('idCountry.search')),
        'kenya',
      );
      await settle(tester);
      await tester.tap(find.widgetWithText(ListTile, 'Kenya'));
      await settle(tester);
      // Another ID begins at home again.
      await chooseKind(tester, l10n.idDriversLicence);
      expect(find.text(l10n.idIssuedBy('Nigeria')), findsOneWidget);
      await enterInto(tester, l10n.idNumberLicence, 'ABC12345DE67');
      await takePhoto(tester);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      final sent = app.database.identityDocuments[app.behavior.currentUserId]!;
      expect(sent.issuingCountry, 'NG');
      expect(sent.issuingCountryGiven, isTrue);
      await app.dispose(tester);
    });
  });

  group('the name and the birth date', () {
    testWidgets('are asked for while the server asks for them', (tester) async {
      final app = await openKyc(tester, idNotStarted, detailsAsked: true);
      await openForm(tester);
      expect(find.byType(STextField), findsNothing);
      await chooseKind(tester, l10n.idNin);
      expect(find.text(l10n.idAsPrinted), findsNWidgets(3));
      await enterInto(tester, l10n.idNumberNin, '12345678901');
      await takePhoto(tester);
      await tapOn(tester, idSend);
      expect(find.text(l10n.idNameRefused), findsNWidgets(2));
      expect(find.text(l10n.idBirthDateEmpty), findsOneWidget);
      expect(formsTaken(app), 0);

      await enterInto(tester, l10n.idFirstName, 'Adaeze');
      await enterInto(tester, l10n.idSurname, 'Okafor');
      await enterBirthDate(tester, '15', 'September', '1995');
      expect(find.text(l10n.idNameRefused), findsNothing);
      expect(find.text(l10n.idBirthDateEmpty), findsNothing);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      final details =
          app.database.identityDocuments[app.behavior.currentUserId]!.details!;
      expect(details.firstName, 'Adaeze');
      expect(details.lastName, 'Okafor');
      expect(details.dateOfBirth, DateTime(1995, DateTime.september, 15));
      await app.dispose(tester);
    });

    testWidgets('a date that there never was is said here, and not sent', (
      tester,
    ) async {
      final app = await openKyc(tester, idNotStarted, detailsAsked: true);
      await openForm(tester);
      await chooseKind(tester, l10n.idNin);
      await enterInto(tester, l10n.idNumberNin, '12345678901');
      await enterInto(tester, l10n.idFirstName, 'Adaeze');
      await enterInto(tester, l10n.idSurname, 'Okafor');
      await takePhoto(tester);
      for (final (String day, String month, String year, String says)
          in <(String, String, String, String)>[
            ('31', 'February', '1995', l10n.idBirthDateImpossible),
            ('15', 'February', '95', l10n.idBirthYearShort),
            ('', 'February', '1995', l10n.idBirthDateEmpty),
          ]) {
        await enterBirthDate(tester, day, month, year);
        await tapOn(tester, idSend);
        expect(find.text(says), findsOneWidget, reason: '$day $month $year');
      }
      expect(formsTaken(app), 0);
      expect(pictures(app), isEmpty);
      await enterBirthDate(tester, '28', 'February', '1995');
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      await app.dispose(tester);
    });

    testWidgets('are not there while it does not', (tester) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      await chooseKind(tester, l10n.idNin);
      expect(find.text(l10n.idFirstName), findsNothing);
      expect(birthDate, findsNothing);
      await app.dispose(tester);
    });

    testWidgets('come up when the server wants them after all', (tester) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      await chooseKind(tester, l10n.idNin);
      await enterInto(tester, l10n.idNumberNin, '12345678901');
      await takePhoto(tester);
      // Switched on while the form was open.
      app.behavior.idDetailsAsked = true;
      await tapOn(tester, idSend);
      expect(find.text(l10n.idNameRefused), findsOneWidget);
      await enterInto(tester, l10n.idFirstName, 'Adaeze');
      await enterInto(tester, l10n.idSurname, 'Okafor');

      // Too young: said at the date.
      await enterBirthDate(tester, '15', 'May', '${clock.now().year - 10}');
      await tapOn(tester, idSend);
      expect(find.text(l10n.idBirthDateRefused), findsOneWidget);
      await enterBirthDate(tester, '15', 'May', '1995');
      expect(find.text(l10n.idBirthDateRefused), findsNothing);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      // The one picture, however often the form was sent.
      expect(pictures(app), <int>[FakePicker.lengthOf(1)]);
      expect(formsTaken(app), 1);
      await app.dispose(tester);
    });
  });

  group('a wrong number', () {
    testWidgets('of too few digits is not sent at all', (tester) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      await chooseKind(tester, l10n.idNin);
      await tapOn(tester, idSend);
      expect(find.text(l10n.idNumberEmpty), findsOneWidget);
      expect(find.text(l10n.idPhotoNeeded), findsOneWidget);
      await enterInto(tester, l10n.idNumberNin, '1234567890');
      expect(find.text(l10n.idNumberEmpty), findsNothing);
      await takePhoto(tester);
      expect(find.text(l10n.idPhotoNeeded), findsNothing);
      await tapOn(tester, idSend);
      expect(
        find.text(l10n.idNumberElevenDigits(l10n.idNumberNin)),
        findsOneWidget,
      );
      expect(pictures(app), isEmpty);
      expect(formsTaken(app), 0);
      await app.dispose(tester);
    });

    testWidgets('of too few digits is called by its own name', (tester) async {
      final app = await openKyc(
        tester,
        idNotStarted,
        pack: MockDatabase().countryPacks['NG']!.copyWith(
          acceptedIdTypes: const <String>['nin', 'bvn'],
        ),
      );
      await openForm(tester);
      await chooseKind(tester, l10n.idBvn);
      await enterInto(tester, l10n.idNumberBvn, '1234567890');
      await tapOn(tester, idSend);
      expect(
        find.text(l10n.idNumberElevenDigits(l10n.idNumberBvn)),
        findsOneWidget,
      );
      await app.dispose(tester);
    });

    testWidgets('is said at the number, and the picture stays', (tester) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      await chooseKind(tester, l10n.idPassport);
      await enterInto(tester, l10n.idNumberPassport, '12');
      await takePhoto(tester);
      await tapOn(tester, idSend);
      expect(
        field(tester, l10n.idNumberPassport).decoration!.errorText,
        l10n.errIdNumberRefused,
      );
      expect(idPicture, findsOneWidget);

      await enterInto(tester, l10n.idNumberPassport, 'A12345678');
      expect(find.text(l10n.errIdNumberRefused), findsNothing);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(pictures(app), <int>[FakePicker.lengthOf(1)]);
      expect(formsTaken(app), 1);
      await app.dispose(tester);
    });

    testWidgets('that belongs to another account', (tester) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      await chooseKind(tester, l10n.idNin);
      await enterInto(tester, l10n.idNumberNin, '22222222222');
      await takePhoto(tester);
      await tapOn(tester, idSend);
      expect(find.text(l10n.errIdentityAlreadyRegistered), findsOneWidget);
      expect(field(tester, l10n.idNumberNin).controller!.text, '22222222222');
      expect(idPicture, findsOneWidget);
      await app.dispose(tester);
    });
  });

  group('a refusal', () {
    testWidgets(
      'stands at the answer the server names, and the page goes there',
      (tester) async {
        const small = Size(320, 640);
        late _RefusingKyc kyc;
        final app = await openKyc(
          tester,
          idNotStarted,
          detailsAsked: true,
          size: small,
          textScale: 2,
          overrides: [
            providerKycRepositoryProvider.overrideWith(
              (ref) => kyc = _RefusingKyc(
                ref.watch(mockDatabaseProvider),
                ref.watch(mockBehaviorProvider),
              ),
            ),
          ],
        );
        await openForm(tester);
        await chooseKind(tester, l10n.idPassport);
        await enterInto(tester, l10n.idNumberPassport, 'A12345678');
        await enterInto(tester, l10n.idFirstName, 'Adaeze');
        await enterInto(tester, l10n.idSurname, 'Okafor');
        await enterBirthDate(tester, '15', 'September', '1995');
        await takePhoto(tester);

        Finder textField(String label) => find.ancestor(
          of: find.text(label),
          matching: find.byType(STextField),
        );
        Finder around(Finder button) =>
            find.ancestor(of: button, matching: find.byType(Column)).first;
        for (final (answer, message, place)
            in <(IdentityField, String, Finder)>[
              (IdentityField.idType, l10n.idKindRefused, idKind),
              (
                IdentityField.issuingCountry,
                l10n.idCountryRefused,
                around(changeCountry),
              ),
              (
                IdentityField.idNumber,
                l10n.errIdNumberRefused,
                textField(l10n.idNumberPassport),
              ),
              (
                IdentityField.firstName,
                l10n.idNameRefused,
                textField(l10n.idFirstName),
              ),
              (
                IdentityField.lastName,
                l10n.idNameRefused,
                textField(l10n.idSurname),
              ),
              (IdentityField.dateOfBirth, l10n.idBirthDateRefused, birthDate),
              // The last one, because it takes the picture away.
              (IdentityField.photoPath, l10n.idPhotoRefused, around(idPhoto)),
            ]) {
          kyc.refuse = answer;
          await tapOn(tester, idSend);
          expect(find.text(message), findsOneWidget, reason: answer.wire);
          final said = find.descendant(of: place, matching: find.text(message));
          expect(said, findsOneWidget, reason: answer.wire);
          final at = tester.getRect(said);
          expect(
            at.top,
            greaterThanOrEqualTo(kToolbarHeight),
            reason: answer.wire,
          );
          expect(
            at.bottom,
            lessThanOrEqualTo(small.height),
            reason: answer.wire,
          );
        }
        expect(idPicture, findsNothing);
        expect(formsTaken(app), 0);
        await takePhoto(tester);
        await tapOn(tester, idSend);
        expect(idForm, findsNothing);
        expect(formsTaken(app), 1);
        await app.dispose(tester);
      },
    );
  });

  group('the picture', () {
    testWidgets('can be taken again, and only the last one is sent', (
      tester,
    ) async {
      final app = await openKyc(tester, idNotStarted);
      await openForm(tester);
      await chooseKind(tester, l10n.idNin);
      await enterInto(tester, l10n.idNumberNin, '12345678901');
      expect(kycButton(l10n.idPhotoAdd), findsOneWidget);
      await takePhoto(tester);
      expect(kycButton(l10n.idPhotoAdd), findsNothing);
      expect(kycButton(l10n.idPhotoAgain), findsOneWidget);
      expect(idPicture, findsOneWidget);
      await takePhoto(tester);
      expect(pictures(app), isEmpty);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(pictures(app), <int>[FakePicker.lengthOf(2)]);
      await app.dispose(tester);
    });

    testWidgets('goes up again when it never got there', (tester) async {
      late _LossyStore store;
      final app = await openKyc(
        tester,
        idNotStarted,
        overrides: [
          mediaUploadRepositoryProvider.overrideWith(
            (ref) => store = _LossyStore(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
        ],
      );
      app.container.read(mediaUploadRepositoryProvider);
      await openForm(tester);
      await chooseKind(tester, l10n.idNin);
      await enterInto(tester, l10n.idNumberNin, '12345678901');
      await takePhoto(tester);
      store.loseNext = true;
      await tapOn(tester, idSend);
      expect(find.text(l10n.errUploadMissing), findsOneWidget);
      expect(idPicture, findsOneWidget);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(pictures(app), <int>[FakePicker.lengthOf(1)]);
      await app.dispose(tester);
    });

    testWidgets('is asked for when the one on file turns out to be none', (
      tester,
    ) async {
      final app = await openKyc(
        tester,
        idHalves(KycStepStatus.rejected, KycStepStatus.inReview),
        prepare: (app) =>
            app.database.idPhotoFiles[app.behavior.currentUserId] = null,
      );
      await openForm(tester);
      expect(idPhoto, findsNothing);
      await chooseKind(tester, l10n.idNin);
      expect(idPhoto, findsNothing);
      await enterInto(tester, l10n.idNumberNin, '12345678901');
      await tapOn(tester, idSend);
      expect(find.text(l10n.idPhotoNeeded), findsOneWidget);
      await takePhoto(tester);
      expect(find.text(l10n.idPhotoNeeded), findsNothing);
      expect(field(tester, l10n.idNumberNin).controller!.text, '12345678901');
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(statusOf(app, KycStepKind.governmentId), KycStepStatus.inReview);
      await app.dispose(tester);
    });
  });

  group('one half refused', () {
    testWidgets('the number: the photo stays, and the kind is asked again', (
      tester,
    ) async {
      final app = await openKyc(
        tester,
        idHalves(
          KycStepStatus.rejected,
          KycStepStatus.inReview,
          numberReason: 'kycRejectMismatch',
        ),
        overall: KycStepStatus.rejected,
      );
      await openForm(tester);
      expect(find.text(l10n.idOnlyNumberRefused), findsOneWidget);
      expect(find.text(l10n.kycRejectMismatch), findsOneWidget);
      expect(find.text(l10n.idKindOnPhoto), findsOneWidget);
      await chooseKind(tester, l10n.idNin);
      expect(idPhoto, findsNothing);
      await enterInto(tester, l10n.idNumberNin, '12345678901');
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(pictures(app), isEmpty);
      expect(statusOf(app, KycStepKind.governmentId), KycStepStatus.inReview);
      await app.dispose(tester);
    });

    for (final (String reason, String Function(AppLocalizations) says)
        in <(String, String Function(AppLocalizations))>[
          ('kycRejectDocUnreadable', (t) => t.kycRejectDocUnreadable),
          ('kycRejectDocExpired', (t) => t.kycRejectDocExpired),
        ]) {
      testWidgets('the number, and the reason asks for a new photo: there is a '
          'place for one ($reason)', (tester) async {
        final app = await openKyc(
          tester,
          idHalves(
            KycStepStatus.rejected,
            KycStepStatus.inReview,
            numberReason: reason,
          ),
          overall: KycStepStatus.rejected,
        );
        await openForm(tester);
        expect(find.text(says(l10n)), findsOneWidget);
        // That would not be true.
        expect(find.text(l10n.idOnlyNumberRefused), findsNothing);
        await chooseKind(tester, l10n.idNin);
        await enterInto(tester, l10n.idNumberNin, '12345678901');
        await tapOn(tester, idSend);
        expect(find.text(l10n.idPhotoNeeded), findsOneWidget);
        await takePhoto(tester);
        await tapOn(tester, idSend);
        expect(idForm, findsNothing);
        expect(pictures(app), <int>[FakePicker.lengthOf(1)]);
        expect(statusOf(app, KycStepKind.governmentId), KycStepStatus.inReview);
        expect(
          statusOf(app, KycStepKind.idDocumentCapture),
          KycStepStatus.inReview,
        );
        await app.dispose(tester);
      });
    }

    testWidgets('the photo, because the ID ran out: the next one can be of '
        'another kind and has a number of its own', (tester) async {
      final app = await openKyc(
        tester,
        idHalves(
          KycStepStatus.inReview,
          KycStepStatus.rejected,
          idType: 'passport',
          photoReason: 'kycRejectDocExpired',
        ),
        overall: KycStepStatus.rejected,
      );
      await openForm(tester);
      expect(find.text(l10n.kycRejectDocExpired), findsOneWidget);
      expect(find.text(l10n.idOnlyPhotoRefused), findsNothing);
      expect(find.text(l10n.idNewNumberHelp), findsNothing);
      // It starts with the kind it was, and that can be changed.
      expect(find.text(l10n.idNumberPassport), findsOneWidget);
      await chooseKind(tester, l10n.idNin);
      await enterInto(tester, l10n.idNumberNin, '12345678901');
      await takePhoto(tester);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      final sent = app.database.identityDocuments[app.behavior.currentUserId]!;
      expect(sent.idType, 'nin');
      expect(sent.number, '12345678901');
      await app.dispose(tester);
    });

    void standing(TestApp app, VerificationStatus status) {
      final me = app.behavior.currentUserId;
      app.database.users[me] = app.database.users[me]!.copyWith(
        providerVerification: status,
      );
    }

    // Somebody who was approved before may still be in provider mode.
    for (final where in UserMode.values) {
      testWidgets('the photo of an approved number, because the ID ran out: a '
          'new number goes over Help & support first (${where.name} mode)', (
        tester,
      ) async {
        final app = await openKyc(
          tester,
          idHalves(
            KycStepStatus.verified,
            KycStepStatus.rejected,
            idType: 'passport',
            photoReason: 'kycRejectDocExpired',
          ),
          overall: KycStepStatus.rejected,
          prepare: (app) => standing(app, VerificationStatus.verified),
        );
        if (where == UserMode.provider) {
          await app.run(
            tester,
            () => app.container
                .read(modeControllerProvider.notifier)
                .switchMode(where),
          );
        }
        standing(app, VerificationStatus.rejected);
        await app.run(
          tester,
          () => app.container.read(providerStandingProvider).refresh(),
        );
        expect(app.container.read(modeControllerProvider), where);
        await openForm(tester);
        expect(find.text(l10n.idNewNumberHelp), findsOneWidget);
        expect(find.byType(STextField), findsNothing);
        await takePhoto(tester);
        await tapOn(tester, find.byKey(const ValueKey<String>('id.support')));
        expect(find.byType(SupportPage), findsOneWidget);
        expect(
          app.container.read(routerProvider).state.matchedLocation,
          AppRoutes.customerSupport,
        );
        await tester.binding.handlePopRoute();
        await settle(tester);

        // Nothing was lost on the way there, and the same number is still fine.
        expect(idForm, findsOneWidget);
        expect(idPicture, findsOneWidget);
        await tapOn(tester, idSend);
        expect(idForm, findsNothing);
        expect(statusOf(app, KycStepKind.governmentId), KycStepStatus.verified);
        expect(
          statusOf(app, KycStepKind.idDocumentCapture),
          KycStepStatus.inReview,
        );
        await app.dispose(tester);
      });
    }

    testWidgets('the photo of an approved number, for another reason: nothing '
        'is said about a new number', (tester) async {
      final app = await openKyc(
        tester,
        idHalves(
          KycStepStatus.verified,
          KycStepStatus.rejected,
          photoReason: 'kycRejectDocUnreadable',
        ),
        overall: KycStepStatus.rejected,
      );
      await openForm(tester);
      expect(find.text(l10n.kycRejectDocUnreadable), findsOneWidget);
      expect(find.text(l10n.idNewNumberHelp), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('the photo: the number stays, and only the photo is sent', (
      tester,
    ) async {
      final app = await openKyc(
        tester,
        idHalves(
          KycStepStatus.inReview,
          KycStepStatus.rejected,
          photoReason: 'kycRejectDocUnreadable',
        ),
        overall: KycStepStatus.rejected,
      );
      await openForm(tester);
      expect(find.text(l10n.idOnlyPhotoRefused), findsOneWidget);
      expect(find.text(l10n.kycRejectDocUnreadable), findsOneWidget);
      expect(find.text(l10n.idNin), findsOneWidget);
      expect(idKind, findsNothing);
      expect(find.byType(STextField), findsNothing);
      await tapOn(tester, idSend);
      expect(find.text(l10n.idPhotoNeeded), findsOneWidget);
      await takePhoto(tester);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(pictures(app), hasLength(1));
      // No whole form, of which the server takes ten a day.
      expect(formsTaken(app), 0);
      expect(
        statusOf(app, KycStepKind.idDocumentCapture),
        KycStepStatus.inReview,
      );
      await app.dispose(tester);
    });

    testWidgets('and the person has another ID by now', (tester) async {
      final app = await openKyc(
        tester,
        idHalves(KycStepStatus.inReview, KycStepStatus.rejected),
        overall: KycStepStatus.rejected,
      );
      await openForm(tester);
      await tapOn(tester, useAnother);
      expect(useAnother, findsNothing);
      expect(find.text(l10n.idOnlyPhotoRefused), findsNothing);
      await chooseKind(tester, l10n.idPassport);
      await enterInto(tester, l10n.idNumberPassport, 'A12345678');
      await takePhoto(tester);
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(
        app.database.identityDocuments[app.behavior.currentUserId]!.idType,
        'passport',
      );
      expect(formsTaken(app), 1);
      await app.dispose(tester);
    });
  });

  group('an ID that is half there', () {
    testWidgets('of a kind the country does not offer any more', (
      tester,
    ) async {
      for (final (String kind, String label) in <(String, String)>[
        ('bvn', l10n.idBvn),
        ('voters_card', l10n.idVotersCard),
      ]) {
        final app = await openKyc(
          tester,
          idHalves(
            KycStepStatus.inProgress,
            KycStepStatus.notStarted,
            idType: kind,
          ),
        );
        await openForm(tester);
        expect(find.text(l10n.idPhotoMissingBody), findsOneWidget);
        expect(find.text(label), findsOneWidget);
        expect(idKind, findsNothing);
        await takePhoto(tester);
        await tapOn(tester, idSend);
        expect(idForm, findsNothing);
        expect(statusOf(app, KycStepKind.governmentId), KycStepStatus.inReview);
        await app.dispose(tester);
      }
    });

    testWidgets('and of which the server does not name the kind', (
      tester,
    ) async {
      final app = await openKyc(
        tester,
        idHalves(
          KycStepStatus.inReview,
          KycStepStatus.notStarted,
          idType: null,
        ),
      );
      await openForm(tester);
      expect(idKind, findsNothing);
      expect(find.text(l10n.idKindLabel), findsNothing);
      expect(find.text(l10n.idPhotoOther), findsOneWidget);
      expect(idPhoto, findsOneWidget);
      await app.dispose(tester);
    });

    testWidgets('and only its number is missing', (tester) async {
      final app = await openKyc(
        tester,
        idHalves(KycStepStatus.notStarted, KycStepStatus.inReview),
      );
      await openForm(tester);
      expect(find.text(l10n.idNumberMissingBody), findsOneWidget);
      expect(find.text(l10n.idKindOnPhoto), findsOneWidget);
      await app.dispose(tester);
    });
  });

  group('on the way', () {
    Future<TestApp> filled(
      WidgetTester tester, {
      List<Override> overrides = const <Override>[],
    }) async {
      final app = await openKyc(tester, idNotStarted, overrides: overrides);
      await openForm(tester);
      await chooseKind(tester, l10n.idNin);
      await enterInto(tester, l10n.idNumberNin, '12345678901');
      await takePhoto(tester);
      await reveal(tester, idSend);
      return app;
    }

    const step = Duration(seconds: 1);

    testWidgets('it says what it is doing, and nothing can be changed', (
      tester,
    ) async {
      final app = await filled(tester);
      app.behavior.latency = step;
      await tester.tap(idSend);
      await tester.pump();
      expect(find.text(l10n.idUploading), findsOneWidget);
      expect(tester.widget<SButton>(idSend).loading, isTrue);
      expect(field(tester, l10n.idNumberNin).enabled, isFalse);
      expect(tester.widget<SButton>(idPhoto).onPressed, isNull);
      await tester.pump(step);
      expect(find.text(l10n.idUploading), findsNothing);
      expect(find.text(l10n.idSending), findsOneWidget);
      await tester.pump(step);
      app.behavior.latency = Duration.zero;
      await settle(tester);
      expect(idForm, findsNothing);
      await app.dispose(tester);
    });

    testWidgets('an answer that got lost is asked for again, and the form '
        'counts once', (tester) async {
      final app = await filled(tester);
      app.behavior.loseNextAnswer = true;
      await tapOn(tester, idSend);
      expect(app.behavior.loseNextAnswer, isFalse);
      expect(idForm, findsNothing);
      expect(find.text(l10n.verificationPending), findsOneWidget);
      expect(formsTaken(app), 1);
      expect(pictures(app), hasLength(1));
      await app.dispose(tester);
    });

    testWidgets('a repeat after a lost answer sends nothing twice', (
      tester,
    ) async {
      final app = await filled(tester);
      app.behavior
        ..latency = step
        ..loseNextAnswer = true;
      await tester.tap(idSend);
      await tester.pump();
      await tester.pump(step); // the picture is there
      await tester.pump(step); // the form too, but not its answer
      expect(app.behavior.loseNextAnswer, isFalse);
      expect(formsTaken(app), 1);
      app.behavior.offline = true; // and nobody can be asked
      await tester.pump(step);
      app.behavior.latency = Duration.zero;
      await settle(tester);
      expect(idForm, findsOneWidget);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      expect(field(tester, l10n.idNumberNin).controller!.text, '12345678901');
      expect(idPicture, findsOneWidget);

      app.behavior.offline = false;
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(formsTaken(app), 1);
      expect(pictures(app), hasLength(1));
      expect(statusOf(app, KycStepKind.governmentId), KycStepStatus.inReview);
      await app.dispose(tester);
    });

    testWidgets('no connection: all of it is still there', (tester) async {
      final app = await filled(tester);
      app.behavior.offline = true;
      await tapOn(tester, idSend);
      expect(find.text(l10n.errNetwork), findsOneWidget);
      expect(field(tester, l10n.idNumberNin).controller!.text, '12345678901');
      expect(idPicture, findsOneWidget);
      app.behavior.offline = false;
      await tapOn(tester, idSend);
      expect(idForm, findsNothing);
      expect(formsTaken(app), 1);
      await app.dispose(tester);
    });

    testWidgets('too often in one day', (tester) async {
      final app = await filled(tester);
      final now = clock.now().toUtc();
      for (final day in <DateTime>[now, now.add(const Duration(days: 1))]) {
        final date = day.toIso8601String().substring(0, 10);
        app.database.idFormsTaken['${app.behavior.currentUserId} $date'] = 10;
      }
      await tapOn(tester, idSend);
      expect(find.text(l10n.idTooOften), findsOneWidget);
      expect(find.text(l10n.errOtpRateLimited), findsNothing);
      await app.dispose(tester);
    });

    testWidgets('it arrives also when the form is left', (tester) async {
      final app = await filled(
        tester,
        overrides: [
          providerKycRepositoryProvider.overrideWith(
            (ref) => _QuietList(
              ref.watch(mockDatabaseProvider),
              ref.watch(mockBehaviorProvider),
            ),
          ),
        ],
      );
      app.behavior.latency = const Duration(seconds: 30);
      await tester.tap(idSend);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(idForm, findsNothing);
      // The list says it is on its way, and opens no second form.
      expect(
        find.descendant(of: idTile, matching: find.text(l10n.idUploading)),
        findsOneWidget,
      );
      expect(tester.widget<SButton>(kycNext).loading, isTrue);
      await tapOn(tester, idTile);
      expect(idForm, findsNothing);

      await tester.pump(const Duration(seconds: 30));
      await settle(tester);
      expect(
        find.descendant(of: idTile, matching: find.text(l10n.idSending)),
        findsOneWidget,
      );
      app.behavior.latency = Duration.zero;
      await tester.pump(const Duration(seconds: 30));
      await settle(tester);
      expect(
        find.descendant(
          of: idTile,
          matching: find.text(l10n.verificationPending),
        ),
        findsOneWidget,
      );
      expect(kycNext, findsNothing);
      expect(formsTaken(app), 1);
      expect(kycOf(app).submittedForReviewAt, isNotNull);
      await app.dispose(tester);
    });

    testWidgets('and says so where the person is when it does not', (
      tester,
    ) async {
      final app = await filled(tester);
      app.behavior.latency = const Duration(seconds: 10);
      await tester.tap(idSend);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await settle(tester);
      app.behavior.offline = true;
      await tester.pump(const Duration(seconds: 10));
      await settle(tester);
      expect(find.text(l10n.idNotSent), findsOneWidget);
      expect(tester.widget<SButton>(kycNext).loading, isFalse);
      expect(kycButton(l10n.idActionStart), findsOneWidget);
      await app.dispose(tester);
    });

    for (final bool left in <bool>[false, true]) {
      testWidgets('a number approved meanwhile: the list says where it stands'
          '${left ? ', also when the form was left' : ''}', (tester) async {
        final app = await filled(
          tester,
          overrides: [
            providerKycRepositoryProvider.overrideWith(
              (ref) => _QuietList(
                ref.watch(mockDatabaseProvider),
                ref.watch(mockBehaviorProvider),
              ),
            ),
          ],
        );
        // Sent from another phone, and looked at, while this form was open.
        final id = app.behavior.currentUserId;
        app.database.kycProfiles[id] = kycOf(app).copyWith(
          steps: idHalves(
            KycStepStatus.verified,
            KycStepStatus.rejected,
            photoReason: 'kycRejectDocUnreadable',
          ),
        );
        app.behavior.latency = const Duration(seconds: 10);
        await tester.tap(idSend);
        await tester.pump();
        if (left) {
          await tester.binding.handlePopRoute();
          await settle(tester);
          expect(idForm, findsNothing);
        }
        await tester.pump(const Duration(seconds: 10));
        app.behavior.latency = Duration.zero;
        await tester.pump(const Duration(seconds: 10));
        await settle(tester);
        expect(idForm, findsNothing);
        expect(find.text(l10n.idCheckedMeanwhile), findsOneWidget);
        expect(find.text(l10n.errKycStepInvalid), findsNothing);
        expect(find.text(l10n.idNotSent), findsNothing);
        expect(
          find.descendant(
            of: idTile,
            matching: find.text(l10n.kycRejectDocUnreadable),
          ),
          findsOneWidget,
        );
        expect(kycButton(l10n.idActionAgain), findsOneWidget);
        expect(formsTaken(app), 0);
        await app.dispose(tester);
      });
    }

    testWidgets('a turned screen keeps what was typed', (tester) async {
      final app = await filled(tester);
      tester.view.physicalSize = Size(kPhoneSize.height, kPhoneSize.width);
      await settle(tester);
      await reveal(tester, find.text(l10n.idNumberNin));
      expect(field(tester, l10n.idNumberNin).controller!.text, '12345678901');
      expect(idPicture, findsOneWidget);
      await app.dispose(tester);
    });
  });

  group('who sees it', () {
    testWidgets('no screenshot, and the way to the privacy page', (
      tester,
    ) async {
      final opened = <String>[];
      final app = await openKyc(
        tester,
        idNotStarted,
        overrides: [
          externalUrlProvider.overrideWithValue((String url) async {
            opened.add(url);
            return true;
          }),
        ],
      );
      await openForm(tester);
      expect(
        find.ancestor(of: idForm, matching: find.byType(SecureScreen)),
        findsOneWidget,
      );
      expect(find.text(l10n.idWhoSees), findsOneWidget);
      await tapOn(tester, find.byKey(const ValueKey<String>('id.privacy')));
      expect(opened, <String>[
        app.container.read(appConfigProvider).privacyPolicyUrl,
      ]);
      await app.dispose(tester);
    });

    testWidgets('a screen reader hears what each answer is', (tester) async {
      final semantics = tester.ensureSemantics();
      final app = await openKyc(tester, idNotStarted, detailsAsked: true);
      await openForm(tester);
      expect(find.semantics.byLabel(l10n.idKindLabel), findsOne);
      await chooseKind(tester, l10n.idPassport);
      for (final label in <String>[
        l10n.idNumberPassport,
        l10n.idFirstName,
        l10n.idSurname,
        '${l10n.idBirthDate}: ${l10n.idBirthDay}',
        '${l10n.idBirthDate}: ${l10n.idBirthMonth}',
        '${l10n.idBirthDate}: ${l10n.idBirthYear}',
      ]) {
        expect(
          find.semantics.byLabel(RegExp('^${RegExp.escape(label)}')),
          findsOne,
          reason: label,
        );
      }
      await takePhoto(tester);
      // It has no size here: decoding it is real work, which takes real time.
      expect(tester.widget<Image>(idPicture).semanticLabel, l10n.idPhotoTaken);
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await app.dispose(tester);
      semantics.dispose();
    });
  });

  group('small screens and large text', () {
    for (final (Size size, double scale, ThemeMode theme)
        in <(Size, double, ThemeMode)>[
          (const Size(320, 640), 1, ThemeMode.light),
          (const Size(320, 640), 2, ThemeMode.dark),
          (const Size(390, 844), 1, ThemeMode.dark),
          (const Size(390, 844), 2, ThemeMode.light),
        ]) {
      testWidgets(
        '${size.width.round()} points, text at ${(scale * 100).round()} percent, '
        '${theme.name}, with the keyboard open',
        (tester) async {
          final app = await openKyc(
            tester,
            idHalves(
              KycStepStatus.rejected,
              KycStepStatus.rejected,
              numberReason: 'kycRejectMismatch',
              photoReason: 'kycRejectDocUnreadable',
            ),
            overall: KycStepStatus.rejected,
            detailsAsked: true,
            size: size,
            textScale: scale,
            themeMode: theme,
            pack: kMockRwandaPack,
          );
          await openForm(tester);
          await chooseKind(tester, l10n.idResidentId);
          await chooseKind(tester, l10n.idPassport);
          await takePhoto(tester);
          await tapOn(tester, idSend);
          expect(find.text(l10n.idNumberEmpty), findsOneWidget);

          const keyboard = 300.0;
          tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
          await settle(tester);
          for (final label in <String>[
            l10n.idNumberPassport,
            l10n.idFirstName,
            l10n.idSurname,
          ]) {
            await enterInto(tester, label, 'Uwimana');
            final typed = find.widgetWithText(TextField, 'Uwimana').last;
            expect(
              tester.getRect(typed).bottom,
              lessThanOrEqualTo(size.height - keyboard),
              reason: label,
            );
          }
          // Everything can be reached above the keyboard.
          for (final place in <Finder>[
            birthDay,
            birthMonth,
            birthYear,
            idPhoto,
            idSend,
          ]) {
            await reveal(tester, place);
            final at = tester.getRect(place);
            expect(at.bottom, lessThanOrEqualTo(size.height - keyboard));
            expect(at.left, greaterThanOrEqualTo(0));
            expect(at.right, lessThanOrEqualTo(size.width));
          }
          tester.view.resetViewInsets();
          await settle(tester);
          await tapOn(tester, changeCountry);
          expect(find.byType(IssuingCountryPage), findsOneWidget);
          await app.dispose(tester);
        },
      );
    }
  });
}

/// A list that answers when it is asked and says nothing by itself, as the
/// server's does between two readings.
class _QuietList extends MockProviderKycRepository {
  _QuietList(super.db, super.behavior);

  @override
  Stream<ProviderKycProfile> watchKycProfile() =>
      Stream<ProviderKycProfile>.fromFuture(getKycProfile());
}

/// A server that turns the next form away for one of its answers.
class _RefusingKyc extends MockProviderKycRepository {
  _RefusingKyc(super.db, super.behavior);

  IdentityField? refuse;

  @override
  Future<ProviderKycProfile> submitIdentity(
    IdentityInput input, {
    required String idempotencyKey,
  }) async {
    final answer = refuse;
    refuse = null;
    if (answer != null) {
      throw AppError(ErrorCodes.invalidArgument, details: answer.wire);
    }
    return super.submitIdentity(input, idempotencyKey: idempotencyKey);
  }
}

/// A store that says a picture has arrived and does not have it.
class _LossyStore extends MockMediaUploadRepository {
  _LossyStore(super.db, super.behavior);

  bool loseNext = false;

  @override
  Future<String> upload({
    required UploadBucket bucket,
    required List<int> bytes,
    required String contentType,
    String? requestId,
    String? objectName,
  }) async {
    final path = await super.upload(
      bucket: bucket,
      bytes: bytes,
      contentType: contentType,
      requestId: requestId,
      objectName: objectName,
    );
    if (loseNext) {
      loseNext = false;
      db.uploadedObjects.remove(path);
    }
    return path;
  }
}
