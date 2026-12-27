#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <windows.h>
#include <objidl.h>
#include <gdiplus.h>
#include <ole2.h>
#include <shellapi.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <functional>
#include <string>
#include <vector>

#include "ClipboardSync.h"
#include "DesktopHelper.h"
#include "OleDropHelper.h"
#include "ShelfStore.h"
#include "ToastIPC.h"

namespace dh {

/// Windows Dynamic Island-style top-center mini capsule handle + expandable
/// File Shelf (with native OLE drag-in & DoDragDrop drag-out) & Clipboard History drawer.
class ShelfWindow {
public:
    static constexpr const wchar_t* kHandleClassName = L"DynamicHelperRemoteShelfHandleWnd";
    static constexpr const wchar_t* kDrawerClassName = L"DynamicHelperRemoteShelfDrawerWnd";

    using OpenSettingsCallback = std::function<void()>;

    ShelfWindow() = default;
    ~ShelfWindow() { destroy(); }

    ShelfWindow(const ShelfWindow&) = delete;
    ShelfWindow& operator=(const ShelfWindow&) = delete;

    bool create(HINSTANCE hInst, std::string stateDir, OpenSettingsCallback onOpenSettings) {
        if (handleHwnd_) return true;
        stateDir_ = std::move(stateDir);
        onOpenSettings_ = std::move(onOpenSettings);

        Gdiplus::GdiplusStartupInput gdiInput;
        if (Gdiplus::GdiplusStartup(&gdiToken_, &gdiInput, nullptr) == Gdiplus::Ok) {
            gdiStarted_ = true;
        }

        // 1. Register top-center mini capsule handle
        WNDCLASSEXW hwc{};
        hwc.cbSize = sizeof(hwc);
        hwc.lpfnWndProc = handleWndProcStatic;
        hwc.hInstance = hInst;
        hwc.hCursor = LoadCursorW(nullptr, IDC_HAND);
        hwc.lpszClassName = kHandleClassName;
        RegisterClassExW(&hwc);

        handleHwnd_ = CreateWindowExW(
            WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
            kHandleClassName,
            L"",
            WS_POPUP,
            0, 0, 140, 28,
            nullptr, nullptr, hInst, this);

        // 2. Register expandable Dynamic Shelf drawer
        WNDCLASSEXW dwc{};
        dwc.cbSize = sizeof(dwc);
        dwc.lpfnWndProc = drawerWndProcStatic;
        dwc.hInstance = hInst;
        dwc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        dwc.lpszClassName = kDrawerClassName;
        RegisterClassExW(&dwc);

        drawerHwnd_ = CreateWindowExW(
            WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
            kDrawerClassName,
            L"DynamicHelper 檔案與剪貼簿",
            WS_POPUP,
            0, 0, 460, 360,
            nullptr, nullptr, hInst, this);

        // Register native OLE IDropTarget on BOTH the top capsule handle AND the drawer
        auto onDrop = [this](const std::vector<std::wstring>& paths) {
            ShelfCommand cmd;
            cmd.kind = ShelfCommand::Kind::UploadFiles;
            cmd.paths = paths;
            ShelfStore::publishCommand(stateDir_, cmd);
        };
        if (handleHwnd_) {
            handleDropTarget_ = new FileDropTarget(onDrop);
            RegisterDragDrop(handleHwnd_, handleDropTarget_);
        }
        if (drawerHwnd_) {
            drawerDropTarget_ = new FileDropTarget(onDrop);
            RegisterDragDrop(drawerHwnd_, drawerDropTarget_);
        }

        reloadData();
        if (handleHwnd_) {
            renderHandle();
            ShowWindow(handleHwnd_, SW_SHOWNOACTIVATE);
        }
        return handleHwnd_ != nullptr && drawerHwnd_ != nullptr;
    }

    void destroy() {
        if (handleHwnd_) {
            if (handleDropTarget_) {
                RevokeDragDrop(handleHwnd_);
                handleDropTarget_->Release();
                handleDropTarget_ = nullptr;
            }
            DestroyWindow(handleHwnd_);
            handleHwnd_ = nullptr;
        }
        if (drawerHwnd_) {
            if (drawerDropTarget_) {
                RevokeDragDrop(drawerHwnd_);
                drawerDropTarget_->Release();
                drawerDropTarget_ = nullptr;
            }
            DestroyWindow(drawerHwnd_);
            drawerHwnd_ = nullptr;
        }
        if (gdiStarted_) {
            Gdiplus::GdiplusShutdown(gdiToken_);
            gdiStarted_ = false;
        }
    }

    void setConnected(bool connected) {
        if (connected_ == connected) return;
        connected_ = connected;
        renderHandle();
    }

    void reloadData() {
        ShelfStore::loadSnapshot(stateDir_, files_, clips_);
        clampScroll();
        renderHandle();
        if (drawerVisible_ && drawerHwnd_) {
            InvalidateRect(drawerHwnd_, nullptr, FALSE);
        }
    }

    void toggleDrawer(int preferredTab = -1) {
        if (!drawerHwnd_) return;
        if (preferredTab == 0 || preferredTab == 1) {
            activeTab_ = preferredTab;
            scrollOffset_ = 0;
        }
        if (drawerVisible_) {
            hideDrawer();
        } else {
            showDrawer();
        }
    }

    void showDrawer() {
        if (!drawerHwnd_) return;
        reloadData();
        const float scale = getDpiScale(drawerHwnd_);
        const int w = static_cast<int>(std::lround(456.0f * scale));
        const int h = static_cast<int>(std::lround(362.0f * scale));
        const int screenW = GetSystemMetrics(SM_CXSCREEN);
        const int x = (screenW - w) / 2;
        const int y = static_cast<int>(std::lround(38.0f * scale));

        SetWindowPos(drawerHwnd_, HWND_TOPMOST, x, y, w, h, SWP_SHOWWINDOW);
        // Apply rounded window region for crisp pill-card silhouette
        const int radius = static_cast<int>(std::lround(28.0f * scale));
        HRGN rgn = CreateRoundRectRgn(0, 0, w + 1, h + 1, radius, radius);
        SetWindowRgn(drawerHwnd_, rgn, TRUE);

        drawerVisible_ = true;
        SetForegroundWindow(drawerHwnd_);
        InvalidateRect(drawerHwnd_, nullptr, FALSE);
    }

    void hideDrawer() {
        if (drawerHwnd_ && drawerVisible_) {
            ShowWindow(drawerHwnd_, SW_HIDE);
            drawerVisible_ = false;
            hoveredRow_ = -1;
            hoveredRemoveRow_ = -1;
        }
    }

private:
    static constexpr int kMenuCopyFile = 3001;
    static constexpr int kMenuShowInExplorer = 3002;
    static constexpr int kMenuRemoveFile = 3003;

    float getDpiScale(HWND hwnd) const {
        UINT dpi = hwnd ? GetDpiForWindow(hwnd) : 96;
        if (dpi == 0) dpi = 96;
        return static_cast<float>(dpi) / 96.0f;
    }

    static void addRoundRect(Gdiplus::GraphicsPath& path, float x, float y, float w, float h, float r) {
        const float d = std::min(r * 2.0f, std::min(w, h));
        path.AddArc(x, y, d, d, 180.0f, 90.0f);
        path.AddArc(x + w - d, y, d, d, 270.0f, 90.0f);
        path.AddArc(x + w - d, y + h - d, d, d, 0.0f, 90.0f);
        path.AddArc(x, y + h - d, d, d, 90.0f, 90.0f);
        path.CloseFigure();
    }

    void renderHandle() {
        if (!handleHwnd_ || !gdiStarted_) return;
        const float scale = getDpiScale(handleHwnd_);
        const int pillW = static_cast<int>(std::lround((files_.empty() ? 132.0f : 124.0f) * scale));
        const int pillH = static_cast<int>(std::lround(24.0f * scale));
        const int pad = static_cast<int>(std::lround(4.0f * scale));
        const int bmpW = pillW + pad * 2;
        const int bmpH = pillH + pad * 2;

        HDC screenDc = GetDC(nullptr);
        HDC memDc = CreateCompatibleDC(screenDc);
        BITMAPINFO bmi{};
        bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        bmi.bmiHeader.biWidth = bmpW;
        bmi.bmiHeader.biHeight = -bmpH;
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
            Gdiplus::Bitmap pArgbBmp(bmpW, bmpH, bmpW * 4, PixelFormat32bppPARGB, static_cast<BYTE*>(bits));
            Gdiplus::Graphics g(&pArgbBmp);
            g.SetSmoothingMode(Gdiplus::SmoothingModeHighQuality);
            g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
            g.Clear(Gdiplus::Color(0, 0, 0, 0));

            const float px = static_cast<float>(pad);
            const float py = static_cast<float>(pad);
            const float pw = static_cast<float>(pillW);
            const float ph = static_cast<float>(pillH);

            Gdiplus::GraphicsPath pill;
            addRoundRect(pill, px, py, pw, ph, ph * 0.5f);

            const BYTE bgAlpha = handleHovered_ ? 245 : 210;
            Gdiplus::SolidBrush bg(Gdiplus::Color(bgAlpha, 18, 20, 26));
            g.FillPath(&bg, &pill);

            Gdiplus::Pen rim(Gdiplus::Color(handleHovered_ ? 95 : 52, 255, 255, 255), 1.0f * scale);
            g.DrawPath(&rim, &pill);

            // Status dot
            const float dotR = 3.6f * scale;
            const float dotCx = px + 14.0f * scale;
            const float dotCy = py + ph * 0.5f;
            Gdiplus::Color dotCol = connected_
                ? Gdiplus::Color(255, 46, 204, 113)
                : Gdiplus::Color(255, 88, 166, 255);
            Gdiplus::SolidBrush dotBrush(dotCol);
            g.FillEllipse(&dotBrush, dotCx - dotR, dotCy - dotR, dotR * 2.0f, dotR * 2.0f);

            // Compact label
            std::wstring label = files_.empty()
                ? L"DynamicHelper"
                : (L"檔案區 (" + std::to_wstring(files_.size()) + L")");
            Gdiplus::FontFamily ff(L"Segoe UI");
            Gdiplus::Font font(&ff, 11.0f * scale, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
            Gdiplus::SolidBrush txt(Gdiplus::Color(245, 244, 247, 252));
            Gdiplus::StringFormat fmt;
            fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
            fmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
            Gdiplus::RectF r(px + 24.0f * scale, py, pw - 30.0f * scale, ph);
            g.DrawString(label.c_str(), -1, &font, r, &fmt, &txt);
        }

        const int screenW = GetSystemMetrics(SM_CXSCREEN);
        const int topY = static_cast<int>(std::lround(4.0f * scale));
        POINT dstPt{ (screenW - bmpW) / 2, topY };
        SIZE wndSize{ bmpW, bmpH };
        POINT srcPt{ 0, 0 };
        BLENDFUNCTION bf{};
        bf.BlendOp = AC_SRC_OVER;
        bf.SourceConstantAlpha = 255;
        bf.AlphaFormat = AC_SRC_ALPHA;
        UpdateLayeredWindow(handleHwnd_, screenDc, &dstPt, &wndSize, memDc, &srcPt, 0, &bf, ULW_ALPHA);

        SelectObject(memDc, oldBmp);
        DeleteObject(hBmp);
        DeleteDC(memDc);
        ReleaseDC(nullptr, screenDc);
    }

    // Layout metrics for the drawer
    struct DrawerLayout {
        int w = 456, h = 362;
        float s = 1.0f;
        RECT tabFiles{};
        RECT tabClips{};
        RECT btnClear{};
        RECT btnSettings{};
        RECT btnClose{};
        RECT listArea{};
        int rowHeight = 52;
        int rowGap = 6;
    };

    DrawerLayout computeLayout() const {
        DrawerLayout L{};
        RECT rc{};
        GetClientRect(drawerHwnd_, &rc);
        L.w = rc.right - rc.left;
        L.h = rc.bottom - rc.top;
        L.s = getDpiScale(drawerHwnd_);
        auto sc = [&](float v) { return static_cast<int>(std::lround(v * L.s)); };

        const int pad = sc(14);
        const int topY = sc(12);
        const int btnH = sc(28);

        L.tabFiles = { pad, topY, pad + sc(118), topY + btnH };
        L.tabClips = { L.tabFiles.right + sc(8), topY, L.tabFiles.right + sc(8) + sc(96), topY + btnH };

        L.btnClose = { L.w - pad - sc(28), topY, L.w - pad, topY + btnH };
        L.btnSettings = { L.btnClose.left - sc(6) - sc(50), topY, L.btnClose.left - sc(6), topY + btnH };
        L.btnClear = { L.btnSettings.left - sc(6) - sc(50), topY, L.btnSettings.left - sc(6), topY + btnH };

        L.listArea = { pad, topY + btnH + sc(12), L.w - pad, L.h - sc(32) };
        L.rowHeight = sc(52);
        L.rowGap = sc(6);
        return L;
    }

    int totalItemsCount() const {
        return (activeTab_ == 0) ? static_cast<int>(files_.size()) : static_cast<int>(clips_.size());
    }

    void clampScroll() {
        if (!drawerHwnd_) return;
        DrawerLayout L = computeLayout();
        const int count = totalItemsCount();
        const int contentH = count * (L.rowHeight + L.rowGap);
        const int viewH = std::max(1, static_cast<int>(L.listArea.bottom - L.listArea.top));
        const int maxScroll = std::max(0, contentH - viewH);
        scrollOffset_ = std::clamp(scrollOffset_, 0, maxScroll);
    }

    RECT rowRectAt(const DrawerLayout& L, int index) const {
        const int y = L.listArea.top + index * (L.rowHeight + L.rowGap) - scrollOffset_;
        return RECT{ L.listArea.left, y, L.listArea.right, y + L.rowHeight };
    }

    RECT rowRemoveRect(const DrawerLayout& L, const RECT& rowRc) const {
        const int sz = static_cast<int>(std::lround(24.0f * L.s));
        const int margin = static_cast<int>(std::lround(10.0f * L.s));
        const int cx = rowRc.right - margin - sz;
        const int cy = (rowRc.top + rowRc.bottom - sz) / 2;
        return RECT{ cx, cy, cx + sz, cy + sz };
    }

    int hitTestRow(POINT pt, bool* outOnRemoveBtn = nullptr) const {
        if (outOnRemoveBtn) *outOnRemoveBtn = false;
        DrawerLayout L = computeLayout();
        if (!PtInRect(&L.listArea, pt)) return -1;
        const int count = totalItemsCount();
        for (int i = 0; i < count; ++i) {
            RECT r = rowRectAt(L, i);
            if (PtInRect(&r, pt)) {
                if (activeTab_ == 0 && outOnRemoveBtn) {
                    RECT rm = rowRemoveRect(L, r);
                    *outOnRemoveBtn = (PtInRect(&rm, pt) != FALSE);
                }
                return i;
            }
        }
        return -1;
    }

    void paintDrawer(HDC hdc) {
        if (!gdiStarted_) return;
        DrawerLayout L = computeLayout();
        if (L.w <= 0 || L.h <= 0) return;

        // Double-buffered paint for flicker-free rendering
        HDC memDc = CreateCompatibleDC(hdc);
        HBITMAP hBmp = CreateCompatibleBitmap(hdc, L.w, L.h);
        HGDIOBJ oldBmp = SelectObject(memDc, hBmp);

        {
            Gdiplus::Graphics g(memDc);
            g.SetSmoothingMode(Gdiplus::SmoothingModeHighQuality);
            g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);

            // Background card
            g.Clear(Gdiplus::Color(255, 20, 22, 28));
            Gdiplus::GraphicsPath borderPath;
            addRoundRect(borderPath, 0.5f, 0.5f, static_cast<float>(L.w) - 1.5f, static_cast<float>(L.h) - 1.5f, 14.0f * L.s);
            Gdiplus::Pen borderPen(Gdiplus::Color(55, 255, 255, 255), 1.2f * L.s);
            g.DrawPath(&borderPen, &borderPath);

            Gdiplus::FontFamily ff(L"Segoe UI");
            Gdiplus::Font tabFont(&ff, 12.0f * L.s, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
            Gdiplus::Font smallBtnFont(&ff, 11.5f * L.s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
            Gdiplus::Font titleFont(&ff, 12.5f * L.s, Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
            Gdiplus::Font subFont(&ff, 11.0f * L.s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
            Gdiplus::StringFormat centerFmt;
            centerFmt.SetAlignment(Gdiplus::StringAlignmentCenter);
            centerFmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
            centerFmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);

            auto drawPillButton = [&](const RECT& rc, const std::wstring& text, bool active, const Gdiplus::Font& fnt) {
                Gdiplus::GraphicsPath p;
                addRoundRect(p, static_cast<float>(rc.left), static_cast<float>(rc.top),
                             static_cast<float>(rc.right - rc.left), static_cast<float>(rc.bottom - rc.top), 8.0f * L.s);
                Gdiplus::SolidBrush fill(active ? Gdiplus::Color(255, 48, 120, 230) : Gdiplus::Color(255, 36, 40, 50));
                g.FillPath(&fill, &p);
                Gdiplus::SolidBrush txt(active ? Gdiplus::Color(255, 255, 255, 255) : Gdiplus::Color(220, 210, 216, 226));
                Gdiplus::RectF rf(static_cast<float>(rc.left), static_cast<float>(rc.top),
                                  static_cast<float>(rc.right - rc.left), static_cast<float>(rc.bottom - rc.top));
                g.DrawString(text.c_str(), -1, &fnt, rf, &centerFmt, &txt);
            };

            drawPillButton(L.tabFiles, L"檔案拖曳區 (" + std::to_wstring(files_.size()) + L")", activeTab_ == 0, tabFont);
            drawPillButton(L.tabClips, L"剪貼簿 (" + std::to_wstring(clips_.size()) + L")", activeTab_ == 1, tabFont);
            drawPillButton(L.btnClear, L"清空", false, smallBtnFont);
            drawPillButton(L.btnSettings, L"設定", false, smallBtnFont);
            drawPillButton(L.btnClose, L"✕", false, smallBtnFont);

            // Clip region for scrollable body
            Gdiplus::Rect clipRect(L.listArea.left, L.listArea.top,
                                   L.listArea.right - L.listArea.left,
                                   L.listArea.bottom - L.listArea.top);
            g.SetClip(clipRect);

            Gdiplus::StringFormat leftFmt;
            leftFmt.SetLineAlignment(Gdiplus::StringAlignmentNear);
            leftFmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
            leftFmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);

            if (activeTab_ == 0) {
                if (files_.empty()) {
                    Gdiplus::GraphicsPath dz;
                    addRoundRect(dz, static_cast<float>(L.listArea.left) + 2.0f, static_cast<float>(L.listArea.top) + 6.0f,
                                 static_cast<float>(L.listArea.right - L.listArea.left) - 4.0f,
                                 static_cast<float>(L.listArea.bottom - L.listArea.top) - 12.0f, 12.0f * L.s);
                    Gdiplus::Pen dashPen(Gdiplus::Color(90, 140, 160, 195), 1.4f * L.s);
                    dashPen.SetDashStyle(Gdiplus::DashStyleDash);
                    g.DrawPath(&dashPen, &dz);

                    Gdiplus::SolidBrush emptyBrush(Gdiplus::Color(180, 180, 190, 206));
                    Gdiplus::StringFormat multiFmt;
                    multiFmt.SetAlignment(Gdiplus::StringAlignmentCenter);
                    multiFmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
                    Gdiplus::RectF er(static_cast<float>(L.listArea.left + 20), static_cast<float>(L.listArea.top + 10),
                                      static_cast<float>(L.listArea.right - L.listArea.left - 40),
                                      static_cast<float>(L.listArea.bottom - L.listArea.top - 20));
                    g.DrawString(L"尚無同步檔案\n\n把檔案拖進 Mac 動態島，就會自動出現在這裡供你拖出；\n也可直接把 Windows 檔案拖到這個視窗傳給 Mac。",
                                 -1, &subFont, er, &multiFmt, &emptyBrush);
                } else {
                    for (int i = 0; i < static_cast<int>(files_.size()); ++i) {
                        RECT r = rowRectAt(L, i);
                        if (r.bottom < L.listArea.top || r.top > L.listArea.bottom) continue;

                        const bool hovered = (i == hoveredRow_);
                        Gdiplus::GraphicsPath card;
                        addRoundRect(card, static_cast<float>(r.left), static_cast<float>(r.top),
                                     static_cast<float>(r.right - r.left), static_cast<float>(r.bottom - r.top), 10.0f * L.s);
                        Gdiplus::SolidBrush cardFill(hovered ? Gdiplus::Color(255, 42, 48, 62) : Gdiplus::Color(255, 30, 34, 44));
                        g.FillPath(&cardFill, &card);

                        // Native Windows Shell file/folder icon
                        const int iconSz = static_cast<int>(std::lround(26.0f * L.s));
                        const int iconX = r.left + static_cast<int>(std::lround(12.0f * L.s));
                        const int iconY = (r.top + r.bottom - iconSz) / 2;
                        SHFILEINFOW sfi{};
                        const DWORD fileAttr = files_[i].isDir ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL;
                        if (SHGetFileInfoW(files_[i].localPath.c_str(), fileAttr, &sfi, sizeof(sfi),
                                           SHGFI_ICON | SHGFI_SMALLICON | SHGFI_USEFILEATTRIBUTES) && sfi.hIcon) {
                            HDC gHdc = g.GetHDC();
                            DrawIconEx(gHdc, iconX, iconY, sfi.hIcon, iconSz, iconSz, 0, nullptr, DI_NORMAL);
                            g.ReleaseHDC(gHdc);
                            DestroyIcon(sfi.hIcon);
                        }

                        // Text
                        const float textX = static_cast<float>(iconX + iconSz) + 10.0f * L.s;
                        const float textW = std::max(40.0f, static_cast<float>(r.right - static_cast<int>(textX)) - 42.0f * L.s);
                        std::wstring nameW = utf8ToWide(files_[i].name);
                        std::string subStr = (files_[i].isDir ? "資料夾 · " : "") +
                                             ShelfStore::formatByteSize(files_[i].size) + " · 來自 " +
                                             (files_[i].source.empty() ? "Mac" : files_[i].source) + " · 按住可拖出";
                        std::wstring subW = utf8ToWide(subStr);

                        Gdiplus::SolidBrush tBrush(Gdiplus::Color(255, 245, 247, 252));
                        Gdiplus::SolidBrush sBrush(Gdiplus::Color(195, 165, 175, 192));
                        Gdiplus::RectF tRect(textX, static_cast<float>(r.top) + 8.0f * L.s, textW, 20.0f * L.s);
                        Gdiplus::RectF sRect(textX, static_cast<float>(r.top) + 28.0f * L.s, textW, 18.0f * L.s);
                        g.DrawString(nameW.c_str(), -1, &titleFont, tRect, &leftFmt, &tBrush);
                        g.DrawString(subW.c_str(), -1, &subFont, sRect, &leftFmt, &sBrush);

                        // Remove button (X)
                        RECT rm = rowRemoveRect(L, r);
                        const bool rmHover = (i == hoveredRemoveRow_);
                        Gdiplus::GraphicsPath rmPath;
                        addRoundRect(rmPath, static_cast<float>(rm.left), static_cast<float>(rm.top),
                                     static_cast<float>(rm.right - rm.left), static_cast<float>(rm.bottom - rm.top), 6.0f * L.s);
                        Gdiplus::SolidBrush rmBg(rmHover ? Gdiplus::Color(255, 210, 68, 68) : Gdiplus::Color(255, 48, 52, 66));
                        g.FillPath(&rmBg, &rmPath);
                        Gdiplus::SolidBrush rmTxt(Gdiplus::Color(235, 240, 242, 246));
                        Gdiplus::RectF rmRf(static_cast<float>(rm.left), static_cast<float>(rm.top),
                                            static_cast<float>(rm.right - rm.left), static_cast<float>(rm.bottom - rm.top));
                        g.DrawString(L"✕", -1, &smallBtnFont, rmRf, &centerFmt, &rmTxt);
                    }
                }
            } else {
                // Clipboard history tab
                if (clips_.empty()) {
                    Gdiplus::SolidBrush emptyBrush(Gdiplus::Color(180, 180, 190, 206));
                    Gdiplus::StringFormat multiFmt;
                    multiFmt.SetAlignment(Gdiplus::StringAlignmentCenter);
                    multiFmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
                    Gdiplus::RectF er(static_cast<float>(L.listArea.left + 20), static_cast<float>(L.listArea.top + 10),
                                      static_cast<float>(L.listArea.right - L.listArea.left - 40),
                                      static_cast<float>(L.listArea.bottom - L.listArea.top - 20));
                    g.DrawString(L"尚無同步剪貼簿紀錄\n\n在 Mac 或 Windows 複製文字後會自動雙向同步至此。",
                                 -1, &subFont, er, &multiFmt, &emptyBrush);
                } else {
                    for (int i = 0; i < static_cast<int>(clips_.size()); ++i) {
                        RECT r = rowRectAt(L, i);
                        if (r.bottom < L.listArea.top || r.top > L.listArea.bottom) continue;

                        const bool hovered = (i == hoveredRow_);
                        Gdiplus::GraphicsPath card;
                        addRoundRect(card, static_cast<float>(r.left), static_cast<float>(r.top),
                                     static_cast<float>(r.right - r.left), static_cast<float>(r.bottom - r.top), 10.0f * L.s);
                        Gdiplus::SolidBrush cardFill(hovered ? Gdiplus::Color(255, 46, 42, 66) : Gdiplus::Color(255, 30, 34, 44));
                        g.FillPath(&cardFill, &card);

                        std::string preview = clips_[i];
                        for (char& c : preview) {
                            if (c == '\r' || c == '\n' || c == '\t') c = ' ';
                        }
                        if (preview.size() > 140) preview = preview.substr(0, 140) + "...";

                        Gdiplus::SolidBrush tBrush(Gdiplus::Color(250, 242, 245, 252));
                        Gdiplus::SolidBrush sBrush(Gdiplus::Color(185, 191, 148, 242));
                        const float padX = static_cast<float>(r.left) + 12.0f * L.s;
                        const float textW = static_cast<float>(r.right - r.left) - 24.0f * L.s;
                        Gdiplus::RectF tRect(padX, static_cast<float>(r.top) + 8.0f * L.s, textW, 20.0f * L.s);
                        Gdiplus::RectF sRect(padX, static_cast<float>(r.top) + 28.0f * L.s, textW, 18.0f * L.s);
                        g.DrawString(utf8ToWide(preview).c_str(), -1, &titleFont, tRect, &leftFmt, &tBrush);
                        g.DrawString(L"點擊立即複製到 Windows 剪貼簿", -1, &subFont, sRect, &leftFmt, &sBrush);
                    }
                }
            }

            // Footer hint
            g.ResetClip();
            Gdiplus::SolidBrush footBrush(Gdiplus::Color(165, 155, 165, 182));
            Gdiplus::RectF footRect(static_cast<float>(L.listArea.left), static_cast<float>(L.h) - 26.0f * L.s,
                                    static_cast<float>(L.listArea.right - L.listArea.left), 20.0f * L.s);
            const wchar_t* footerText = (activeTab_ == 0)
                ? L"按住檔案直接拖到桌面／資料夾／瀏覽器；拖檔案進來則同步至 Mac 動態島"
                : L"與 Mac 動態島剪貼簿（CopyBook）即時雙向同步";
            g.DrawString(footerText, -1, &subFont, footRect, &leftFmt, &footBrush);
        }

        BitBlt(hdc, 0, 0, L.w, L.h, memDc, 0, 0, SRCCOPY);
        SelectObject(memDc, oldBmp);
        DeleteObject(hBmp);
        DeleteDC(memDc);
    }

    static LRESULT CALLBACK handleWndProcStatic(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
        ShelfWindow* self = nullptr;
        if (msg == WM_NCCREATE) {
            auto* cs = reinterpret_cast<CREATESTRUCTW*>(lParam);
            self = static_cast<ShelfWindow*>(cs->lpCreateParams);
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
            self->handleHwnd_ = hwnd;
        } else {
            self = reinterpret_cast<ShelfWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        }
        return self ? self->handlePillMsg(msg, wParam, lParam) : DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    LRESULT handlePillMsg(UINT msg, WPARAM wParam, LPARAM lParam) {
        switch (msg) {
            case WM_MOUSEMOVE:
                if (!handleHovered_) {
                    handleHovered_ = true;
                    TRACKMOUSEEVENT tme{ sizeof(tme), TME_LEAVE, handleHwnd_, 0 };
                    TrackMouseEvent(&tme);
                    renderHandle();
                }
                return 0;
            case WM_MOUSELEAVE:
                handleHovered_ = false;
                renderHandle();
                return 0;
            case WM_LBUTTONUP:
                toggleDrawer();
                return 0;
            case WM_RBUTTONUP:
                if (onOpenSettings_) onOpenSettings_();
                return 0;
            default:
                break;
        }
        return DefWindowProcW(handleHwnd_, msg, wParam, lParam);
    }

    static LRESULT CALLBACK drawerWndProcStatic(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
        ShelfWindow* self = nullptr;
        if (msg == WM_NCCREATE) {
            auto* cs = reinterpret_cast<CREATESTRUCTW*>(lParam);
            self = static_cast<ShelfWindow*>(cs->lpCreateParams);
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
            self->drawerHwnd_ = hwnd;
        } else {
            self = reinterpret_cast<ShelfWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        }
        return self ? self->handleDrawerMsg(msg, wParam, lParam) : DefWindowProcW(hwnd, msg, wParam, lParam);
    }

    LRESULT handleDrawerMsg(UINT msg, WPARAM wParam, LPARAM lParam) {
        switch (msg) {
            case WM_PAINT: {
                PAINTSTRUCT ps{};
                HDC hdc = BeginPaint(drawerHwnd_, &ps);
                paintDrawer(hdc);
                EndPaint(drawerHwnd_, &ps);
                return 0;
            }
            case WM_ERASEBKGND:
                return 1;

            case WM_ACTIVATE:
                if (LOWORD(wParam) == WA_INACTIVE && !inDragOut_ && !inContextMenu_) {
                    hideDrawer();
                }
                return 0;

            case WM_KEYDOWN:
                if (wParam == VK_ESCAPE) {
                    hideDrawer();
                    return 0;
                }
                break;

            case WM_MOUSEWHEEL: {
                int delta = GET_WHEEL_DELTA_WPARAM(wParam);
                scrollOffset_ -= (delta / 120) * 38;
                clampScroll();
                InvalidateRect(drawerHwnd_, nullptr, FALSE);
                return 0;
            }

            case WM_MOUSEMOVE: {
                POINT pt{ static_cast<short>(LOWORD(lParam)), static_cast<short>(HIWORD(lParam)) };

                // Trigger native Windows COM DoDragDrop when user drags a file card >= 5px!
                if (dragCandidateRow_ >= 0 && (wParam & MK_LBUTTON) != 0 && activeTab_ == 0 &&
                    dragCandidateRow_ < static_cast<int>(files_.size())) {
                    int dx = pt.x - dragStartPt_.x;
                    int dy = pt.y - dragStartPt_.y;
                    if (dx * dx + dy * dy >= 25) {
                        std::wstring pathToDrag = files_[dragCandidateRow_].localPath;
                        dragCandidateRow_ = -1;
                        ReleaseCapture();

                        if (std::filesystem::exists(pathToDrag)) {
                            inDragOut_ = true;
                            FileDragOut::startNativeFileDrag({ pathToDrag });
                            inDragOut_ = false;
                        }
                        return 0;
                    }
                }

                bool onRm = false;
                int row = hitTestRow(pt, &onRm);
                int rmRow = onRm ? row : -1;
                if (row != hoveredRow_ || rmRow != hoveredRemoveRow_) {
                    hoveredRow_ = row;
                    hoveredRemoveRow_ = rmRow;
                    InvalidateRect(drawerHwnd_, nullptr, FALSE);
                }
                return 0;
            }

            case WM_LBUTTONDOWN: {
                POINT pt{ static_cast<short>(LOWORD(lParam)), static_cast<short>(HIWORD(lParam)) };
                DrawerLayout L = computeLayout();
                if (PtInRect(&L.tabFiles, pt)) {
                    activeTab_ = 0;
                    scrollOffset_ = 0;
                    InvalidateRect(drawerHwnd_, nullptr, FALSE);
                    return 0;
                }
                if (PtInRect(&L.tabClips, pt)) {
                    activeTab_ = 1;
                    scrollOffset_ = 0;
                    InvalidateRect(drawerHwnd_, nullptr, FALSE);
                    return 0;
                }
                if (PtInRect(&L.btnClose, pt)) {
                    hideDrawer();
                    return 0;
                }
                if (PtInRect(&L.btnSettings, pt)) {
                    hideDrawer();
                    if (onOpenSettings_) onOpenSettings_();
                    return 0;
                }
                if (PtInRect(&L.btnClear, pt)) {
                    ShelfCommand cmd;
                    cmd.kind = (activeTab_ == 0) ? ShelfCommand::Kind::ClearShelf : ShelfCommand::Kind::ClearClipboard;
                    ShelfStore::publishCommand(stateDir_, cmd);
                    return 0;
                }

                bool onRm = false;
                int row = hitTestRow(pt, &onRm);
                if (row >= 0) {
                    if (activeTab_ == 0) {
                        if (onRm && row < static_cast<int>(files_.size())) {
                            ShelfCommand cmd;
                            cmd.kind = ShelfCommand::Kind::RemoveFile;
                            cmd.fileName = files_[row].name;
                            ShelfStore::publishCommand(stateDir_, cmd);
                        } else if (row < static_cast<int>(files_.size())) {
                            dragCandidateRow_ = row;
                            dragStartPt_ = pt;
                            SetCapture(drawerHwnd_);
                        }
                    } else if (row < static_cast<int>(clips_.size())) {
                        if (ClipboardSync::writeUtf8Text(clips_[row], drawerHwnd_)) {
                            ToastIPC::publishToast(stateDir_, ToastTone::Clipboard, "已複製到 Windows 剪貼簿", "", 2800);
                        }
                        hideDrawer();
                    }
                }
                return 0;
            }

            case WM_LBUTTONUP:
                if (dragCandidateRow_ >= 0) {
                    dragCandidateRow_ = -1;
                    ReleaseCapture();
                }
                return 0;

            case WM_LBUTTONDBLCLK: {
                POINT pt{ static_cast<short>(LOWORD(lParam)), static_cast<short>(HIWORD(lParam)) };
                bool onRm = false;
                int row = hitTestRow(pt, &onRm);
                if (activeTab_ == 0 && !onRm && row >= 0 && row < static_cast<int>(files_.size())) {
                    if (ClipboardSync::writeFileList({ files_[row].localPath }, std::nullopt, drawerHwnd_)) {
                        ToastIPC::publishToast(stateDir_, ToastTone::Success,
                                               "已複製檔案（可按 Ctrl+V 貼上）", files_[row].name, 3200);
                    }
                }
                return 0;
            }

            case WM_RBUTTONUP: {
                POINT pt{ static_cast<short>(LOWORD(lParam)), static_cast<short>(HIWORD(lParam)) };
                int row = hitTestRow(pt);
                if (activeTab_ == 0 && row >= 0 && row < static_cast<int>(files_.size())) {
                    showFileContextMenu(row);
                }
                return 0;
            }

            default:
                break;
        }
        return DefWindowProcW(drawerHwnd_, msg, wParam, lParam);
    }

    void showFileContextMenu(int row) {
        HMENU menu = CreatePopupMenu();
        if (!menu) return;
        AppendMenuW(menu, MF_STRING, kMenuCopyFile, L"複製檔案（Ctrl+V 貼上）");
        AppendMenuW(menu, MF_STRING, kMenuShowInExplorer, L"在檔案總管中顯示");
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING, kMenuRemoveFile, L"從檔案區移除（同步移除 Mac）");

        POINT screenPt{};
        GetCursorPos(&screenPt);
        inContextMenu_ = true;
        int cmdId = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, screenPt.x, screenPt.y, 0, drawerHwnd_, nullptr);
        inContextMenu_ = false;
        DestroyMenu(menu);

        if (row < 0 || row >= static_cast<int>(files_.size())) return;
        if (cmdId == kMenuCopyFile) {
            if (ClipboardSync::writeFileList({ files_[row].localPath }, std::nullopt, drawerHwnd_)) {
                ToastIPC::publishToast(stateDir_, ToastTone::Success,
                                       "已複製檔案（可按 Ctrl+V 貼上）", files_[row].name, 3200);
            }
        } else if (cmdId == kMenuShowInExplorer) {
            std::wstring param = L"/select,\"" + files_[row].localPath + L"\"";
            ShellExecuteW(drawerHwnd_, L"open", L"explorer.exe", param.c_str(), nullptr, SW_SHOWNORMAL);
        } else if (cmdId == kMenuRemoveFile) {
            ShelfCommand cmd;
            cmd.kind = ShelfCommand::Kind::RemoveFile;
            cmd.fileName = files_[row].name;
            ShelfStore::publishCommand(stateDir_, cmd);
        }
    }

    std::string stateDir_;
    OpenSettingsCallback onOpenSettings_;
    ULONG_PTR gdiToken_ = 0;
    bool gdiStarted_ = false;

    HWND handleHwnd_ = nullptr;
    HWND drawerHwnd_ = nullptr;
    FileDropTarget* handleDropTarget_ = nullptr;
    FileDropTarget* drawerDropTarget_ = nullptr;

    bool connected_ = false;
    bool handleHovered_ = false;
    bool drawerVisible_ = false;
    bool inDragOut_ = false;
    bool inContextMenu_ = false;
    int activeTab_ = 0; // 0 = File Shelf, 1 = Clipboard History
    int scrollOffset_ = 0;
    int hoveredRow_ = -1;
    int hoveredRemoveRow_ = -1;
    int dragCandidateRow_ = -1;
    POINT dragStartPt_{};

    std::vector<ShelfFileItem> files_;
    std::vector<std::string> clips_;
};

} // namespace dh

#endif // _WIN32
