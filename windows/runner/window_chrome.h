#ifndef RUNNER_WINDOW_CHROME_H_
#define RUNNER_WINDOW_CHROME_H_

#include <windows.h>
#include <functional>
#include <optional>

class WindowChrome {
 public:
  using Observer = std::function<void(bool maximized, bool hovered, bool pressed)>;
  WindowChrome(HWND window, HWND view, Observer observer);
  ~WindowChrome();
  bool SetCustom(bool enabled, int height, int button_width);
  void SetToolbarWidth(int width, int trailing = 0) {
    toolbar_width_ = width;
    trailing_width_ = trailing;
  }
  std::optional<LRESULT> Handle(UINT message, WPARAM wparam, LPARAM lparam);

 private:
  static LRESULT CALLBACK ViewProc(HWND view, UINT msg, WPARAM wparam,
                                   LPARAM lparam, UINT_PTR id, DWORD_PTR data);
  LRESULT HitTest(POINT screen) const;
  void Update(bool hovered, bool pressed);

  HWND window_;
  HWND view_;
  Observer observer_;
  bool enabled_ = false;
  bool maximized_ = false;
  bool hovered_ = false;
  bool pressed_ = false;
  int height_ = 0;
  int button_width_ = 0;
  int toolbar_width_ = 0;
  int trailing_width_ = 0;
};
#endif  // RUNNER_WINDOW_CHROME_H_
