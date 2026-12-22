// A plug-in's window on Windows: a tool window owned by the game's (so it stays in front of it, and goes with it when it
// is minimised), which hides rather than closes when its close button is pressed. The plug-in's editor is a child of
// it. Its messages go through the game's own message loop, as every window on the game's thread does.
//
// It leaves the keyboard with the game, so that the computer keyboard keeps playing while a knob in it is turned: a
// click doesn't make it the active window. Many plug-ins take the keyboard on any click all the same (JUCE's views do),
// and a box of their own clicked to type into has to. They keep it while something in them is typed into, which shows a
// text caret; if nothing is, it goes back to the game as soon as the plug-in has dealt with the click, the button still
// down. That is before Godot tells the game it was gone, unless the plug-in draws itself in a browser (the UADx ones):
// that is a program of its own, and the keyboard is away for some hundredths of a second. The game holds its notes
// that long (main.gd), and is given the note keys pressed or let go meanwhile.

#include "plugin_window.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <string>

namespace sr {
namespace {

const wchar_t* const kClassName = L"StudioSimPluginWindow";

std::wstring wide(const std::string& utf8) {
    if (utf8.empty()) return {};
    const int n = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), int(utf8.size()), nullptr, 0);
    std::wstring out(size_t(std::max(n, 0)), L'\0');
    if (n > 0) MultiByteToWideChar(CP_UTF8, 0, utf8.data(), int(utf8.size()), out.data(), n);
    return out;
}

const UINT_PTR kKeyboardTimer = 1;     // a few times a second: where the keyboard should be
const UINT kSettleKeyboard = WM_APP + 1;  // posted, to look at that once what is being dealt with is done

// Whether something in a plug-in's window is being typed into: a text caret in it, as a text box shows (the system's
// own, and JUCE's, which makes one for the system's text input while one of its boxes has the keyboard).
bool typingIn(HWND window) {
    GUITHREADINFO info{};
    info.cbSize = sizeof(info);
    if (!GetGUIThreadInfo(GetCurrentThreadId(), &info) || !info.hwndCaret) return false;
    return info.hwndCaret == window || IsChild(window, info.hwndCaret) != FALSE;
}

// Whether a menu of the system's is open (a plug-in's, which the keyboard moving would close).
bool inMenu() {
    GUITHREADINFO info{};
    info.cbSize = sizeof(info);
    return GetGUIThreadInfo(GetCurrentThreadId(), &info) && (info.flags & (GUI_INMENUMODE | GUI_POPUPMENUMODE | GUI_SYSTEMMENUMODE));
}

// The keys that can be notes (letters, digits and punctuation), as they were when the keyboard was last taken.
bool g_down[256] = {};
ULONGLONG g_taken_at = 0;
const ULONGLONG kBriefly = 150;  // ms: away longer than this, what was pressed was meant for the plug-in

bool canBeNote(int vk) { return (vk >= '0' && vk <= 'Z') || (vk >= VK_OEM_1 && vk <= VK_OEM_8); }
// (By the presses handed out so far, not the key itself: one pressed just as the plug-in is clicked is still on its way.)
bool isDown(int vk) { return (GetKeyState(vk) & 0x8000) != 0; }

void keyboardTaken() {
    g_taken_at = GetTickCount64();
    for (int vk = 0; vk < 256; ++vk) g_down[vk] = canBeNote(vk) && isDown(vk);
}

// The keys let go while the keyboard was away, and if it was only briefly, those pressed, given to the game: it would
// never hear of them.
void passOnKeys(HWND game) {
    const bool briefly = GetTickCount64() - g_taken_at < kBriefly;
    for (int vk = 0; vk < 256; ++vk) {
        if (!canBeNote(vk) || g_down[vk] == isDown(vk)) continue;
        const LPARAM scan = LPARAM(MapVirtualKeyW(UINT(vk), MAPVK_VK_TO_VSC)) << 16;
        if (g_down[vk]) PostMessageW(game, WM_KEYUP, WPARAM(vk), scan | 0xC0000001);
        else if (briefly) PostMessageW(game, WM_KEYDOWN, WPARAM(vk), scan | 1);
        g_down[vk] = !g_down[vk];
    }
}

// The keyboard back with the game, if the plug-in's window has it and nothing in it is being typed into (a knob of a
// plug-in that takes the keyboard on every click, say). The mouse stays with the knob being turned.
void settleKeyboard(HWND window) {
    if (GetActiveWindow() != window || typingIn(window) || inMenu()) return;
    HWND game = GetWindow(window, GW_OWNER);
    if (!game) return;
    HWND turning = GetCapture();
    SetFocus(game);  // (makes it the active window too)
    if (turning && GetCapture() != turning) SetCapture(turning);
    passOnKeys(game);
}

LRESULT CALLBACK windowProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
    switch (message) {
        case WM_CLOSE:  // its close button hides it: the plug-in, and its editor, stay
            ShowWindow(hwnd, SW_HIDE);
            return 0;
        case WM_MOUSEACTIVATE:  // a click in it (its editor's too, asked first) leaves the game the active window
            return MA_NOACTIVATE;
        case WM_ACTIVATE:  // the plug-in took the keyboard
            if (LOWORD(wparam) != WA_INACTIVE) {
                keyboardTaken();
                PostMessageW(hwnd, kSettleKeyboard, 0, 0);
            }
            break;
        case WM_PARENTNOTIFY:  // a click in the plug-in's editor, about to be dealt with (after typing in it, say)
            if (LOWORD(wparam) == WM_LBUTTONDOWN || LOWORD(wparam) == WM_RBUTTONDOWN) PostMessageW(hwnd, kSettleKeyboard, 0, 0);
            break;
        case kSettleKeyboard:
            settleKeyboard(hwnd);
            return 0;
        case WM_TIMER:
            if (wparam == kKeyboardTimer) {
                settleKeyboard(hwnd);
                return 0;
            }
            break;
        default:
            break;
    }
    return DefWindowProcW(hwnd, message, wparam, lparam);
}

void registerClass() {
    static bool registered = false;
    if (registered) return;
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = windowProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    wc.lpszClassName = kClassName;
    registered = RegisterClassExW(&wc) != 0 || GetLastError() == ERROR_CLASS_ALREADY_EXISTS;
}

// The game's window: the visible top-level window of this thread that isn't one of the plug-ins'.
HWND gameWindow() {
    struct Found {
        HWND hwnd = nullptr;
    } found;
    EnumThreadWindows(
        GetCurrentThreadId(),
        [](HWND hwnd, LPARAM data) -> BOOL {
            wchar_t name[64] = {};
            GetClassNameW(hwnd, name, 64);
            if (IsWindowVisible(hwnd) && std::wstring(name) != kClassName && GetWindow(hwnd, GW_OWNER) == nullptr) {
                reinterpret_cast<Found*>(data)->hwnd = hwnd;
                return FALSE;
            }
            return TRUE;
        },
        reinterpret_cast<LPARAM>(&found));
    return found.hwnd;
}

const DWORD kStyle = WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX | WS_CLIPCHILDREN;
const DWORD kExStyle = WS_EX_TOOLWINDOW;

class WinPluginWindow final : public PluginWindow {
public:
    WinPluginWindow(int width, int height) {
        registerClass();
        RECT r{0, 0, std::max(width, 120), std::max(height, 60)};
        AdjustWindowRectEx(&r, kStyle, FALSE, kExStyle);
        hwnd_ = CreateWindowExW(kExStyle, kClassName, L"Plug-in", kStyle, CW_USEDEFAULT, CW_USEDEFAULT, r.right - r.left,
                                r.bottom - r.top, gameWindow(), nullptr, GetModuleHandleW(nullptr), nullptr);
        if (hwnd_) SetTimer(hwnd_, kKeyboardTimer, 250, nullptr);
    }

    ~WinPluginWindow() override {
        if (hwnd_) DestroyWindow(hwnd_);
    }

    bool ok() const { return hwnd_ != nullptr; }
    void* nativeView() override { return hwnd_; }

    void setContentSize(int width, int height) override {
        RECT r{0, 0, std::max(width, 60), std::max(height, 30)};
        AdjustWindowRectEx(&r, kStyle, FALSE, kExStyle);
        SetWindowPos(hwnd_, nullptr, 0, 0, r.right - r.left, r.bottom - r.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    }

    void show(const std::string& title) override {
        SetWindowTextW(hwnd_, wide(title.empty() ? std::string("Plug-in") : title).c_str());
        ShowWindow(hwnd_, SW_SHOWNOACTIVATE);  // in front, leaving the keyboard with the game
    }

    void hide() override { ShowWindow(hwnd_, SW_HIDE); }
    bool visible() const override { return IsWindowVisible(hwnd_) != FALSE; }

    double scale() const override {
        HDC dc = GetDC(hwnd_);
        const double dpi = dc ? GetDeviceCaps(dc, LOGPIXELSX) : 96.0;
        if (dc) ReleaseDC(hwnd_, dc);
        return dpi / 96.0;
    }

    void place(double above_bottom) override {
        HWND game = GetWindow(hwnd_, GW_OWNER);
        if (!game) return;
        RECT content{}, mine{};
        GetClientRect(game, &content);
        MapWindowPoints(game, nullptr, reinterpret_cast<POINT*>(&content), 2);
        GetWindowRect(hwnd_, &mine);
        const int w = mine.right - mine.left, h = mine.bottom - mine.top;
        int x = (content.left + content.right) / 2 - w / 2;
        int y = content.bottom - int((content.bottom - content.top) * std::clamp(above_bottom, 0.0, 1.0)) - h;
        MONITORINFO monitor{};
        monitor.cbSize = sizeof(monitor);
        if (GetMonitorInfoW(MonitorFromWindow(game, MONITOR_DEFAULTTONEAREST), &monitor)) {
            const RECT& work = monitor.rcWork;
            x = std::max<int>(std::min<int>(x, work.right - w), work.left);
            y = std::max<int>(std::min<int>(y, work.bottom - h), work.top);
        }
        SetWindowPos(hwnd_, nullptr, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
    }

private:
    HWND hwnd_ = nullptr;
};

}  // namespace

std::unique_ptr<PluginWindow> PluginWindow::make(int width, int height) {
    auto window = std::make_unique<WinPluginWindow>(width, height);
    if (!window->ok()) return nullptr;
    return window;
}

const char* PluginWindow::platformType() { return "HWND"; }

}  // namespace sr
