import 'package:test/test.dart';
import 'package:tokenbar_core/tokenbar_core.dart';

void main() {
  test('zai package parser keeps active bundles only', () {
    final packages = parseZaiPackages({
      'rows': [
        {
          'id': 1,
          'tokenNo': 'bundle_1',
          'resourcePackageName': 'active',
          'status': 'EFFECTIVE',
          'displayStatus': 'ACTIVE',
          'tokensMagnitude': 5000000,
          'availableBalance': 2324340,
          'expirationTime': '2027-01-21T21:58:55',
        },
        {
          'id': 2,
          'tokenNo': 'bundle_2',
          'resourcePackageName': 'expired',
          'status': 'EXPIRED',
          'displayStatus': 'INACTIVE',
          'tokensMagnitude': 5000000,
          'availableBalance': 0,
        },
        {'resourcePackageName': 'no id'},
      ],
    });
    expect(packages.length, 1);
    expect(packages.single.id, 'bundle_1');
    expect(packages.single.remaining, 2324340);
    expect(packages.single.total, 5000000);
    expect(packages.single.expiresAt, DateTime.utc(2027, 1, 21, 13, 58, 55));
  });
}
