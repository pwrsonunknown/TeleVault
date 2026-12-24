import 'package:flutter_test/flutter_test.dart';
import 'package:televault/theme/design_tokens.dart';

void main() {
  test('TeleVaultTokens exposes valid PC Manager spacing and radii', () {
    expect(TeleVaultTokens.navRailWidth, 228);
    expect(TeleVaultTokens.radiusLg, 12);
    expect(TeleVaultPalette.light.brandPrimary, isNotNull);
    expect(TeleVaultPalette.dark.brandPrimary, isNotNull);
  });
}
