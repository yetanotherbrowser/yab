// launch_trace.h without CEF: child launch rows are recorded once per (type, path).
//   clang++ -std=c++20 -fobjc-arc -framework Foundation -IYabCore/src \
//     YabCore/tests/launch_trace_test.mm -o launch-trace-test && ./launch-trace-test
#include "launch_trace.h"
#include <stdio.h>
#include <stdlib.h>
#include <thread>
#include <vector>

static int failures = 0;
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL %s:%d %s\n", __FILE__, __LINE__, #x); ++failures; } } while (0)

static NSArray<NSDictionary*>* ReadRows(NSString* file) {
  NSData* data = [NSData dataWithContentsOfFile:file];
  if (!data.length) return @[];
  NSString* text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
  NSMutableArray<NSDictionary*>* out = [NSMutableArray new];
  for (NSString* line in [text componentsSeparatedByString:@"\n"]) {
    if (!line.length) continue;
    id obj = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if ([obj isKindOfClass:NSDictionary.class]) [out addObject:obj];
  }
  return out;
}

int main() {
  char base[] = "/tmp/yab-launch-trace-test.XXXXXX";
  CHECK(mkdtemp(base) != nullptr);
  NSString* dir = @(base);
  NSString* dataRoot = [dir stringByAppendingPathComponent:@"chromium"];
  [NSFileManager.defaultManager createDirectoryAtPath:dataRoot withIntermediateDirectories:YES attributes:nil error:nil];
  NSString* logFile = [dir stringByAppendingPathComponent:@"launches.jsonl"];

  yc::ChildLaunchTrace trace;
  NSString* rendererV1 = @"/Applications/yab.app/Contents/Frameworks/YabCore Helper (Renderer).app/Contents/MacOS/YabCore Helper (Renderer)";
  NSString* gpuV1 = @"/Applications/yab.app/Contents/Frameworks/YabCore Helper (GPU).app/Contents/MacOS/YabCore Helper (GPU)";
  NSString* utilityV1 = @"/Applications/yab.app/Contents/Frameworks/YabCore Helper.app/Contents/MacOS/YabCore Helper";
  NSString* alertsV1 = @"/Applications/yab.app/Contents/Frameworks/YabCore Helper (Alerts).app/Contents/MacOS/YabCore Helper (Alerts)";
  NSString* rendererMoved = @"/Applications/yab.app.old/Contents/Frameworks/YabCore Helper (Renderer).app/Contents/MacOS/YabCore Helper (Renderer)";

  // First renderer launch is recorded; repeated launches with the same path are skipped.
  for (int i = 0; i < 50; ++i) trace.Record(dataRoot, "renderer", rendererV1);
  // Distinct types and distinct helper paths for utility are each recorded once.
  trace.Record(dataRoot, "gpu-process", gpuV1);
  trace.Record(dataRoot, "gpu-process", gpuV1);
  trace.Record(dataRoot, "utility", utilityV1);
  trace.Record(dataRoot, "utility", alertsV1);
  trace.Record(dataRoot, "utility", utilityV1);
  trace.Record(dataRoot, "utility", alertsV1);
  // After Update.Swap renames yab.app to yab.app.old, the changed path is recorded once.
  trace.Record(dataRoot, "renderer", rendererMoved);
  trace.Record(dataRoot, "renderer", rendererMoved);

  NSArray<NSDictionary*>* rows = ReadRows(logFile);
  CHECK(rows.count == 5);
  if (rows.count == 5) {
    CHECK([rows[0][@"event"] isEqualToString:@"core.child.renderer"]);
    CHECK([rows[0][@"target"] isEqualToString:rendererV1]);
    CHECK([rows[1][@"event"] isEqualToString:@"core.child.gpu-process"]);
    CHECK([rows[1][@"target"] isEqualToString:gpuV1]);
    CHECK([rows[2][@"event"] isEqualToString:@"core.child.utility"]);
    CHECK([rows[2][@"target"] isEqualToString:utilityV1]);
    CHECK([rows[3][@"event"] isEqualToString:@"core.child.utility"]);
    CHECK([rows[3][@"target"] isEqualToString:alertsV1]);
    CHECK([rows[4][@"event"] isEqualToString:@"core.child.renderer"]);
    CHECK([rows[4][@"target"] isEqualToString:rendererMoved]);
  }

  // Concurrent calls for the same (type, path) still write only once.
  yc::ChildLaunchTrace concurrent;
  NSString* dir2 = [dir stringByAppendingPathComponent:@"concurrent"];
  NSString* root2 = [dir2 stringByAppendingPathComponent:@"chromium"];
  [NSFileManager.defaultManager createDirectoryAtPath:root2 withIntermediateDirectories:YES attributes:nil error:nil];
  std::vector<std::thread> threads;
  for (int t = 0; t < 8; ++t) {
    threads.emplace_back([&] {
      for (int i = 0; i < 20; ++i) concurrent.Record(root2, "renderer", rendererV1);
    });
  }
  for (auto& t : threads) t.join();
  CHECK(ReadRows([dir2 stringByAppendingPathComponent:@"launches.jsonl"]).count == 1);

  // Empty dataRoot must not poison the seen set.
  yc::ChildLaunchTrace emptyGuard;
  emptyGuard.Record(@"", "renderer", rendererV1);
  CHECK(emptyGuard.ShouldRecord("renderer", rendererV1.UTF8String));

  [NSFileManager.defaultManager removeItemAtPath:dir error:nil];
  if (failures) return 1;
  printf("launch trace: ok\n");
  return 0;
}
