import 'package:flutter/material.dart';

import '../../../constants/style.dart';
import '../../../ui/device.dart';

const _countries = [
  (name: 'Austria', code: 'AT'),
  (name: 'Belgium', code: 'BE'),
  (name: 'Bulgaria', code: 'BG'),
  (name: 'Croatia', code: 'HR'),
  (name: 'Cyprus', code: 'CY'),
  (name: 'Czechia', code: 'CZ'),
  (name: 'Denmark', code: 'DK'),
  (name: 'Estonia', code: 'EE'),
  (name: 'Finland', code: 'FI'),
  (name: 'France', code: 'FR'),
  (name: 'Germany', code: 'DE'),
  (name: 'Greece', code: 'GR'),
  (name: 'Hungary', code: 'HU'),
  (name: 'Iceland', code: 'IS'),
  (name: 'Ireland', code: 'IE'),
  (name: 'Italy', code: 'IT'),
  (name: 'Latvia', code: 'LV'),
  (name: 'Liechtenstein', code: 'LI'),
  (name: 'Lithuania', code: 'LT'),
  (name: 'Luxembourg', code: 'LU'),
  (name: 'Malta', code: 'MT'),
  (name: 'Netherlands', code: 'NL'),
  (name: 'Norway', code: 'NO'),
  (name: 'Poland', code: 'PL'),
  (name: 'Portugal', code: 'PT'),
  (name: 'Romania', code: 'RO'),
  (name: 'Slovakia', code: 'SK'),
  (name: 'Slovenia', code: 'SI'),
  (name: 'Spain', code: 'ES'),
  (name: 'Sweden', code: 'SE'),
];

/// Bottom sheet content: pick the country of the bank to connect.
class CountrySelector extends StatelessWidget {
  const CountrySelector({
    required this.scrollController,
    required this.onSelected,
    this.supportedCountries = const [],
    super.key,
  });

  final List<String> supportedCountries;
  final ScrollController scrollController;
  final void Function(String countryCode) onSelected;

  @override
  Widget build(BuildContext context) {
    final countries = _countries
        .where((country) => supportedCountries.contains(country.code))
        .toList();
    return Container(
      color: Theme.of(context).colorScheme.primaryContainer,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppBar(title: const Text("Country")),
          Expanded(
            child: SingleChildScrollView(
              controller: scrollController,
              child: Container(
                color: Theme.of(context).colorScheme.surface,
                child: ListView.separated(
                  itemCount: countries.length,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  separatorBuilder: (context, index) =>
                      const Divider(height: 1, color: grey1),
                  itemBuilder: (context, i) {
                    final country = countries[i];
                    return ListTile(
                      onTap: () {
                        Navigator.pop(context);
                        onSelected(country.code);
                      },
                      leading: Image.asset(
                        'assets/images/bank_flags/${country.code.toLowerCase()}.png',
                        width: 30,
                        height: 22,
                        fit: BoxFit.contain,
                        excludeFromSemantics: true,
                      ),
                      title: Text(country.name),
                      trailing: Text(
                        country.code,
                        style: Theme.of(context).textTheme.labelLarge!.copyWith(
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
          const SizedBox(height: Sizes.sm),
        ],
      ),
    );
  }
}
