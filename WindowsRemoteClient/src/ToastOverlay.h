#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <windows.h>
#include <objidl.h>
#include <gdiplus.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <string>

#include "DesktopHelper.h"
#include "ToastIPC.h"

namespace dh {

/// Non-activating, click-through Dynamic-Island-style floating capsule HUD
/// displayed at top-center of the primary Windows monitor for 3-4 seconds.
class ToastOverlay {
public:
    static constexpr const wchar_t* kWindowClassName = L"DynamicHelperRemoteToastCapsuleWnd";

    ToastOverlay() = default;
    ~ToastOverlay() { destroy(); }

    ToastOverlay(const ToastOverlay&) = delete;
    ToastOverlay& operator=(const ToastOverlay&) = delete;

    bool create(HINSTANCE hInst) {
        if (hwnd_) return true;

        Gdiplus::GdiplusStartupInput gdiInput;
        if (Gdiplus::GdiplusStartup(&gdiToken_, &gdiInput, nullptr) == Gdiplus::Ok) {
            gdiStarted_ = true;
        }

        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.lpfnWndProc = wndProcStatic;
        wc.hInstance = hInst;
        wc.lpszClassName = kWindowClassName;
        RegisterClassExW(&wc);

        hwnd_ = CreateWindowExW(
            WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
            kWindowClassName,
            L"",
            WS_POPUP,
            0, 0, 1, 1,
            nullptr, nullptr, hInst, this);
        return hwnd_ != nullptr;
    }

    void destroy() {
        if (hwnd_) {
            KillTimer(hwnd_, kAnimTimerId);
            DestroyWindow(hwnd_);
            hwnd_ = nullptr;
        }
        if (gdiStarted_) {
            Gdiplus::GdiplusShutdown(gdiToken_);
            gdiStarted_ = false;
        }
    }

    void show(const ToastPayload& payload) {
        if (!hwnd_ || !gdiStarted_) return;

        titleW_ = utf8ToWide(payload.title);
        subtitleW_ = utf8ToWide(payload.subtitle);
        tone_ = payload.tone;
        holdDurationMs_ = static_cast<DWORD>(std::clamp(payload.durationMs, 1500, 8000));
        startTick_ = GetTickCount64();
        active_ = true;

        measurePillGeometry();
        renderFrame(0.05f, 0);
        SetWindowPos(hwnd_, HWND_TOPMOST, 0, 0, 0, 0,
                     SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
        SetTimer(hwnd_, kAnimTimerId, 16, nullptr); // ~60fps only while visible
    }

private:
    static constexpr UINT_PTR kAnimTimerId = 301;
    static constexpr DWORD kFadeInMs = 200;
    static constexpr DWORD kFadeOutMs = 280;

    static LRESULT CALLBACK wndProcStatic(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
        ToastOverlay* self = nullptr;
        if (msg == WM_NCCREATE) {
            auto* cs = reinterpret_cast<CREATESTRUCTW*>(lParam);
            self = static_cast<ToastOverlay*>(cs->lpCreateParams);
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
            self->hwnd_ = hwnd;
        } else {
            self = reinterpret_cast<ToastOverlay*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        }
        if (self && msg == WM_TIMER && wParam == kAnimTimerId) {
            self->onAnimTick();
            return 0;
        }
        if (msg == WM_NCHITTEST) {
            return HTTRANSPARENT;
        }
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    static Gdiplus::Color accentColorForTone(ToastTone tone, BYTE alpha = 255) {
        switch (tone) {
            case ToastTone::Success:   return Gdiplus::Color(alpha, 46, 204, 113);  // Green
            case ToastTone::Clipboard: return Gdiplus::Color(alpha, 191, 90, 242);  // Purple
            case ToastTone::Warning:   return Gdiplus::Color(alpha, 255, 159, 10);  // Orange
            default:                   return Gdiplus::Color(alpha, 88, 166, 255);  // Blue
        }
    }

    float getDpiScale() const {
        UINT dpi = GetDpiForWindow(hwnd_);
        if (dpi == 0) dpi = 96;
        return static_cast<float>(dpi) / 96.0f;
    }

    void measurePillGeometry() {
        const float scale = getDpiScale();
        const bool hasSub = !subtitleW_.empty();

        HDC screenDc = GetDC(nullptr);
        Gdiplus::Graphics g(screenDc);
        g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);

        Gdiplus::FontFamily fontFamily(L"Segoe UI");
        Gdiplus::Font titleFont(&fontFamily, 13.0f * scale, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
        Gdiplus::Font subFont(&fontFamily, 11.0f * scale, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);

        Gdiplus::RectF titleBox{}, subBox{};
        Gdiplus::PointF origin(0.0f, 0.0f);
        g.MeasureString(titleW_.c_str(), -1, &titleFont, origin, &titleBox);
        if (hasSub) {
            g.MeasureString(subtitleW_.c_str(), -1, &subFont, origin, &subBox);
        }
        ReleaseDC(nullptr, screenDc);

        const float textW = std::max(titleBox.Width, subBox.Width);
        const float minW = 190.0f * scale;
        const float maxW = 440.0f * scale;
        const float leftPad = 42.0f * scale;
        const float rightPad = 22.0f * scale;

        pillWidth_ = static_cast<int>(std::ceil(std::clamp(leftPad + textW + rightPad, minW, maxW)));
        pillHeight_ = static_cast<int>(std::ceil((hasSub ? 52.0f : 38.0f) * scale));
        shadowPad_ = static_cast<int>(std::ceil(8.0f * scale));
    }

    void onAnimTick() {
        if (!active_) {
            KillTimer(hwnd_, kAnimTimerId);
            ShowWindow(hwnd_, SW_HIDE);
            return;
        }

        const ULONGLONG elapsed = GetTickCount64() - startTick_;
        const ULONGLONG fadeOutStart = static_cast<ULONGLONG>(kFadeInMs) + static_cast<ULONGLONG>(holdDurationMs_);
        const ULONGLONG totalDuration = fadeOutStart + static_cast<ULONGLONG>(kFadeOutMs);

        if (elapsed >= totalDuration) {
            active_ = false;
            KillTimer(hwnd_, kAnimTimerId);
            ShowWindow(hwnd_, SW_HIDE);
            return;
        }

        float opacity = 1.0f;
        int yOffset = 0;
        const float slideDist = 8.0f * getDpiScale();

        if (elapsed < kFadeInMs) {
            float t = static_cast<float>(elapsed) / static_cast<float>(kFadeInMs);
            float ease = 1.0f - (1.0f - t) * (1.0f - t);
            opacity = ease;
            yOffset = static_cast<int>(std::lround(-(1.0f - ease) * slideDist));
        } else if (elapsed > fadeOutStart) {
            float t = static_cast<float>(elapsed - fadeOutStart) / static_cast<float>(kFadeOutMs);
            float ease = t * t;
            opacity = 1.0f - ease;
            yOffset = static_cast<int>(std::lround(-ease * slideDist));
        }

        renderFrame(opacity, yOffset);
    }

    static void addRoundedPillPath(Gdiplus::GraphicsPath& path, float x, float y, float w, float h) {
        const float r = h * 0.5f;
        const float d = r * 2.0f;
        path.AddArc(x, y, d, d, 180.0f, 90.0f);
        path.AddArc(x + w - d, y, d, d, 270.0f, 90.0f);
        path.AddArc(x + w - d, y + h - d, d, d, 0.0f, 90.0f);
        path.AddArc(x, y + h - d, d, d, 90.0f, 90.0f);
        path.CloseFigure();
    }

    void renderFrame(float opacity, int yOffset) {
        const float scale = getDpiScale();
        const int bmpW = pillWidth_ + shadowPad_ * 2;
        const int bmpH = pillHeight_ + shadowPad_ * 2;
        if (bmpW <= 0 || bmpH <= 0) return;

        HDC screenDc = GetDC(nullptr);
        HDC memDc = CreateCompatibleDC(screenDc);

        BITMAPINFO bmi{};
        bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        bmi.bmiHeader.biWidth = bmpW;
        bmi.bmiHeader.biHeight = -bmpH; // top-down DIB
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;
        bmi.bmiHeader.biCompression = BI_RGB;

        void* bits = nullptr;
        HBITMAP hBmp = CreateDIBSection(memDc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
        if (!hBmp || !bits) {
            if (hBmp) DeleteObject(hBmp);
            DeleteDC(memDc);
            ReleaseDC(nullptr, screenDc);
            return;
        }

        HGDIOBJ oldBmp = SelectObject(memDc, hBmp);
        {
            // Render directly into PixelFormat32bppPARGB (true premultiplied alpha required by UpdateLayeredWindow!)
            Gdiplus::Bitmap pArgbBmp(bmpW, bmpH, bmpW * 4, PixelFormat32bppPARGB, static_cast<BYTE*>(bits));
            Gdiplus::Graphics g(&pArgbBmp);
            g.SetSmoothingMode(Gdiplus::SmoothingModeHighQuality);
            g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
            g.Clear(Gdiplus::Color(0, 0, 0, 0));

            const float px = static_cast<float>(shadowPad_);
            const float py = static_cast<float>(shadowPad_);
            const float pw = static_cast<float>(pillWidth_);
            const float ph = static_cast<float>(pillHeight_);

            // Subtle drop shadow
            {
                Gdiplus::GraphicsPath shadowPath;
                addRoundedPillPath(shadowPath, px, py + 2.5f * scale, pw, ph);
                Gdiplus::SolidBrush shadowBrush(Gdiplus::Color(78, 0, 0, 0));
                g.FillPath(&shadowBrush, &shadowPath);
            }

            // Dark frosted capsule body
            Gdiplus::GraphicsPath pillPath;
            addRoundedPillPath(pillPath, px, py, pw, ph);
            Gdiplus::SolidBrush bgBrush(Gdiplus::Color(238, 18, 20, 26));
            g.FillPath(&bgBrush, &pillPath);

            // Crisp translucent glass border
            Gdiplus::Pen borderPen(Gdiplus::Color(52, 255, 255, 255), 1.1f * scale);
            g.DrawPath(&borderPen, &pillPath);

            // Glowing accent status dot on left
            const float dotR = 4.6f * scale;
            const float dotCx = px + 21.0f * scale;
            const float dotCy = py + ph * 0.5f;
            {
                Gdiplus::SolidBrush haloBrush(accentColorForTone(tone_, 68));
                g.FillEllipse(&haloBrush, dotCx - dotR * 1.9f, dotCy - dotR * 1.9f, dotR * 3.8f, dotR * 3.8f);
                Gdiplus::SolidBrush dotBrush(accentColorForTone(tone_, 255));
                g.FillEllipse(&dotBrush, dotCx - dotR, dotCy - dotR, dotR * 2.0f, dotR * 2.0f);
            }

            // Crisp white title + optional subtle subtitle
            Gdiplus::FontFamily fontFamily(L"Segoe UI");
            Gdiplus::Font titleFont(&fontFamily, 13.0f * scale, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
            Gdiplus::Font subFont(&fontFamily, 11.0f * scale, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
            Gdiplus::SolidBrush titleBrush(Gdiplus::Color(250, 248, 250, 252));
            Gdiplus::SolidBrush subBrush(Gdiplus::Color(195, 190, 198, 212));

            Gdiplus::StringFormat fmt;
            fmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
            fmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);

            const float textX = px + 38.0f * scale;
            const float textW = std::max(10.0f, pw - 56.0f * scale);

            if (subtitleW_.empty()) {
                fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
                Gdiplus::RectF rect(textX, py, textW, ph);
                g.DrawString(titleW_.c_str(), -1, &titleFont, rect, &fmt, &titleBrush);
            } else {
                fmt.SetLineAlignment(Gdiplus::StringAlignmentNear);
                Gdiplus::RectF tRect(textX, py + 7.5f * scale, textW, 20.0f * scale);
                Gdiplus::RectF sRect(textX, py + 27.0f * scale, textW, 18.0f * scale);
                g.DrawString(titleW_.c_str(), -1, &titleFont, tRect, &fmt, &titleBrush);
                g.DrawString(subtitleW_.c_str(), -1, &subFont, sRect, &fmt, &subBrush);
            }
        }

        // Position at top-center of primary monitor (expands smoothly right over the mini capsule handle)
        const int screenW = GetSystemMetrics(SM_CXSCREEN);
        const int topMargin = static_cast<int>(std::lround(4.0f * scale));
        POINT dstPt{ (screenW - bmpW) / 2, topMargin + yOffset };
        SIZE wndSize{ bmpW, bmpH };
        POINT srcPt{ 0, 0 };

        BLENDFUNCTION bf{};
        bf.BlendOp = AC_SRC_OVER;
        bf.BlendFlags = 0;
        bf.SourceConstantAlpha = static_cast<BYTE>(std::clamp(opacity, 0.0f, 1.0f) * 255.0f);
        bf.AlphaFormat = AC_SRC_ALPHA;

        UpdateLayeredWindow(hwnd_, screenDc, &dstPt, &wndSize, memDc, &srcPt, 0, &bf, ULW_ALPHA);

        SelectObject(memDc, oldBmp);
        DeleteObject(hBmp);
        DeleteDC(memDc);
        ReleaseDC(nullptr, screenDc);
    }

    HWND hwnd_ = nullptr;
    ULONG_PTR gdiToken_ = 0;
    bool gdiStarted_ = false;

    bool active_ = false;
    ULONGLONG startTick_ = 0;
    DWORD holdDurationMs_ = 3500;
    ToastTone tone_ = ToastTone::Info;
    std::wstring titleW_;
    std::wstring subtitleW_;
    int pillWidth_ = 260;
    int pillHeight_ = 48;
    int shadowPad_ = 8;
};

} // namespace dh

#endif // _WIN32
