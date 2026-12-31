#ifndef RUNNER_FILE_EXCHANGE_H_
#define RUNNER_FILE_EXCHANGE_H_

#include <windows.h>
#include <objidl.h>

#include <string>
#include <cstdint>
#include <vector>

namespace FileExchange {
HRESULT DragData(const std::wstring& path, IDataObject** data);
// Drag runs on the window's OLE thread. Clipboard image conversion runs on
// ShellTask's STA worker, so decoding a large photo cannot stall the window.
HRESULT Drag(HWND owner, const std::wstring& path);
HRESULT Copy(HWND owner, const std::wstring& path, bool image);
HRESULT CopyPng(HWND owner, const std::vector<uint8_t>& png);
HRESULT Reveal(const std::wstring& path);
}  // namespace FileExchange

#endif  // RUNNER_FILE_EXCHANGE_H_
