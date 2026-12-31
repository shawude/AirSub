#include "file_exchange.h"

#include <shlobj.h>
#include <wincodec.h>
#include <wrl/client.h>

#include <cstring>
#include <memory>

namespace {
using Microsoft::WRL::ComPtr;
using Memory = std::unique_ptr<void, decltype(&GlobalFree)>;

Memory Allocate(SIZE_T bytes) {
  return Memory(GlobalAlloc(GHND, bytes), GlobalFree);
}

// Publish a Unicode file list for Explorer and upload controls. For images
// also offer a bitmap to editors which don't accept files.
Memory FileList(const std::wstring& path) {
  const size_t size = path.size() * sizeof(wchar_t);
  auto block = Allocate(sizeof(DROPFILES) + size + 2 * sizeof(wchar_t));
  auto* files = static_cast<DROPFILES*>(GlobalLock(block.get()));
  if (!files) return Memory(nullptr, GlobalFree);
  files->pFiles = sizeof(DROPFILES);
  files->fWide = TRUE;
  std::memcpy(files + 1, path.data(), size);
  GlobalUnlock(block.get());
  return block;
}

WICBitmapTransformOptions Orientation(IWICBitmapFrameDecode* frame) {
  ComPtr<IWICMetadataQueryReader> reader;
  if (FAILED(frame->GetMetadataQueryReader(&reader))) return WICBitmapTransformRotate0;
  PROPVARIANT value{};
  UINT tag = 1;
  if (SUCCEEDED(reader->GetMetadataByName(L"/app1/ifd/{ushort=274}", &value)) &&
      value.vt == VT_UI2) {
    tag = value.uiVal;
  }
  PropVariantClear(&value);
  switch (tag) {
    case 2: return WICBitmapTransformFlipHorizontal;
    case 3: return WICBitmapTransformRotate180;
    case 4: return WICBitmapTransformFlipVertical;
    case 5: return static_cast<WICBitmapTransformOptions>(
        WICBitmapTransformRotate90 | WICBitmapTransformFlipHorizontal);
    case 6: return WICBitmapTransformRotate90;
    case 7: return static_cast<WICBitmapTransformOptions>(
        WICBitmapTransformRotate90 | WICBitmapTransformFlipVertical);
    case 8: return WICBitmapTransformRotate270;
    default: return WICBitmapTransformRotate0;
  }
}

Memory BitmapFromDecoder(IWICImagingFactory* factory, IWICBitmapDecoder* decoder) {
  Memory none(nullptr, GlobalFree);
  ComPtr<IWICBitmapFrameDecode> frame;
  if (FAILED(decoder->GetFrame(0, &frame))) return none;
  UINT w = 0, h = 0;
  if (FAILED(frame->GetSize(&w, &h)) || !w || !h ||
      static_cast<UINT64>(w) * h > 25000000) return none;
  ComPtr<IWICBitmapFlipRotator> rotated;
  IWICBitmapSource* source = frame.Get();
  const auto transform = Orientation(frame.Get());
  if (transform != WICBitmapTransformRotate0) {
    if (FAILED(factory->CreateBitmapFlipRotator(&rotated)) ||
        FAILED(rotated->Initialize(source, transform)) ||
        FAILED(rotated->GetSize(&w, &h))) return none;
    source = rotated.Get();
  }
  ComPtr<IWICFormatConverter> converter;
  if (FAILED(factory->CreateFormatConverter(&converter)) ||
      FAILED(converter->Initialize(source, GUID_WICPixelFormat32bppBGRA,
          WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom))) return none;
  const UINT length = w * h * 4;
  auto block = Allocate(sizeof(BITMAPINFOHEADER) + length);
  auto* header = static_cast<BITMAPINFOHEADER*>(GlobalLock(block.get()));
  if (!header) return none;
  header->biSize = sizeof(BITMAPINFOHEADER);
  header->biWidth = static_cast<LONG>(w);
  header->biHeight = -static_cast<LONG>(h);
  header->biPlanes = 1;
  header->biBitCount = 32;
  header->biCompression = BI_RGB;
  header->biSizeImage = length;
  const auto hr = converter->CopyPixels(nullptr, w * 4, length,
                                       reinterpret_cast<BYTE*>(header + 1));
  GlobalUnlock(block.get());
  if (FAILED(hr)) return none;
  return block;
}

Memory Bitmap(const std::wstring& path) {
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IWICBitmapDecoder> decoder;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
      FAILED(factory->CreateDecoderFromFilename(path.c_str(), nullptr, GENERIC_READ,
          WICDecodeMetadataCacheOnDemand, &decoder))) return Memory(nullptr, GlobalFree);
  return BitmapFromDecoder(factory.Get(), decoder.Get());
}
}  // namespace

namespace FileExchange {
// An edit is a flattened image. Do not also offer CF_HDROP for its source:
// file-aware targets must never receive the uncropped or unredacted original.
HRESULT CopyPng(HWND owner, const std::vector<uint8_t>& png) {
  if (png.empty() || png.size() > MAXDWORD) return E_INVALIDARG;
  ComPtr<IWICImagingFactory> factory;
  ComPtr<IWICStream> stream;
  ComPtr<IWICBitmapDecoder> decoder;
  if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
      FAILED(factory->CreateStream(&stream)) ||
      FAILED(stream->InitializeFromMemory(const_cast<BYTE*>(png.data()),
                                         static_cast<DWORD>(png.size()))) ||
      FAILED(factory->CreateDecoderFromStream(stream.Get(), nullptr,
                        WICDecodeMetadataCacheOnDemand, &decoder))) return E_INVALIDARG;
  auto bitmap = BitmapFromDecoder(factory.Get(), decoder.Get());
  if (!bitmap) return E_FAIL;
  const UINT format = RegisterClipboardFormatW(L"PNG");
  auto encoded = Allocate(png.size());
  if (auto* bytes = GlobalLock(encoded.get())) {
    std::memcpy(bytes, png.data(), png.size());
    GlobalUnlock(encoded.get());
  } else {
    return E_OUTOFMEMORY;
  }
  if (!IsWindow(owner) || !OpenClipboard(owner)) return E_ACCESSDENIED;
  bool copied = false;
  if (EmptyClipboard()) {
    if (format && SetClipboardData(format, encoded.get())) {
      encoded.release();
      copied = true;
    }
    if (SetClipboardData(CF_DIB, bitmap.get())) {
      bitmap.release();
      copied = true;
    }
  }
  CloseClipboard();
  return copied ? S_OK : E_FAIL;
}

HRESULT DragData(const std::wstring& path, IDataObject** data) {
  if (path.empty() || !data) return E_INVALIDARG;
  *data = nullptr;
  ComPtr<IShellItem> item;
  const auto hr = SHCreateItemFromParsingName(path.c_str(), nullptr, IID_PPV_ARGS(&item));
  if (FAILED(hr)) return hr;
  return item->BindToHandler(nullptr, BHID_DataObject, IID_PPV_ARGS(data));
}

HRESULT Drag(HWND owner, const std::wstring& path) {
  if (!IsWindow(owner)) return E_INVALIDARG;
  ComPtr<IDataObject> data;
  HRESULT hr = DragData(path, &data);
  if (FAILED(hr)) return hr;
  if (!(GetAsyncKeyState(VK_LBUTTON) & 0x8000)) return DRAGDROP_S_CANCEL;
  // SHDoDragDrop supplies the Explorer drag source, feedback and Escape
  // handling. Never negotiate a move, even on the same disk.
  ReleaseCapture();
  DragAcceptFiles(owner, FALSE);
  DWORD effect = DROPEFFECT_NONE;
  hr = SHDoDragDrop(owner, data.Get(), nullptr, DROPEFFECT_COPY, &effect);
  if (IsWindow(owner)) DragAcceptFiles(owner, TRUE);
  return hr;
}

HRESULT Copy(HWND owner, const std::wstring& path, bool image) {
  const auto attr = GetFileAttributesW(path.c_str());
  if (attr == INVALID_FILE_ATTRIBUTES) return HRESULT_FROM_WIN32(GetLastError());
  if (attr & FILE_ATTRIBUTE_DIRECTORY) return E_INVALIDARG;
  auto files = FileList(path);
  if (!files) return E_OUTOFMEMORY;
  Memory bitmap(nullptr, GlobalFree);
  if (image) bitmap = Bitmap(path);
  if (!IsWindow(owner) || !OpenClipboard(owner)) return E_ACCESSDENIED;
  HRESULT hr = E_FAIL;
  if (EmptyClipboard() && SetClipboardData(CF_HDROP, files.get())) {
    files.release();
    if (bitmap && SetClipboardData(CF_DIB, bitmap.get())) bitmap.release();
    hr = S_OK;
  }
  CloseClipboard();
  return hr;
}

HRESULT Reveal(const std::wstring& path) {
  PIDLIST_ABSOLUTE item = nullptr;
  HRESULT hr = SHParseDisplayName(path.c_str(), nullptr, &item, 0, nullptr);
  if (FAILED(hr)) return hr;
  hr = SHOpenFolderAndSelectItems(item, 0, nullptr, 0);
  CoTaskMemFree(item);
  return hr;
}
}  // namespace FileExchange
