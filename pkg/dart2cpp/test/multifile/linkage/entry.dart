import 'lib_a.dart';
import 'lib_b.dart';

void main() {
  print(identityValue<int>(readDerived()));
  print('initCalls=$initCalls');
  print('counts=${First.count}/${Second.count}/${GenericBox.count}');

  First.count++;
  Second.count++;
  GenericBox.count++;
  print('updated=${First.count}/${Second.count}/${GenericBox.count}');
}
