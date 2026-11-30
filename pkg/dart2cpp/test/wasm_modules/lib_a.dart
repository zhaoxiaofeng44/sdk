class Animal {
  final String name;
  Animal(this.name);
  String speak() => name;
}

int helperA(int x) => x + 1;

int boom(int x) {
  if (x > 0) throw StateError('nope');
  return x;
}
