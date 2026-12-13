import 'bank_account.dart';

class BankAccountLink {
  final String uid;
  final Set<String> identificationHashes;
  final String? primaryIdentificationHash;
  final String? iban;
  final BankAccount? newAccount;
  final String? currency;

  const BankAccountLink({
    required this.uid,
    required this.identificationHashes,
    this.primaryIdentificationHash,
    this.iban,
    this.newAccount,
    this.currency,
  });
}
