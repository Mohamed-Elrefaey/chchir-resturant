#ifndef RUNNER_USB_MONITOR_H_
#define RUNNER_USB_MONITOR_H_

#ifndef WINVER
#define WINVER 0x0A00
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif

#include <windows.h>
#include <setupapi.h>

#include <string>
#include <vector>

struct UsbDeviceInfo {
  std::string name;
  std::string vid;
  std::string pid;
  std::string instanceId;
};

class UsbMonitor {
 public:
  /// Enumerate all connected USB devices using SetupAPI.
  static std::vector<UsbDeviceInfo> EnumerateAll();

  /// Check if a USB device with the given VID exists.
  static bool IsVidPresent(const std::string& vid);

  /// Check if a USB device with the given VID:PID pair exists.
  static bool IsVidPidPresent(const std::string& vid, const std::string& pid);
};

#endif  // RUNNER_USB_MONITOR_H_
