#pragma once
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <libproc.h>
#include <mutex>
#include <set>
#include <string>
#include <unistd.h>
#include <utility>

namespace yc {
// Only paths and process identity, never page URLs or command payloads.
inline void TraceLaunch(NSString* root, NSString* event, NSString* target = nil) {
  if (!root.length) return;
  char executable[PROC_PIDPATHINFO_MAXSIZE] = {};
  proc_pidpath(getpid(), executable, sizeof(executable));
  NSMutableDictionary* row = [@{@"event": event, @"time": @(NSDate.date.timeIntervalSince1970),
    @"pid": @(getpid()), @"ppid": @(getppid()), @"bundle": NSBundle.mainBundle.bundlePath ?: @"",
    @"executable": NSBundle.mainBundle.executablePath ?: @"", @"kernelExecutable": @(executable)} mutableCopy];
  if (target) row[@"target"] = target;
  NSString* clone = [[[NSTemporaryDirectory() stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"X"]
    stringByAppendingPathComponent:[(NSBundle.mainBundle.bundleIdentifier ?: @"") stringByAppendingString:@".code_sign_clone"]];
  row[@"cloneRoot"] = clone;
  NSData* encoded = [NSJSONSerialization dataWithJSONObject:row options:NSJSONWritingSortedKeys error:nil];
  if (!encoded) return;
  NSMutableData* line = [encoded mutableCopy]; [line appendBytes:"\n" length:1];
  NSString* file = [[root stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"launches.jsonl"];
  int fd = open(file.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
  if (fd < 0) return;
  write(fd, line.bytes, line.length); close(fd);
}

// A child row records which bundle and helper path children start from,
// including after Update.Swap renames the running bundle (#1505). Record each
// (type, path) pair once per helper process so routine renderer restarts do
// not flood launches.jsonl.
class ChildLaunchTrace {
 public:
  bool ShouldRecord(const std::string& type, const std::string& path) {
    std::lock_guard<std::mutex> lock(mutex_);
    return seen_.emplace(type, path).second;
  }

  void Record(NSString* root, const std::string& type, NSString* path) {
    if (!root.length) return;
    if (!ShouldRecord(type, path ? path.UTF8String : "")) return;
    TraceLaunch(root, [@"core.child." stringByAppendingString:@(type.c_str())], path);
  }

 private:
  std::mutex mutex_;
  std::set<std::pair<std::string, std::string>> seen_;
};
}
