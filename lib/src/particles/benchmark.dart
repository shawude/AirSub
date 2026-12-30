import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:flutter/scheduler.dart';

import 'particle_cloud.dart';

/// Optional Release benchmark. Only --benchmark runs this sequence.
Future<void> runParticleBenchmark(ParticleCloudController cloud) async {
  final scheduler = SchedulerBinding.instance;
  final samples = <FrameTiming>[];
  void collect(List<FrameTiming> timings) => samples.addAll(timings);
  scheduler.addTimingsCallback(collect);
  await Future<void>.delayed(const Duration(seconds: 1));
  await scheduler.endOfFrame;
  final start = scheduler.currentSystemFrameTimeStamp.inMicroseconds;
  await Future<void>.delayed(const Duration(seconds: 3));
  cloud.setState(PairingState.converging);
  await Future<void>.delayed(const Duration(seconds: 2));
  cloud.setState(PairingState.success);
  await Future<void>.delayed(const Duration(milliseconds: 1350));
  final end = scheduler.currentSystemFrameTimeStamp.inMicroseconds;
  // Release builds batch timings. Allow the last batch to arrive.
  cloud.setState(PairingState.idle);
  await Future<void>.delayed(const Duration(milliseconds: 1400));
  scheduler.removeTimingsCallback(collect);

  int stamp(FrameTiming f) => f.timestampInMicroseconds(FramePhase.vsyncStart);
  samples.removeWhere((f) => stamp(f) < start || stamp(f) > end);
  if (samples.length < 2) exit(2);
  double p95(Duration Function(FrameTiming) duration) {
    final values = samples.map((f) => duration(f).inMicroseconds).toList()
      ..sort();
    return values[(.95 * (values.length - 1)).round()] / 1000;
  }

  final span = (stamp(samples.last) - stamp(samples.first)) / 1e6;
  final file = await File('particle-metrics.json').create(exclusive: true);
  await file.writeAsString(
    const JsonEncoder.withIndent('  ').convert({
      'particles': cloud.count,
      'frames': samples.length,
      'seconds': span,
      'fps': (samples.length - 1) / span,
      'buildP95Ms': p95((f) => f.buildDuration),
      'rasterP95Ms': p95((f) => f.rasterDuration),
    }),
    flush: true,
  );
  exit(0);
}
