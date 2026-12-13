#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shellapi.h>
#include <sddl.h>
#include <shobjidl_core.h>

#include <chrono>
#include <fstream>
#include <string>
#include <string_view>
#include <thread>

#include "flutter_window.h"
#include "startup_diagnostics.h"
#include "system_proxy_recovery.h"
#include "utils.h"
#include "app_links/app_links_plugin_c_api.h"
// #include <protocol_handler_windows/protocol_handler_windows_plugin_c_api.h>

constexpr wchar_t kZeonAppUserModelId[] = L"ZEON.ZEON";
constexpr wchar_t kZeonMutexName[] = L"ZEONMutex";
constexpr wchar_t kZeonWindowClass[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr wchar_t kZeonWindowTitle[] = L"ZEON";
constexpr wchar_t kConsentChild[] = L"--zeon-consent-child";

void WriteStartupMarker(const char* marker)
{
  wchar_t path[32768] = {};
  const DWORD length = ::GetEnvironmentVariableW(
      L"ZEON_STARTUP_DIAGNOSTICS_FILE", path, ARRAYSIZE(path));
  if (length == 0 || length >= ARRAYSIZE(path))
  {
    return;
  }

  std::ofstream stream(path, std::ios::app);
  if (!stream)
  {
    return;
  }
  stream << ::GetTickCount64() << " pid=" << ::GetCurrentProcessId()
         << " marker=" << marker << '\n';
}

void HardenDllSearchPath()
{
  // Keep application DLLs loadable while removing the current working
  // directory from the process-wide search order. Resolve dynamically so the
  // runner remains compatible with systems where the API is unavailable.
  HMODULE kernel32 = ::GetModuleHandleW(L"kernel32.dll");
  if (kernel32 != nullptr)
  {
    using SetDefaultDllDirectoriesFn = BOOL(WINAPI *)(DWORD);
    auto set_default_dll_directories = reinterpret_cast<SetDefaultDllDirectoriesFn>(
        ::GetProcAddress(kernel32, "SetDefaultDllDirectories"));
    if (set_default_dll_directories != nullptr)
    {
      set_default_dll_directories(
          LOAD_LIBRARY_SEARCH_APPLICATION_DIR |
          LOAD_LIBRARY_SEARCH_SYSTEM32 |
          LOAD_LIBRARY_SEARCH_USER_DIRS);
    }
  }
  ::SetDllDirectoryW(L"");
}

bool HasProcessArgument(std::wstring_view expected)
{
  int argument_count = 0;
  wchar_t **arguments = ::CommandLineToArgvW(
      ::GetCommandLineW(), &argument_count);
  if (arguments == nullptr)
  {
    return false;
  }
  bool found = false;
  for (int index = 1; index < argument_count; ++index)
  {
    if (expected == arguments[index])
    {
      found = true;
      break;
    }
  }
  ::LocalFree(arguments);
  return found;
}

// Only offer the linked administrator token of this interactive account.
// A standard account has no such token. Running as another user would change
// the app's profile, HKCU proxy ownership and per-user startup registration.
std::wstring ConsentEventName(TOKEN_ELEVATION_TYPE expected)
{
  HANDLE token = nullptr;
  if (!::OpenProcessToken(::GetCurrentProcess(), TOKEN_QUERY, &token))
  {
    return {};
  }
  TOKEN_ELEVATION_TYPE type = TokenElevationTypeDefault;
  DWORD bytes = 0;
  alignas(TOKEN_USER) BYTE user[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE] = {};
  const bool valid =
      ::GetTokenInformation(token, TokenElevationType, &type, sizeof(type), &bytes) &&
      type == expected &&
      ::GetTokenInformation(token, TokenUser, user, sizeof(user), &bytes);
  ::CloseHandle(token);
  LPWSTR sid = nullptr;
  if (!valid || !::ConvertSidToStringSidW(
                    reinterpret_cast<TOKEN_USER*>(user)->User.Sid, &sid))
  {
    return {};
  }
  const std::wstring name = std::wstring(L"Local\\ZEON.Consent.") + sid;
  ::LocalFree(sid);
  return name;
}

// The original process keeps the single-instance mutex until the same user's
// elevated runner acknowledges startup. This signal carries no commands.
bool RequestStartupConsent()
{
  const auto event_name = ConsentEventName(TokenElevationTypeLimited);
  if (event_name.empty()) return false;

  std::wstring executable(32768, L'\0');
  const DWORD length = ::GetModuleFileNameW(
      nullptr, executable.data(), static_cast<DWORD>(executable.size()));
  if (length == 0 || length >= executable.size()) return false;
  executable.resize(length);
  const auto separator = executable.find_last_of(L"\\/");
  if (separator == std::wstring::npos) return false;
  const auto directory = executable.substr(0, separator + 1);

  HANDLE ready = ::CreateEventW(nullptr, TRUE, FALSE, event_name.c_str());
  if (ready == nullptr) return false;
  if (::GetLastError() == ERROR_ALREADY_EXISTS)
  {
    ::CloseHandle(ready);
    return false;
  }

  SHELLEXECUTEINFOW launch = {};
  launch.cbSize = sizeof(launch);
  launch.fMask = SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI;
  launch.lpVerb = L"runas";
  launch.lpFile = executable.c_str();
  launch.lpParameters = kConsentChild;
  launch.lpDirectory = directory.c_str();
  launch.nShow = SW_SHOWNORMAL;
  bool accepted = false;
  if (::ShellExecuteExW(&launch) && launch.hProcess != nullptr)
  {
    const HANDLE handles[] = {ready, launch.hProcess};
    // The timeout starts after the Windows consent prompt is dismissed.
    accepted = ::WaitForMultipleObjects(ARRAYSIZE(handles), handles, FALSE, 10000) ==
               WAIT_OBJECT_0;
    ::CloseHandle(launch.hProcess);
  }
  ::CloseHandle(ready);
  WriteStartupMarker(accepted ? "consent_accepted" : "consent_keep_standard");
  return accepted;
}

bool AcceptStartupHandoff(HANDLE instance_mutex)
{
  const auto event_name = ConsentEventName(TokenElevationTypeFull);
  if (event_name.empty()) return false;
  HANDLE ready = ::OpenEventW(EVENT_MODIFY_STATE, FALSE, event_name.c_str());
  if (ready == nullptr) return false;
  const BOOL acknowledged = ::SetEvent(ready);
  ::CloseHandle(ready);
  if (!acknowledged) return false;
  const DWORD result = ::WaitForSingleObject(instance_mutex, 5000);
  return result == WAIT_OBJECT_0 || result == WAIT_ABANDONED;
}

const char *ProxyRecoveryMarker(SystemProxyRecoveryResult result)
{
  switch (result)
  {
  case SystemProxyRecoveryResult::kNoRecord:
    return "proxy_recovery_no_record";
  case SystemProxyRecoveryResult::kOwnerStillRunning:
    return "proxy_recovery_owner_live";
  case SystemProxyRecoveryResult::kBaselineRestored:
    return "proxy_recovery_restored";
  case SystemProxyRecoveryResult::kForeignStatePreserved:
    return "proxy_recovery_foreign_preserved";
  case SystemProxyRecoveryResult::kMutexFailed:
    return "proxy_recovery_failed_mutex";
  case SystemProxyRecoveryResult::kRecordReadFailed:
    return "proxy_recovery_failed_record_read";
  case SystemProxyRecoveryResult::kProxyQueryFailed:
    return "proxy_recovery_failed_proxy_query";
  case SystemProxyRecoveryResult::kInvalidMarker:
    return "proxy_recovery_failed_invalid_marker";
  case SystemProxyRecoveryResult::kProxyRestoreFailed:
    return "proxy_recovery_failed_proxy_restore";
  case SystemProxyRecoveryResult::kStateCleanupFailed:
    return "proxy_recovery_failed_state_cleanup";
  }
  return "proxy_recovery_unknown";
}

HWND FindZeonWindow()
{
  return ::FindWindowW(kZeonWindowClass, kZeonWindowTitle);
}

bool ActivateExistingInstance(HWND hwnd)
{
  if (hwnd == nullptr)
  {
    return false;
  }

  SendAppLink(hwnd);

  WINDOWPLACEMENT place = {sizeof(WINDOWPLACEMENT)};
  if (::GetWindowPlacement(hwnd, &place) && place.showCmd == SW_SHOWMINIMIZED)
  {
    ::ShowWindow(hwnd, SW_RESTORE);
  }
  else
  {
    ::ShowWindow(hwnd, SW_SHOW);
  }

  ::SetWindowPos(hwnd, HWND_TOP, 0, 0, 0, 0,
                 SWP_SHOWWINDOW | SWP_NOSIZE | SWP_NOMOVE);
  ::SetForegroundWindow(hwnd);
  WriteStartupMarker("existing_instance_activated");
  return true;
}

bool WaitForAndActivateExistingInstance()
{
  // The primary process owns the mutex before Flutter creates its HWND.
  // Bound the wait so a crashed primary can never leave secondary launches
  // blocked indefinitely.
  for (int attempt = 0; attempt < 100; ++attempt)
  {
    if (ActivateExistingInstance(FindZeonWindow()))
    {
      return true;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
  }
  return false;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command)
{
  HardenDllSearchPath();
  const std::wstring_view arguments(command_line);
  const bool consent_child = arguments == kConsentChild;
  // The initiating process has already recovered the current account's proxy.
  if (!consent_child)
  {
    const bool recovery_only = HasProcessArgument(L"--recover-system-proxy");
    const SystemProxyRecoveryResult proxy_recovery =
        RecoverZeonSystemProxy(false);
    WriteStartupMarker(ProxyRecoveryMarker(proxy_recovery));
    if (recovery_only)
    {
      return SystemProxyRecoveryFailed(proxy_recovery)
                 ? EXIT_FAILURE
                 : EXIT_SUCCESS;
    }
  }
  SetCurrentProcessExplicitAppUserModelID(kZeonAppUserModelId);
  if (!consent_child)
  {
    WriteStartupMarker("process_entry");
    if (ActivateExistingInstance(FindZeonWindow()))
    {
      return EXIT_SUCCESS;
    }
  }

  HANDLE instance_mutex = consent_child
      ? ::OpenMutexW(SYNCHRONIZE | MUTEX_MODIFY_STATE, FALSE, kZeonMutexName)
      : ::CreateMutexW(nullptr, TRUE, kZeonMutexName);
  if (instance_mutex == nullptr)
  {
    if (!consent_child) WriteStartupMarker("mutex_create_failed");
    return EXIT_FAILURE;
  }
  if (consent_child)
  {
    if (!AcceptStartupHandoff(instance_mutex))
    {
      ::CloseHandle(instance_mutex);
      return EXIT_FAILURE;
    }
    WriteStartupMarker("process_entry");
  }
  else if (::GetLastError() == ERROR_ALREADY_EXISTS)
  {
    WriteStartupMarker("secondary_waiting_for_window");
    const bool activated = WaitForAndActivateExistingInstance();
    ::CloseHandle(instance_mutex);
    WriteStartupMarker(activated ? "secondary_exit_success"
                                 : "secondary_window_timeout");
    return activated ? EXIT_SUCCESS : EXIT_FAILURE;
  }
  WriteStartupMarker("primary_mutex_acquired");

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent())
  {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  const HRESULT com_initialize_result =
      ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  const bool should_uninitialize_com = SUCCEEDED(com_initialize_result);

  // Both the Windows shortcut and auto-start launch without arguments. Keep
  // URI and maintenance invocations on the existing, unprivileged path.
  if (arguments.empty() && RequestStartupConsent())
  {
    ::ReleaseMutex(instance_mutex);
    ::CloseHandle(instance_mutex);
    if (should_uninitialize_com) ::CoUninitialize();
    return EXIT_SUCCESS;
  }

  flutter::DartProject project(L"data");
  WriteStartupMarker("dart_project_created");

  std::vector<std::string> command_line_arguments =
      consent_child ? std::vector<std::string>{} : GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  WriteStartupMarker("window_create_begin");
  if (!window.Create(L"ZEON", origin, size))
  {
    WriteStartupMarker("window_create_failed");
    ::ReleaseMutex(instance_mutex);
    ::CloseHandle(instance_mutex);
    if (should_uninitialize_com)
    {
      ::CoUninitialize();
    }
    return EXIT_FAILURE;
  }
  WriteStartupMarker("window_created");
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0))
  {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (should_uninitialize_com)
  {
    ::CoUninitialize();
  }
  ::ReleaseMutex(instance_mutex);
  ::CloseHandle(instance_mutex);
  WriteStartupMarker("process_exit_clean");
  return EXIT_SUCCESS;
}
