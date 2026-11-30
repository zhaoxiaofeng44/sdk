import 'lib_a.dart';
import 'lib_b.dart';

void main() {
  print(helperB(20));
  print(Animal('ok').speak());
  try {
    boom(1);
    print('miss');
  } on StateError {
    print('caught');
  }
}
