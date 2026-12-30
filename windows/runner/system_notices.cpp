#include "system_notices.h"

#include <roapi.h>
#include <shlwapi.h>
#include <winrt/Windows.Data.Xml.Dom.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.UI.Notifications.h>

#include <chrono>
#include <map>
#include <utility>
#include <vector>

namespace {
namespace notify = winrt::Windows::UI::Notifications;
using winrt::Windows::Data::Xml::Dom::XmlDocument;
using winrt::hstring;

#ifdef AIRSUB_NOTICE_TEST
constexpr wchar_t kAppId[] = L"AirSub.Local.NotificationTest";
#else
constexpr wchar_t kAppId[] = L"AirSub.TongPin";
#endif
constexpr wchar_t kGroup[] = L"airsub";

std::wstring DefaultAvatar() {
  std::wstring path(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, path.data(),
                                         static_cast<DWORD>(path.size()));
  if (!length || length >= path.size()) return {};
  path.resize(length);
  const auto slash = path.rfind(L'\\');
  if (slash == std::wstring::npos) return {};
  path.resize(slash + 1);
  path += L"data\\flutter_assets\\assets\\avatar.png";
  if (GetFileAttributesW(path.c_str()) == INVALID_FILE_ATTRIBUTES) return {};
  return path;
}

std::wstring FileUri(const std::wstring& path) {
  if (path.empty()) return {};
  DWORD n = static_cast<DWORD>(path.size() * 4 + 32);
  std::wstring url(n, L'\0');
  if (FAILED(UrlCreateFromPathW(path.c_str(), url.data(), &n, 0))) return {};
  url.resize(n);
  return url;
}

bool RegisterIdentity(const std::wstring& avatar) {
  // This is an unpackaged desktop executable. Only identify this application
  // for the current user's notification centre. Never add a startup entry,
  // command line, protocol handler or machine-wide registration.
  const auto path = std::wstring(L"Software\\Classes\\AppUserModelId\\") + kAppId;
  HKEY registration = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, nullptr, 0,
                      KEY_SET_VALUE, nullptr, &registration, nullptr) !=
      ERROR_SUCCESS) return false;
  const auto set = [registration](const wchar_t* field, const std::wstring& s) {
    return RegSetValueExW(registration, field, 0, REG_SZ,
                          reinterpret_cast<const BYTE*>(s.c_str()),
                          static_cast<DWORD>((s.size() + 1) * sizeof(wchar_t))) ==
           ERROR_SUCCESS;
  };
  const bool ready = set(L"DisplayName", L"同频");
  if (!avatar.empty()) set(L"IconUri", avatar);
  RegCloseKey(registration);
  return ready;
}

XmlDocument BuildContent(const SystemNotices::Message& message,
                         const std::wstring& uri) {
  // Construct a fixed template and insert untrusted display text through
  // DOM text nodes. No raw user data is ever interpreted as XML.
  XmlDocument dom;
  dom.LoadXml(L"<toast duration='short'><visual><binding template='ToastGeneric'>"
              L"<text hint-maxLines='1'/><text hint-maxLines='2'/>"
              L"</binding></visual><actions><action activationType='foreground'"
              L" arguments='view'/></actions></toast>");
  const auto lines = dom.GetElementsByTagName(L"text");
  lines.Item(0).AppendChild(dom.CreateTextNode(message.title));
  lines.Item(1).AppendChild(dom.CreateTextNode(message.body));
  const auto button = dom.GetElementsByTagName(L"action").Item(0)
      .as<winrt::Windows::Data::Xml::Dom::XmlElement>();
  button.SetAttribute(L"content", message.peer.empty() ? L"查看配对" : L"打开聊天");
  if (!uri.empty()) {
    const auto avatar = dom.CreateElement(L"image");
    avatar.SetAttribute(L"placement", L"appLogoOverride");
    avatar.SetAttribute(L"hint-crop", L"circle");
    avatar.SetAttribute(L"src", uri);
    dom.GetElementsByTagName(L"binding").Item(0).AppendChild(avatar);
  }
  if (message.quiet) {
    const auto audio = dom.CreateElement(L"audio");
    audio.SetAttribute(L"silent", L"true");
    dom.DocumentElement().AppendChild(audio);
  }
  return dom;
}
}  // namespace

struct SystemNotices::State {
  struct Posted {
    Message message;
    notify::ToastNotification toast{nullptr};
    winrt::event_token activated{}, failed{}, dismissed{};
    UINT_PTR serial;
    hstring tag;

    void Revoke() {
      toast.Activated(activated);
      toast.Failed(failed);
      toast.Dismissed(dismissed);
    }
  };

  notify::ToastNotifier notifier{nullptr};
  std::map<std::string, Posted> items;
  std::wstring icon;
  UINT_PTR next = 0;
  bool initialized = false;

  bool Ready() {
    if (notifier) return true;
    if (!initialized) {
      if (FAILED(RoInitialize(RO_INIT_SINGLETHREADED))) return false;
      initialized = true;
    }
    const auto avatar = DefaultAvatar();
    if (!RegisterIdentity(avatar)) return false;
    icon = FileUri(avatar);
    notifier = notify::ToastNotificationManager::CreateToastNotifier(kAppId);
    return notifier != nullptr;
  }

  ~State() {
    notifier = nullptr;
    if (initialized) RoUninitialize();
  }
};

SystemNotices::SystemNotices(HWND window)
    : state_(std::make_unique<State>()), window_(window) {}

SystemNotices::~SystemNotices() {
  Clear();
}

bool SystemNotices::Show(const Message& message) {
  try {
    if (!state_->Ready()) return false;
    try {
      if (state_->notifier.Setting() != notify::NotificationSetting::Enabled) {
        // Do not bypass an explicit opt-out with a legacy balloon.
        return true;
      }
    } catch (const winrt::hresult_error& error) {
      // On first use Windows has no notification setting until Show()
      // creates it. Other errors still use the existing shell fallback.
      if (error.code() != HRESULT_FROM_WIN32(ERROR_NOT_FOUND)) throw;
    }
    auto& items = state_->items;
    auto previous = items.find(message.peer);
    const auto serial = ++state_->next;
    const auto tag = previous == items.end()
                         ? hstring(std::to_wstring(serial))
                         : previous->second.tag;
    auto content = BuildContent(message, state_->icon);
    notify::ToastNotification toast(content);
    toast.Tag(tag);
    toast.Group(kGroup);
    toast.SuppressPopup(message.quiet);
    toast.ExpirationTime(winrt::clock::now() + std::chrono::minutes(5));
    State::Posted posted{message, toast, {}, {}, {}, serial, tag};
    const auto window = window_;
    posted.activated = toast.Activated([window, serial](auto&&, auto&&) {
      PostMessageW(window, kActivated, serial, 0);
    });
    posted.failed = toast.Failed([window, serial](auto&&, auto&&) {
      PostMessageW(window, kFailed, serial, 0);
    });
    posted.dismissed = toast.Dismissed([window, serial](auto&&, const auto& event) {
      if (event.Reason() == notify::ToastDismissalReason::UserCanceled) {
        PostMessageW(window, kDismissed, serial, 0);
      }
    });
    if (previous != items.end()) {
      previous->second.Revoke();
      items.erase(previous);
    }
    items.emplace(message.peer, std::move(posted));
    state_->notifier.Show(toast);
    return true;
  } catch (const winrt::hresult_error&) {
    Remove(message.peer);
    return false;
  }
}

void SystemNotices::Remove(const std::string& peer) {
  const auto it = state_->items.find(peer);
  if (it == state_->items.end()) return;
  it->second.Revoke();
  try {
    notify::ToastNotificationManager::History().Remove(
        it->second.tag, kGroup, kAppId);
  } catch (const winrt::hresult_error&) {
    // Notification centre may have already dropped an expired notification.
  }
  state_->items.erase(it);
}

void SystemNotices::Clear() {
  while (!state_->items.empty()) Remove(state_->items.begin()->first);
}

std::optional<SystemNotices::Message> SystemNotices::Take(UINT_PTR serial) {
  for (const auto& item : state_->items) {
    if (item.second.serial == serial) {
      auto message = item.second.message;
      Remove(message.peer);
      return message;
    }
  }
  return std::nullopt;
}
