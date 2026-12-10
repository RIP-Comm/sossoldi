class BankAuthorizationContext {
  final String providerId;
  final String applicationId;
  final String redirectUri;
  final String? credentialFingerprint;

  const BankAuthorizationContext({
    required this.providerId,
    required this.applicationId,
    required this.redirectUri,
    this.credentialFingerprint,
  });
}

typedef BankAuthorizationContextReader =
    Future<BankAuthorizationContext> Function();
