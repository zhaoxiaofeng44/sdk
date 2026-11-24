/// 原生字节块。
///
/// 和 [List<int>] 分开：传给库时是一段 uint8，返回时按字节读回。
/// 字符串不走这个类型，绑定层把字符串编成 UTF-8 字节再传。
class Bytes {
  Bytes(this.data);

  final List<int> data;
}
