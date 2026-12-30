/// A display hint, never a replacement for a message id. A lost, retried or
/// deleted photo must not renumber the other items in a batch.
class PhotoGroup {
  const PhotoGroup(this.id, this.index, this.count);
  static const minimum = 3;
  static final _id = RegExp(r'^[0-9a-f]{32}$');
  final String id;
  final int index, count;

  Map<String, Object> toMap() => {'id': id, 'index': index, 'count': count};

  static PhotoGroup? parse(Object? value) {
    if (value case {'id': String id, 'index': int index, 'count': int count}) {
      if (_id.hasMatch(id) && count >= minimum && index >= 0 && index < count) {
        return PhotoGroup(id, index, count);
      }
    }
    return null;
  }
}
