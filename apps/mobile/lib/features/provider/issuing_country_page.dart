import 'package:flutter/material.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';

/// Every country that issues a passport or a driver's licence, with a search
/// field above. Answers with the two letters of the one that was chosen.
class IssuingCountryPage extends StatefulWidget {
  const IssuingCountryPage({this.selected, super.key});

  /// The two letters of the country that stands in the form.
  final String? selected;

  static Future<String?> open(BuildContext context, {String? selected}) =>
      Navigator.of(context).push<String>(
        MaterialPageRoute<String>(
          builder: (BuildContext context) =>
              IssuingCountryPage(selected: selected),
        ),
      );

  @override
  State<IssuingCountryPage> createState() => _IssuingCountryPageState();
}

class _IssuingCountryPageState extends State<IssuingCountryPage> {
  String _typed = '';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final found = <IssuingCountry>[
      for (final country in issuingCountries)
        if (country.matches(_typed)) country,
    ];
    return Scaffold(
      appBar: AppBar(title: Text(l10n.idCountryTitle)),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                SSpacing.lg,
                SSpacing.lg,
                SSpacing.lg,
                SSpacing.sm,
              ),
              child: TextField(
                key: const ValueKey<String>('idCountry.search'),
                autocorrect: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: l10n.idCountrySearch,
                  hintMaxLines: 2,
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: (String typed) => setState(() => _typed = typed),
              ),
            ),
            Expanded(
              child: found.isEmpty
                  ? SingleChildScrollView(
                      child: SEmptyState(
                        icon: Icons.public_off_outlined,
                        title: l10n.idCountryNone,
                      ),
                    )
                  : ListView.builder(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: found.length,
                      itemBuilder: (BuildContext context, int index) {
                        final country = found[index];
                        final chosen = country.code == widget.selected;
                        return ListTile(
                          title: Text(country.name),
                          selected: chosen,
                          trailing: chosen ? const Icon(Icons.check) : null,
                          onTap: () => Navigator.of(context).pop(country.code),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
