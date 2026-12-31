#include "window_chrome.h"

#include <commctrl.h>
#include <dwmapi.h>
#include <windowsx.h>

#include <algorithm>
#include <utility>

namespace {
constexpr UINT_PTR kViewFrame = 0xA17;
POINT ScreenPoint(LPARAM value) {
  return {GET_X_LPARAM(value), GET_Y_LPARAM(value)};
}
}  // namespace

WindowChrome::WindowChrome(HWND window, HWND view, Observer observer)
    : window_(window), view_(view), observer_(std::move(observer)) {}

WindowChrome::~WindowChrome() {
  if (enabled_ && IsWindow(view_)) {
    RemoveWindowSubclass(view_, ViewProc, kViewFrame);
  }
}

bool WindowChrome::SetCustom(bool enabled, int height, int button_width) {
  if (enabled && (height <= 0 || button_width <= 0)) return false;
  height_ = height;
  button_width_ = button_width;
  if (enabled_ == enabled) return true;

  // Keep WS_OVERLAPPEDWINDOW so Windows retains its resize, snap, system menu
  // and maximize semantics. Only the client rectangle changes.
  if (enabled && !SetWindowSubclass(view_, ViewProc, kViewFrame,
                                     reinterpret_cast<DWORD_PTR>(this))) {
    return false;
  }
  if (pressed_) ReleaseCapture();
  if (!enabled) RemoveWindowSubclass(view_, ViewProc, kViewFrame);
  enabled_ = enabled;
  maximized_ = IsZoomed(window_) != FALSE;
  hovered_ = pressed_ = false;
  MARGINS frame{0, 0, enabled ? 1 : 0, 0};
  DwmExtendFrameIntoClientArea(window_, &frame);
  SetWindowPos(window_, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE |
      SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
  RedrawWindow(window_, nullptr, nullptr, RDW_INVALIDATE | RDW_FRAME | RDW_ALLCHILDREN);
  return true;
}

LRESULT WindowChrome::HitTest(POINT screen) const {
  RECT bounds{};
  GetClientRect(window_, &bounds);
  ScreenToClient(window_, &screen);
  const UINT dpi = GetDpiForWindow(window_);
  const LONG x = screen.x;
  const LONG y = screen.y;
  const LONG right = bounds.right - x;
  if (!IsZoomed(window_)) {
    const int edge = GetSystemMetricsForDpi(SM_CXSIZEFRAME, dpi) +
                     GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi);
    const bool top = y < edge;
    const bool bottom = y >= bounds.bottom - edge;
    if (x < edge) return top ? HTTOPLEFT : bottom ? HTBOTTOMLEFT : HTLEFT;
    if (right <= edge) return top ? HTTOPRIGHT : bottom ? HTBOTTOMRIGHT : HTRIGHT;
    if (top) return HTTOP;
    if (bottom) return HTBOTTOM;
  }

  if (y >= MulDiv(height_, dpi, 96)) return HTCLIENT;
  // Flutter draws all three buttons. Keep the middle button non-client for
  // the native Windows 11 snap chooser. The other two are regular widgets.
  if (right <= MulDiv(button_width_, dpi, 96)) return HTCLIENT;
  if (right <= MulDiv(2 * button_width_, dpi, 96)) return HTMAXBUTTON;
  if (right <= MulDiv(3 * button_width_ + trailing_width_, dpi, 96)) return HTCLIENT;
  if (x < MulDiv(toolbar_width_, dpi, 96)) return HTCLIENT;
  return HTCAPTION;
}

// The Flutter child normally consumes the entire client area. Only pass
// window management regions back to the top-level window.
LRESULT CALLBACK WindowChrome::ViewProc(HWND view, UINT msg, WPARAM wparam,
                                         LPARAM lparam, UINT_PTR id, DWORD_PTR data) {
  auto self = reinterpret_cast<WindowChrome*>(data);
  if (msg == WM_NCHITTEST && self->enabled_ &&
      self->HitTest(ScreenPoint(lparam)) != HTCLIENT) {
    return HTTRANSPARENT;
  }
  if (msg == WM_NCDESTROY) RemoveWindowSubclass(view, ViewProc, id);
  return DefSubclassProc(view, msg, wparam, lparam);
}

void WindowChrome::Update(bool hovered, bool pressed) {
  const bool zoomed = IsZoomed(window_) != FALSE;
  if (zoomed == maximized_ && hovered == hovered_ && pressed == pressed_) return;
  maximized_ = zoomed;
  hovered_ = hovered;
  pressed_ = pressed;
  observer_(zoomed, hovered, pressed);
}

std::optional<LRESULT> WindowChrome::Handle(UINT message, WPARAM wparam,
                                              LPARAM lparam) {
  if (!enabled_) return std::nullopt;
  switch (message) {
    case WM_NCCALCSIZE: {
      // The RECT is the first member of NCCALCSIZE_PARAMS for wparam==TRUE.
      // Maximized overlapped windows extend a resize border past the display.
      auto* rect = reinterpret_cast<RECT*>(lparam);
      if (IsZoomed(window_)) {
        MONITORINFO info{};
        info.cbSize = sizeof(info);
        if (GetMonitorInfoW(MonitorFromRect(rect, MONITOR_DEFAULTTONEAREST), &info)) {
          RECT visible{};
          if (IntersectRect(&visible, rect, &info.rcWork)) *rect = visible;
        }
      }
      return 0;
    }
    case WM_NCHITTEST:
      return HitTest(ScreenPoint(lparam));
    case WM_NCACTIVATE:
      return DefWindowProcW(window_, message, wparam, -1);
    case WM_NCMOUSEMOVE:
      if (wparam == HTMAXBUTTON && !hovered_) {
        TRACKMOUSEEVENT track{sizeof(TRACKMOUSEEVENT),
                             TME_LEAVE | TME_NONCLIENT, window_, 0};
        TrackMouseEvent(&track);
      }
      Update(wparam == HTMAXBUTTON, pressed_);
      break;
    case WM_NCMOUSELEAVE:
      Update(false, pressed_);
      break;
    case WM_NCLBUTTONDOWN:
    case WM_NCLBUTTONDBLCLK:
      if (wparam == HTMAXBUTTON) {
        SetCapture(window_);
        Update(true, true);
        return 0;
      }
      break;
    case WM_MOUSEMOVE:
    case WM_LBUTTONUP:
      if (pressed_) {
        POINT point = ScreenPoint(lparam);
        ClientToScreen(window_, &point);
        const bool over = HitTest(point) == HTMAXBUTTON;
        if (message == WM_MOUSEMOVE) {
          Update(over, true);
        } else {
          Update(false, false);
          ReleaseCapture();
          if (over) PostMessageW(window_, WM_SYSCOMMAND,
                                 IsZoomed(window_) ? SC_RESTORE : SC_MAXIMIZE, 0);
        }
        return 0;
      }
      break;
    case WM_CANCELMODE:
    case WM_CAPTURECHANGED:
      if (pressed_) Update(false, false);
      break;
    case WM_SIZE:
      if (wparam != SIZE_MINIMIZED) Update(false, false);
      break;
  }
  return std::nullopt;
}
