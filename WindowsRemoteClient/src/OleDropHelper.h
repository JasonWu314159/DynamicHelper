#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <windows.h>
#include <ole2.h>
#include <shellapi.h>

#include <atomic>
#include <functional>
#include <string>
#include <vector>

#include "ClipboardSync.h"

namespace dh {

/// Native Win32 COM IDropTarget that extracts authentic CF_HDROP file lists
/// from Windows Explorer OLE drag operations (never guessing from clipboard or selection).
class FileDropTarget final : public IDropTarget {
public:
    using FilesDroppedCallback = std::function<void(const std::vector<std::wstring>&, POINTL)>;

    /// When `triggerOnEnter` is true (used by the edge drop strip), authentic OLE file drag
    /// fires immediately when the cursor enters the screen edge so the user does not have
    /// to drop locally before crossing over to Mac.
    FileDropTarget(FilesDroppedCallback cb, bool triggerOnEnter = false)
        : cb_(std::move(cb)), triggerOnEnter_(triggerOnEnter) {}

    // IUnknown
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppvObject) override {
        if (!ppvObject) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IDropTarget) {
            *ppvObject = static_cast<IDropTarget*>(this);
            AddRef();
            return S_OK;
        }
        *ppvObject = nullptr;
        return E_NOINTERFACE;
    }

    ULONG STDMETHODCALLTYPE AddRef() override {
        return static_cast<ULONG>(refCount_.fetch_add(1, std::memory_order_relaxed) + 1);
    }

    ULONG STDMETHODCALLTYPE Release() override {
        ULONG left = static_cast<ULONG>(refCount_.fetch_sub(1, std::memory_order_acq_rel) - 1);
        if (left == 0) delete this;
        return left;
    }

    // IDropTarget
    HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* pDataObj, DWORD, POINTL pt, DWORD* pdwEffect) override {
        currentValid_ = false;
        triggeredThisDrag_ = false;

        auto paths = extractValidatedPaths(pDataObj);
        if (paths.empty()) {
            if (pdwEffect) *pdwEffect = DROPEFFECT_NONE;
            return S_OK;
        }

        currentValid_ = true;
        if (pdwEffect) *pdwEffect = DROPEFFECT_COPY;

        if (triggerOnEnter_ && cb_) {
            triggeredThisDrag_ = true;
            cb_(paths, pt);
        }
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL, DWORD* pdwEffect) override {
        if (pdwEffect) {
            *pdwEffect = currentValid_ ? DROPEFFECT_COPY : DROPEFFECT_NONE;
        }
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE DragLeave() override {
        currentValid_ = false;
        triggeredThisDrag_ = false;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE Drop(IDataObject* pDataObj, DWORD, POINTL pt, DWORD* pdwEffect) override {
        const bool alreadySent = triggeredThisDrag_;
        currentValid_ = false;
        triggeredThisDrag_ = false;

        if (alreadySent) {
            if (pdwEffect) *pdwEffect = DROPEFFECT_NONE;
            return S_OK;
        }

        auto paths = extractValidatedPaths(pDataObj);
        if (paths.empty()) {
            if (pdwEffect) *pdwEffect = DROPEFFECT_NONE;
            return S_OK;
        }

        if (pdwEffect) *pdwEffect = DROPEFFECT_COPY;
        if (cb_) {
            cb_(paths, pt);
        }
        return S_OK;
    }

private:
    static std::vector<std::wstring> extractValidatedPaths(IDataObject* pDataObj) {
        if (!pDataObj) return {};

        FORMATETC fmt{};
        fmt.cfFormat = CF_HDROP;
        fmt.ptd = nullptr;
        fmt.dwAspect = DVASPECT_CONTENT;
        fmt.lindex = -1;
        fmt.tymed = TYMED_HGLOBAL;

        STGMEDIUM stg{};
        if (FAILED(pDataObj->GetData(&fmt, &stg))) {
            return {};
        }

        std::vector<std::wstring> rawPaths;
        if (stg.tymed == TYMED_HGLOBAL && stg.hGlobal) {
            auto* hDrop = static_cast<HDROP>(GlobalLock(stg.hGlobal));
            if (hDrop) {
                rawPaths = ClipboardSync::extractPathsFromHDrop(hDrop);
                GlobalUnlock(stg.hGlobal);
            }
        }
        ReleaseStgMedium(&stg);

        if (rawPaths.empty()) return {};
        auto validated = ClipboardSync::validateLocalUploadFiles(rawPaths);
        if (!validated.has_value()) return {};

        std::vector<std::wstring> cleanPaths;
        cleanPaths.reserve(validated->size());
        for (const auto& f : *validated) {
            cleanPaths.push_back(f.fullPath);
        }
        return cleanPaths;
    }

    std::atomic<long> refCount_{1};
    FilesDroppedCallback cb_;
    bool triggerOnEnter_ = false;
    bool currentValid_ = false;
    bool triggeredThisDrag_ = false;
};

} // namespace dh

#endif // _WIN32
