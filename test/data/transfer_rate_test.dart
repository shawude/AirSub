import 'package:airsub/src/data/transfer_rate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('断点已保存的字节不计入重连后的速度', () {
    final resumed = TransferRate(initialBytes: 90 * 1024 * 1024);
    resumed.sample(91 * 1024 * 1024, 500000);
    expect(resumed.bytesPerSecond, 2 * 1024 * 1024);
  });

  test('双向独立取样，短时间内的小块不扰动速率，重试后不沿用旧值', () {
    final upload = TransferRate();
    final download = TransferRate();
    upload.sample(100, 5000);
    expect(upload.bytesPerSecond, 0);
    upload.sample(1024 * 1024, 125000);
    download.sample(1024, 250000);
    expect(upload.bytesPerSecond, 8 * 1024 * 1024);
    expect(download.bytesPerSecond, 4096);
    upload.sample(1024 * 1024, 250000);
    expect(upload.bytesPerSecond, inExclusiveRange(0, 8 * 1024 * 1024));
    upload.sample(0, 0);
    expect(upload.bytesPerSecond, 0);
    expect(download.bytesPerSecond, 4096);
  });
}
