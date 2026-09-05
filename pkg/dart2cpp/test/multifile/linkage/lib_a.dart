int initCalls = 0;

int _initBase() {
  initCalls++;
  return 40;
}

final int baseValue = _initBase();

T identityValue<T>(T value) => value;

class First {
  static int count = 3;
}

class GenericBox<T> {
  static int count = 7;
}
