#include "shell_task.h"

#include "file_exchange.h"
#include "firewall_status.h"
#include "portable_update.h"

#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <algorithm>
#include <atomic>
#include <cstring>
#include <thread>
#include <utility>

namespace {
using Microsoft::WRL::ComPtr;
using Kind = ShellTask::Kind;
constexpr HRESULT kCancelled = HRESULT_FROM_WIN32(ERROR_CANCELLED);

std::wstring ItemPath(IShellItem* item) {
  PWSTR raw = nullptr;
  if (FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &raw)) || !raw) return {};
  std::wstring path(raw);
  CoTaskMemFree(raw);
  return path;
}

HRESULT PickFiles(HWND window, Kind kind, std::vector<std::wstring>* files,
                  const std::atomic<bool>& cancelled) {
  const bool images = kind == Kind::avatar;
  const bool media = kind == Kind::media;
  ComPtr<IFileOpenDialog> dialog;
  HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(dialog.GetAddressOf()));
  if (FAILED(hr)) return hr;
  const DWORD multiple = images ? 0u : static_cast<DWORD>(FOS_ALLOWMULTISELECT);
  hr = dialog->SetOptions(multiple | FOS_FORCEFILESYSTEM |
                          FOS_FILEMUSTEXIST | FOS_NOCHANGEDIR |
                          FOS_PATHMUSTEXIST | FOS_DONTADDTORECENT);
  if (FAILED(hr)) return hr;
  dialog->SetTitle(media ? L"选择图片或视频"
                         : images ? L"选择图片" : L"选择文件");
  if (media) {
    const COMDLG_FILTERSPEC filters[] = {
        {L"图片和视频", L"*.png;*.jpg;*.jpeg;*.webp;*.gif;*.bmp;*.mp4;*.mov;*.m4v;*.webm;*.mkv"},
        {L"图片", L"*.png;*.jpg;*.jpeg;*.webp;*.gif;*.bmp"},
        {L"视频", L"*.mp4;*.mov;*.m4v;*.webm;*.mkv"}};
    hr = dialog->SetFileTypes(3, filters);
    if (FAILED(hr)) return hr;
  } else if (images) {
    const COMDLG_FILTERSPEC filter[] = {
        {L"图片", L"*.png;*.jpg;*.jpeg;*.webp;*.gif;*.bmp;*.avif;*.heic"}};
    hr = dialog->SetFileTypes(1, filter);
    if (FAILED(hr)) return hr;
  }
  if (cancelled || !IsWindow(window)) return kCancelled;
  hr = dialog->Show(window);
  if (cancelled) return kCancelled;
  if (FAILED(hr)) return hr;
  ComPtr<IShellItemArray> items;
  hr = dialog->GetResults(items.GetAddressOf());
  if (FAILED(hr)) return hr;
  DWORD count = 0;
  hr = items->GetCount(&count);
  if (FAILED(hr)) return hr;
  files->reserve(count);
  for (DWORD i = 0; i < count; ++i) {
    if (cancelled) return kCancelled;
    ComPtr<IShellItem> item;
    hr = items->GetItemAt(i, item.GetAddressOf());
    if (FAILED(hr)) return hr;
    auto path = ItemPath(item.Get());
    if (path.empty()) return HRESULT_FROM_WIN32(ERROR_INVALID_NAME);
    files->push_back(std::move(path));
  }
  return S_OK;
}

// Use the OS thumbnail provider on a worker, without starting a player or
// returning a file-type icon as a video frame. Flutter decodes the small BMP.
std::vector<uint8_t> VideoThumbnail(const std::wstring& path, int requested) {
  ComPtr<IShellItemImageFactory> factory;
  if (FAILED(SHCreateItemFromParsingName(path.c_str(), nullptr,
                                        IID_PPV_ARGS(factory.GetAddressOf())))) {
    return {};
  }
  HBITMAP bitmap = nullptr;
  const LONG edge = requested ? std::clamp(requested, 64, 1024) : 320;
  if (FAILED(factory->GetImage({edge, edge}, SIIGBF_THUMBNAILONLY, &bitmap)) ||
      bitmap == nullptr) {
    return {};
  }
  BITMAP shape{};
  std::vector<uint8_t> bytes;
  if (GetObjectW(bitmap, sizeof(shape), &shape) &&
      shape.bmWidth > 0 && shape.bmHeight > 0 &&
      shape.bmWidth <= 1024 && shape.bmHeight <= 1024) {
    BITMAPINFO info{};
    auto& header = info.bmiHeader;
    header.biSize = sizeof(header);
    header.biWidth = shape.bmWidth;
    header.biHeight = -shape.bmHeight;
    header.biPlanes = 1;
    header.biBitCount = 32;
    header.biCompression = BI_RGB;
    BITMAPFILEHEADER file{};
    file.bfType = 0x4d42;
    file.bfOffBits = sizeof(file) + sizeof(header);
    file.bfSize = file.bfOffBits + shape.bmWidth * shape.bmHeight * 4;
    bytes.resize(file.bfSize);
    std::memcpy(bytes.data(), &file, sizeof(file));
    std::memcpy(bytes.data() + sizeof(file), &header, sizeof(header));
    const HDC dc = CreateCompatibleDC(nullptr);
    if (!dc || GetDIBits(dc, bitmap, 0, static_cast<UINT>(shape.bmHeight),
                         bytes.data() + file.bfOffBits, &info, DIB_RGB_COLORS)
                   != shape.bmHeight) {
      bytes.clear();
    }
    if (dc) DeleteDC(dc);
    for (size_t pos = file.bfOffBits + 3; pos < bytes.size(); pos += 4) {
      bytes[pos] = 255;
    }
  }
  DeleteObject(bitmap);
  return bytes;
}

// Only create the temporary copy after the user chooses a destination.
// A failed write must leave the original and any old destination untouched.
HRESULT SaveMarkup(const std::wstring& destination, const std::vector<uint8_t>& png) {
  const auto folder = destination.substr(0, destination.find_last_of(L"\\/") + 1);
  if (folder.empty() || png.empty() || png.size() > MAXDWORD) return E_INVALIDARG;
  wchar_t temp[MAX_PATH]{};
  if (!GetTempFileNameW(folder.c_str(), L"asu", 0, temp)) {
    return HRESULT_FROM_WIN32(GetLastError());
  }
  HANDLE file = CreateFileW(temp, GENERIC_WRITE, 0, nullptr, TRUNCATE_EXISTING,
                            FILE_ATTRIBUTE_NORMAL, nullptr);
  DWORD error = file == INVALID_HANDLE_VALUE ? GetLastError() : ERROR_SUCCESS;
  if (file != INVALID_HANDLE_VALUE) {
    DWORD count = 0;
    if (!WriteFile(file, png.data(), static_cast<DWORD>(png.size()), &count, nullptr)) {
      error = GetLastError();
    } else if (count != png.size()) {
      error = ERROR_WRITE_FAULT;
    }
    CloseHandle(file);
  }
  if (!error && !MoveFileExW(temp, destination.c_str(),
                              MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
    error = GetLastError();
  }
  if (error) DeleteFileW(temp);
  return HRESULT_FROM_WIN32(error);
}

HRESULT SaveFile(HWND owner, const ShellTask::Request& request,
                 const std::atomic<bool>& cancelled) {
  std::wstring destination;
  {
    ComPtr<IFileSaveDialog> dialog;
    HRESULT hr = CoCreateInstance(CLSID_FileSaveDialog, nullptr,
                                  CLSCTX_INPROC_SERVER,
                                  IID_PPV_ARGS(dialog.GetAddressOf()));
    if (FAILED(hr)) return hr;
    hr = dialog->SetOptions(FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST |
                            FOS_OVERWRITEPROMPT | FOS_NOCHANGEDIR |
                            FOS_DONTADDTORECENT);
    if (FAILED(hr)) return hr;
    dialog->SetTitle(request.png.empty() ? L"另存为" : L"保存标注副本");
    const auto separator = request.name.find_last_of(L"/\\:");
    const auto filename = request.name.substr(separator + 1);
    const auto extension = filename.find_last_of(L'.');
    if (!request.png.empty()) {
      const COMDLG_FILTERSPEC filter{L"PNG 图片", L"*.png"};
      if (FAILED(hr = dialog->SetFileTypes(1, &filter)) ||
          FAILED(hr = dialog->SetDefaultExtension(L"png"))) return hr;
    } else if (extension != std::wstring::npos &&
        _wcsicmp(filename.c_str() + extension, L".zip") == 0) {
      const COMDLG_FILTERSPEC filters[] = {
          {L"ZIP 压缩包", L"*.zip"}, {L"所有文件", L"*.*"}};
      hr = dialog->SetFileTypes(2, filters);
      if (FAILED(hr)) return hr;
      hr = dialog->SetDefaultExtension(L"zip");
      if (FAILED(hr)) return hr;
    }
    hr = dialog->SetFileName(filename.c_str());
    if (FAILED(hr)) return hr;
    if (cancelled || !IsWindow(owner)) return kCancelled;
    hr = dialog->Show(owner);
    if (FAILED(hr)) return hr;
    ComPtr<IShellItem> result;
    hr = dialog->GetResult(result.GetAddressOf());
    if (FAILED(hr)) return hr;
    destination = ItemPath(result.Get());
  }
  if (cancelled) return kCancelled;
  if (destination.empty()) return HRESULT_FROM_WIN32(ERROR_INVALID_NAME);
  if (_wcsicmp(request.path.c_str(), destination.c_str()) == 0) {
    return request.png.empty() ? S_OK : HRESULT_FROM_WIN32(ERROR_ALREADY_EXISTS);
  }
  if (!request.png.empty()) return SaveMarkup(destination, request.png);
  return CopyFileW(request.path.c_str(), destination.c_str(), FALSE)
             ? S_OK : HRESULT_FROM_WIN32(GetLastError());
}

HRESULT Launch(HWND owner, const ShellTask::Request& request) {
  if (request.kind == Kind::release) {
    if (!PortableUpdate::IsReleaseUrl(request.path)) return E_INVALIDARG;
  } else {
    const DWORD attr = GetFileAttributesW(request.path.c_str());
    if (attr == INVALID_FILE_ATTRIBUTES) return HRESULT_FROM_WIN32(GetLastError());
    if (((attr & FILE_ATTRIBUTE_DIRECTORY) != 0) !=
        (request.kind == Kind::openFolder)) {
      return HRESULT_FROM_WIN32(ERROR_INVALID_NAME);
    }
  }
  SHELLEXECUTEINFOW info{};
  info.cbSize = sizeof(info);
  info.fMask = SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI;
  info.hwnd = owner;
  info.lpVerb = L"open";
  info.lpFile = request.path.c_str();
  info.nShow = SW_SHOWNORMAL;
  return ShellExecuteExW(&info) ? S_OK : HRESULT_FROM_WIN32(GetLastError());
}

HRESULT Run(HWND owner, const ShellTask::Request& request,
            const std::atomic<bool>& cancelled, ShellTask::Result* result) {
  if (cancelled || !IsWindow(owner)) return kCancelled;
  switch (request.kind) {
    case Kind::files:
    case Kind::media:
    case Kind::avatar:
      return PickFiles(owner, request.kind, &result->paths, cancelled);
    case Kind::save:
      return SaveFile(owner, request, cancelled);
    case Kind::copyPng:
      return FileExchange::CopyPng(owner, request.png);
    case Kind::copyFile:
    case Kind::copyImage:
      return FileExchange::Copy(owner, request.path, request.kind == Kind::copyImage);
    case Kind::revealFile:
      return FileExchange::Reveal(request.path);
    case Kind::openWith: {
      OPENASINFO options{request.path.c_str(), nullptr, OAIF_EXEC};
      return SHOpenWithDialog(owner, &options);
    }
    case Kind::update:
      return PortableUpdate::Prepare(request.path, request.name, &result->update);
    case Kind::firewall:
      result->policy = ReadApplicationFirewallStatus();
      return S_OK;
    case Kind::thumbnail:
      result->preview = VideoThumbnail(request.path, request.thumbnail_edge);
      return S_OK;
    case Kind::openFile:
    case Kind::openFolder:
    case Kind::release:
      return Launch(owner, request);
  }
  return E_INVALIDARG;
}
}  // namespace

struct ShellTask::State {
  State(HWND window, Kind kind) : owner(window), result{kind} {}
  const HWND owner;
  Result result;
  std::atomic<bool> cancelled{false};
  std::atomic<bool> ready{false};
  std::atomic<DWORD> thread{0};

  HWND Popup() const {
    // Do not accidentally dismiss a dialog from another operation.
    const HWND popup = GetLastActivePopup(owner);
    if (!popup || popup == owner ||
        GetWindowThreadProcessId(popup, nullptr) != thread.load()) {
      return nullptr;
    }
    return popup;
  }
};

ShellTask::~ShellTask() {
  // A slow shell extension must never block window destruction. The worker
  // owns only plain data, not this object, a Flutter reply or a COM pointer
  // created by a different apartment.
  CancelDialog();
}

bool ShellTask::Start(HWND owner, Request request) {
  if (state_ || !IsWindow(owner)) return false;
  try {
    auto job = std::make_shared<State>(owner, request.kind);
    std::thread([job, request = std::move(request)] {
      job->thread = GetCurrentThreadId();
      const HRESULT init = CoInitializeEx(
          nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
      if (SUCCEEDED(init)) {
        try {
          job->result.status =
              Run(job->owner, request, job->cancelled, &job->result);
        } catch (...) {
          job->result.status = E_FAIL;
        }
        CoUninitialize();
      } else {
        job->result.status = init;
      }
      job->thread = 0;
      job->ready.store(true, std::memory_order_release);
      // Only a wake-up is posted. Even if the HWND disappears or is reused,
      // no stale pointer or reply is ever sent to its successor.
      PostMessageW(job->owner, kFinished, 0, 0);
    }).detach();
    state_ = std::move(job);
    return true;
  } catch (...) {
    return false;
  }
}

std::optional<ShellTask::Result> ShellTask::Take() {
  if (!state_ || !state_->ready.load(std::memory_order_acquire)) {
    return std::nullopt;
  }
  auto job = std::move(state_);
  return std::move(job->result);
}

void ShellTask::ActivateDialog() const {
  if (state_) {
    if (const HWND popup = state_->Popup()) SetForegroundWindow(popup);
  }
}

void ShellTask::CancelDialog() const {
  if (!state_) return;
  state_->cancelled = true;
  if (const HWND popup = state_->Popup()) PostMessageW(popup, WM_CLOSE, 0, 0);
}
