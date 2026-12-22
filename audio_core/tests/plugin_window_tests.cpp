// The checks of a plug-in's window on Windows (src/core/plugin_window_win.cpp): who has the keyboard as it is clicked,
// as plugin_panel_tests.mm checks on a Mac. A window stands in for the game's, hearing of the keyboard as Godot does (a
// moment late, by a timer), and three children of the plug-in's for what plug-ins draw in theirs: a knob that takes the
// keyboard on every click (as JUCE's views do), a text box of the system's own, and a box a plug-in draws itself, which
// makes a text caret while it is typed into. The mouse is really moved and clicked, only ever over these windows.
// Run: audio_core/build/Release/plugin_window_tests.exe (two windows come up for a few seconds; leave the mouse alone
// meanwhile. Where they can't be clicked, on a locked screen say, it says so and checks nothing).

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <cstdio>
#include <string>

#include "plugin_window.h"

namespace {

int failures = 0;

void check(bool ok, const std::string& what, const std::string& detail) {
    std::printf("  [%s] %s  (%s)\n", ok ? "pass" : "FAIL", what.c_str(), detail.c_str());
    if (!ok) ++failures;
}

HWND game = nullptr, panel = nullptr, knob = nullptr, field = nullptr, drawn = nullptr;
int game_keys = 0, drawn_keys = 0, drags = 0, captures_lost = 0;
int focus_losses = 0;  // how often the game would have let go of the notes held
bool turning = false;

// The game's window. Godot answers WM_ACTIVATE itself, and tells the game a timer's tick later how things then stand.
LRESULT CALLBACK gameProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
    static bool active = false;
    switch (message) {
        case WM_ACTIVATE:
            active = LOWORD(wparam) != WA_INACTIVE;
            SetTimer(hwnd, 1, USER_TIMER_MINIMUM, nullptr);
            return 0;
        case WM_TIMER:
            KillTimer(hwnd, 1);
            if (!active) ++focus_losses;
            return 0;
        case WM_LBUTTONDOWN:
            SetFocus(hwnd);
            return 0;
        case WM_KILLFOCUS:
            ReleaseCapture();
            return 0;
        case WM_KEYDOWN:
            ++game_keys;
            return 0;
        default:
            return DefWindowProcW(hwnd, message, wparam, lparam);
    }
}

LRESULT CALLBACK knobProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
    switch (message) {
        case WM_LBUTTONDOWN:
            SetCapture(hwnd);
            SetFocus(hwnd);
            SetCapture(hwnd);
            turning = true;
            return 0;
        case WM_MOUSEMOVE:
            if (turning) ++drags;
            return 0;
        case WM_CAPTURECHANGED:
            if (turning && reinterpret_cast<HWND>(lparam) != hwnd) {
                turning = false;
                ++captures_lost;
            }
            return 0;
        case WM_LBUTTONUP:
            turning = false;
            ReleaseCapture();
            return 0;
        default:
            return DefWindowProcW(hwnd, message, wparam, lparam);
    }
}

LRESULT CALLBACK drawnProc(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam) {
    switch (message) {
        case WM_LBUTTONDOWN:
            SetFocus(hwnd);
            CreateCaret(hwnd, nullptr, 1, 12);
            return 0;
        case WM_KILLFOCUS:
            DestroyCaret();
            return 0;
        case WM_KEYDOWN:
            ++drawn_keys;
            return 0;
        default:
            return DefWindowProcW(hwnd, message, wparam, lparam);
    }
}

void pump(int milliseconds) {
    const ULONGLONG until = GetTickCount64() + ULONGLONG(milliseconds);
    do {
        MSG m;
        while (PeekMessageW(&m, nullptr, 0, 0, PM_REMOVE)) {
            TranslateMessage(&m);
            DispatchMessageW(&m);
        }
        Sleep(1);
    } while (GetTickCount64() < until);
}

void button(DWORD flag) {
    INPUT in{};
    in.type = INPUT_MOUSE;
    in.mi.dwFlags = flag;
    SendInput(1, &in, sizeof(in));
}

// The mouse over the middle of a window (and `dy` down). False if something else is in front of it there.
bool over(HWND hwnd, int dy = 0) {
    RECT r{};
    GetWindowRect(hwnd, &r);
    const POINT at{(r.left + r.right) / 2, (r.top + r.bottom) / 2 + dy};
    if (dy == 0 && WindowFromPoint(at) != hwnd) return false;
    SetCursorPos(at.x, at.y);
    pump(20);
    return true;
}

bool press(HWND hwnd) {
    if (!over(hwnd)) return false;
    button(GetSystemMetrics(SM_SWAPBUTTON) ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_LEFTDOWN);
    pump(60);
    return true;
}

void release() {
    button(GetSystemMetrics(SM_SWAPBUTTON) ? MOUSEEVENTF_RIGHTUP : MOUSEEVENTF_LEFTUP);
    pump(60);
}

// A note key, given to whatever has the keyboard, as the system would.
void key() {
    if (HWND focus = GetFocus()) PostMessageW(focus, WM_KEYDOWN, 'A', 0x1E0001);
    pump(20);
}

const char* holder() {
    HWND focus = GetFocus();
    if (GetActiveWindow() == game && focus == game) return "the game";
    if (GetActiveWindow() == panel) return "the plug-in's window";
    return "nothing";
}

HWND make(const wchar_t* name, WNDPROC proc, DWORD style, DWORD ex, int x, int y, int w, int h, HWND parent) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = proc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(GetStockObject(GRAY_BRUSH));
    wc.lpszClassName = name;
    RegisterClassExW(&wc);
    return CreateWindowExW(ex, name, L"The game (a check)", style, x, y, w, h, parent, nullptr, wc.hInstance, nullptr);
}

}  // namespace

int main() {
    std::printf("StudioSim: a plug-in's window and the keyboard\n");
    POINT mouse_was{};
    const bool screen = GetCursorPos(&mouse_was) != FALSE;

    game = make(L"StudioSimCheckGame", gameProc, WS_OVERLAPPEDWINDOW | WS_VISIBLE, WS_EX_TOPMOST, 80, 80, 640, 420, nullptr);
    const auto window = sr::PluginWindow::make(420, 120);
    if (!game || !window) {
        std::printf("  (skipped: no windows can be made here)\n");
        return 0;
    }
    panel = static_cast<HWND>(window->nativeView());
    knob = make(L"StudioSimCheckKnob", knobProc, WS_CHILD | WS_VISIBLE, 0, 10, 10, 100, 100, panel);
    field = CreateWindowExW(0, L"EDIT", L"Preset", WS_CHILD | WS_VISIBLE, 120, 45, 140, 24, panel, nullptr, nullptr, nullptr);
    drawn = make(L"StudioSimCheckDrawn", drawnProc, WS_CHILD | WS_VISIBLE, 0, 270, 10, 140, 100, panel);
    window->show("A plug-in (a check)");
    SetWindowPos(panel, HWND_TOPMOST, 740, 80, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE);
    pump(200);
    if (screen && press(game)) release();  // (a click makes it the active window, whoever was)
    if (std::string(holder()) != "the game" || GetForegroundWindow() != game) {
        std::printf("  (skipped: the checks' window couldn't be clicked; run them again from an unlocked desktop)\n");
        return 0;
    }

    std::printf("\nA knob turned while the keyboard plays\n");
    game_keys = focus_losses = 0;
    key();  // (held)
    bool clicked = press(knob);
    const std::string on_click = holder();
    for (int i = 1; i <= 20; ++i) over(knob, i * 4);  // (out of the knob, and of the window: it follows the mouse still)
    key();
    const std::string on_drag = holder();
    const int keys_held = game_keys, losses_held = focus_losses, drags_held = drags;
    const bool still_turning = turning;
    release();
    pump(400);
    check(clicked && on_click == "the game" && on_drag == "the game",
          "a knob that takes the keyboard as it is clicked leaves it with the game, all the while it is turned",
          "on the click, the keyboard with " + on_click + "; as it turns, with " + on_drag);
    check(clicked && still_turning && drags_held >= 15 && captures_lost == 0, "and it turns as far as it is dragged, out of the window too",
          std::to_string(drags_held) + " moves");
    check(clicked && losses_held == 0, "a note held isn't let go", "the game lost the keyboard " + std::to_string(losses_held) + " times");
    check(clicked && keys_held == 2, "a note key pressed as it turns plays in the game", std::to_string(keys_held) + " of 2 notes reached the game");
    check(std::string(holder()) == "the game", "and so it stays once the knob is let go", std::string("now with ") + holder());

    std::printf("\nTyping in a plug-in's window\n");
    clicked = press(field);
    release();
    pump(400);
    const std::string field_has = holder();
    check(clicked && field_has == "the plug-in's window" && GetFocus() == field, "a text box of the system's own takes the keyboard, and keeps it",
          "the keyboard with " + field_has);
    clicked = press(knob);
    const std::string after_field = holder();
    release();
    check(clicked && after_field == "the game", "a knob clicked next gives it back to the game", "the keyboard with " + after_field);

    clicked = press(drawn);
    release();
    pump(400);
    const std::string drawn_has = holder();
    const int before = game_keys;
    key();
    check(clicked && drawn_has == "the plug-in's window" && drawn_keys == 1 && game_keys == before,
          "a box a plug-in draws itself takes the keyboard while it is typed into, the keys typed going to it and not the game",
          "the keyboard with " + drawn_has + ", " + std::to_string(drawn_keys) + " key typed into it");
    DestroyCaret();  // (typing done: Return pressed, say)
    pump(400);
    check(std::string(holder()) == "the game", "and gives it back to the game once the typing is done", std::string("now with ") + holder());

    SetCursorPos(mouse_was.x, mouse_was.y);
    std::printf("\n%s\n", failures ? "SOME CHECKS FAILED" : "All checks passed");
    return failures ? 1 : 0;
}
