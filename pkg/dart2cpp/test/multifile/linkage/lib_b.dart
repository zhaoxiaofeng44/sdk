import 'lib_a.dart';

final int derivedValue = baseValue + 2;

class Second {
  static int count = First.count + 4;
}

int readDerived() => derivedValue;
