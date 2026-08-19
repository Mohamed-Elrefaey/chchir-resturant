#include "usb_monitor.h"

#include <initguid.h>
#include <devguid.h>
#include <setupapi.h>

// Define SPDRP constants manually in case setupapi.h doesn't expose them.
#ifndef SPDRP_HARDWARE_ID
#define SPDRP_HARDWARE_ID           (0x00000001)
#endif
#ifndef SPDRP_COMPATIBLE_IDS
#define SPDRP_COMPATIBLE_IDS        (0x00000002)
#endif
#ifndef SPDRP_DEVICEDESC
#define SPDRP_DEVICEDESC            (0x00000000)
#endif
#ifndef SPDRP_FRIENDLYNAME
#define SPDRP_FRIENDLYNAME          (0x0000000C)
#endif

#include <algorithm>
#include <cctype>
#include <string>
#include <vector>

// GUID for USB device interface:
// {A5DCBF10-6530-11D2-901F-00C04FB951ED}
DEFINE_GUID(GUID_USB_DEVICE,
    0xA5DCBF10, 0x6530, 0x11D2,
    0x90, 0x1F, 0x00, 0xC0, 0x4F, 0xB9, 0x51, 0xED);

// GUID for USB printer devices (USBPRINT class):
// {28C78F86-DF26-4A1B-989A-E91B0E68CD29}
DEFINE_GUID(GUID_USBPRINT,
    0x28C78F86, 0xDF26, 0x4A1B,
    0x98, 0x9A, 0xE9, 0x1B, 0x0E, 0x68, 0xCD, 0x29);

// ── Helpers ──────────────────────────────────────────────────────────────

static std::string WideToUtf8(const wchar_t* wide) {
  if (!wide || !*wide) return {};
  int len = WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0, nullptr, nullptr);
  if (len <= 0) return {};
  std::string out(static_cast<size_t>(len) - 1, '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide, -1, out.data(), len, nullptr, nullptr);
  return out;
}

static std::string ToUpper(const std::string& s) {
  std::string out = s;
  for (auto& c : out) {
    c = static_cast<char>(std::toupper(static_cast<unsigned char>(c)));
  }
  return out;
}

// Read a string registry property from a device info element.
static std::string GetDevProp(HDEVINFO hDevInfo,
                              PSP_DEVINFO_DATA pDevInfoData,
                              DWORD property) {
  DWORD dataType = 0;
  DWORD bufSize = 0;
  SetupDiGetDeviceRegistryPropertyW(hDevInfo, pDevInfoData, property,
                                    &dataType, nullptr, 0, &bufSize);
  if (bufSize == 0) return {};

  std::vector<BYTE> buf(bufSize);
  if (!SetupDiGetDeviceRegistryPropertyW(hDevInfo, pDevInfoData, property,
                                         &dataType, buf.data(), bufSize,
                                         &bufSize)) {
    return {};
  }
  if (dataType == REG_SZ) {
    return WideToUtf8(reinterpret_cast<const wchar_t*>(buf.data()));
  }
  return {};
}

// Extract VID and PID from a hardware ID like "USB\VID_04B8&PID_0202\..."
static bool ParseVidPid(const std::string& raw, std::string& outVid,
                        std::string& outPid) {
  outVid.clear();
  outPid.clear();
  std::string upper = ToUpper(raw);

  auto vidPos = upper.find("VID_");
  if (vidPos == std::string::npos) return false;

  auto pidPos = upper.find("PID_");
  if (pidPos == std::string::npos) return false;

  if (vidPos + 8 <= upper.size()) {
    outVid = upper.substr(vidPos + 4, 4);
  }
  if (pidPos + 8 <= upper.size()) {
    outPid = upper.substr(pidPos + 4, 4);
  }
  return !outVid.empty() && !outPid.empty();
}

// ── Enumeration ──────────────────────────────────────────────────────────

static std::vector<UsbDeviceInfo> EnumerateClass(const GUID& guid) {
  std::vector<UsbDeviceInfo> results;

  HDEVINFO hDevInfo = SetupDiGetClassDevsW(
      &guid, nullptr, nullptr,
      DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);

  if (hDevInfo == INVALID_HANDLE_VALUE) return results;

  SP_DEVINFO_DATA devInfoData;
  devInfoData.cbSize = sizeof(SP_DEVINFO_DATA);

  for (DWORD i = 0; SetupDiEnumDeviceInfo(hDevInfo, i, &devInfoData); i++) {
    UsbDeviceInfo info;

    // Friendly name (fall back to device description)
    info.name = GetDevProp(hDevInfo, &devInfoData, SPDRP_FRIENDLYNAME);
    if (info.name.empty()) {
      info.name = GetDevProp(hDevInfo, &devInfoData, SPDRP_DEVICEDESC);
    }

    // Hardware ID for VID/PID extraction
    std::string hwid = GetDevProp(hDevInfo, &devInfoData, SPDRP_HARDWARE_ID);
    if (hwid.empty()) {
      hwid = GetDevProp(hDevInfo, &devInfoData, SPDRP_COMPATIBLE_IDS);
    }

    if (!hwid.empty()) {
      ParseVidPid(hwid, info.vid, info.pid);
    }

    // Skip devices without VID (not identifiable as USB printers)
    if (info.vid.empty() && info.name.empty()) continue;

    results.push_back(std::move(info));
  }

  SetupDiDestroyDeviceInfoList(hDevInfo);
  return results;
}

// ── Public API ───────────────────────────────────────────────────────────

std::vector<UsbDeviceInfo> UsbMonitor::EnumerateAll() {
  auto usbDevices = EnumerateClass(GUID_USB_DEVICE);
  auto usbPrinters = EnumerateClass(GUID_USBPRINT);

  // Merge, avoiding VID:PID duplicates
  std::vector<UsbDeviceInfo> merged;
  for (auto& d : usbDevices) merged.push_back(std::move(d));
  for (auto& d : usbPrinters) {
    bool dupe = false;
    for (const auto& existing : merged) {
      if (!existing.vid.empty() && existing.vid == d.vid &&
          existing.pid == d.pid) {
        dupe = true;
        break;
      }
    }
    if (!dupe) merged.push_back(std::move(d));
  }
  return merged;
}

bool UsbMonitor::IsVidPresent(const std::string& vid) {
  if (vid.empty()) return false;
  std::string upperVid = ToUpper(vid);
  auto devices = EnumerateAll();
  for (const auto& d : devices) {
    if (ToUpper(d.vid) == upperVid) return true;
  }
  return false;
}

bool UsbMonitor::IsVidPidPresent(const std::string& vid,
                                  const std::string& pid) {
  if (vid.empty()) return false;
  std::string upperVid = ToUpper(vid);
  std::string upperPid = ToUpper(pid);
  auto devices = EnumerateAll();
  for (const auto& d : devices) {
    if (ToUpper(d.vid) == upperVid && ToUpper(d.pid) == upperPid) return true;
  }
  return false;
}
