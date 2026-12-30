part of 'library.dart';

enum MemberDelivery { queued, delivered, read, failed, cancelled, left }

/// The audience is fixed at send time. A join never backfills old messages,
/// and a slow or offline member has no effect on another member's queue.
class GroupDelivery {
  GroupDelivery(this.author, this.authorName, Iterable<String> audience)
    : recipients = {for (final id in audience) id: MemberDelivery.queued};
  final String author, authorName;
  final Map<String, MemberDelivery> recipients;

  GroupDelivery.from(Map<String, Object?> data)
    : author = data['author'] as String,
      authorName = data['name'] as String,
      recipients = (data['recipients'] as Map<String, Object?>).map(
        (k, v) => MapEntry(k, MemberDelivery.values.byName(v as String)),
      );

  Map<String, Object?> toMap() => {
    'author': author,
    'name': authorName,
    'recipients': recipients.map((key, value) => MapEntry(key, value.name)),
  };

  int get total =>
      recipients.values.where((v) => v != MemberDelivery.left).length;
  int get delivered => recipients.values
      .where((v) => v == MemberDelivery.delivered || v == MemberDelivery.read)
      .length;
  int get read =>
      recipients.values.where((v) => v == MemberDelivery.read).length;

  String status(Entry message) {
    if (message.delivery == Delivery.cancelled) {
      return delivered == 0 ? '已取消' : '送达 $delivered/$total · 其余已取消';
    }
    if (message.delivery == Delivery.failed) {
      return delivered == 0
          ? message.note ?? '发送失败'
          : '送达 $delivered/$total · 部分失败';
    }
    if (message.delivery == Delivery.sending && message.size > 0) {
      final percent = (message.transferred * 100 / message.size)
          .clamp(0, 100)
          .round();
      return '送达 $delivered/$total · $percent%';
    }
    if (total > 0 && read == total) return '全部已读';
    if (total > 0 && delivered == total) {
      return read == 0 ? '全部送达' : '已读 $read/$total';
    }
    if (delivered == 0 && message.delivery == Delivery.queued) return '等待成员上线';
    return '送达 $delivered/$total${read == 0 ? '' : ' · 已读 $read'}';
  }
}
