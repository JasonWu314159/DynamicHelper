#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <windows.h>
#include <ole2.h>
#include <shellapi.h>
#include <shlobj.h>

#include <atomic>
#include <cstring>
#include <filesystem>
#include <functional>
#include <string>
#include <vector>

#include "ClipboardSync.h"

namespace dh {

/// Native Win32 COM IDropTarget that extracts authentic CF_HDROP file lists
/// from Windows Explorer OLE drag-and-drop operations.
class FileDropTarget final : public IDropTarget {
public:
    using FilesDroppedCallback = std::function<void(const std::vector<std::wstring>&)>;

    explicit FileDropTarget(FilesDroppedCallback cb)
        : cb_(std::move(cb)) {}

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

    HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* pDataObj, DWORD, POINTL, DWORD* pdwEffect) override {
        currentValid_ = !extractValidatedPaths(pDataObj).empty();
        if (pdwEffect) *pdwEffect = currentValid_ ? DROPEFFECT_COPY : DROPEFFECT_NONE;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL, DWORD* pdwEffect) override {
        if (pdwEffect) *pdwEffect = currentValid_ ? DROPEFFECT_COPY : DROPEFFECT_NONE;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE DragLeave() override {
        currentValid_ = false;
        return S_OK;
    }

    HRESULT STDMETHODCALLTYPE Drop(IDataObject* pDataObj, DWORD, POINTL, DWORD* pdwEffect) override {
        currentValid_ = false;
        auto paths = extractValidatedPaths(pDataObj);
        if (paths.empty()) {
            if (pdwEffect) *pdwEffect = DROPEFFECT_NONE;
            return S_OK;
        }
        if (pdwEffect) *pdwEffect = DROPEFFECT_COPY;
        if (cb_) cb_(paths);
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
        auto batch = ClipboardSync::validateLocalUploadBatch(rawPaths);
        if (!batch.has_value()) return {};

        std::vector<std::wstring> cleanPaths;
        cleanPaths.reserve(batch->topLevelRoots.size());
        for (const auto& f : batch->topLevelRoots) {
            cleanPaths.push_back(f.fullPath);
        }
        return cleanPaths;
    }

    std::atomic<long> refCount_{1};
    FilesDroppedCallback cb_;
    bool currentValid_ = false;
};

/// Native Win32 COM IDropSource + Shell IDataObject (with CF_HDROP fallback) so users can
/// drag files straight OUT of Windows Dynamic Shelf into Explorer, Desktop, Chrome, Discord, Word, etc.
class FileDragOut {
public:
    static bool startNativeFileDrag(const std::vector<std::wstring>& paths) {
        if (paths.empty()) return false;

        IDataObject* dataObj = createShellDataObjectForFile(paths.front());
        if (!dataObj) {
            dataObj = new HDropDataObject(paths);
        }

        auto* dropSrc = new SimpleDropSource();
        DWORD effect = DROPEFFECT_NONE;
        HRESULT hr = DoDragDrop(dataObj, dropSrc, DROPEFFECT_COPY, &effect);

        dropSrc->Release();
        dataObj->Release();
        return (hr == DRAGDROP_S_DROP);
    }

private:
    class SimpleDropSource final : public IDropSource {
    public:
        HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
            if (!ppv) return E_POINTER;
            if (riid == IID_IUnknown || riid == IID_IDropSource) {
                *ppv = static_cast<IDropSource*>(this);
                AddRef();
                return S_OK;
            }
            *ppv = nullptr;
            return E_NOINTERFACE;
        }
        ULONG STDMETHODCALLTYPE AddRef() override {
            return static_cast<ULONG>(ref_.fetch_add(1, std::memory_order_relaxed) + 1);
        }
        ULONG STDMETHODCALLTYPE Release() override {
            ULONG left = static_cast<ULONG>(ref_.fetch_sub(1, std::memory_order_acq_rel) - 1);
            if (left == 0) delete this;
            return left;
        }
        HRESULT STDMETHODCALLTYPE QueryContinueDrag(BOOL fEscapePressed, DWORD grfKeyState) override {
            if (fEscapePressed) return DRAGDROP_S_CANCEL;
            if ((grfKeyState & MK_LBUTTON) == 0) return DRAGDROP_S_DROP;
            return S_OK;
        }
        HRESULT STDMETHODCALLTYPE GiveFeedback(DWORD) override {
            return DRAGDROP_S_USEDEFAULTCURSORS;
        }
    private:
        std::atomic<long> ref_{1};
    };

    class HDropEnumFormatEtc final : public IEnumFORMATETC {
    public:
        explicit HDropEnumFormatEtc(ULONG index = 0) : index_(index) {}

        HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
            if (!ppv) return E_POINTER;
            if (riid == IID_IUnknown || riid == IID_IEnumFORMATETC) {
                *ppv = static_cast<IEnumFORMATETC*>(this);
                AddRef();
                return S_OK;
            }
            *ppv = nullptr;
            return E_NOINTERFACE;
        }
        ULONG STDMETHODCALLTYPE AddRef() override {
            return static_cast<ULONG>(ref_.fetch_add(1, std::memory_order_relaxed) + 1);
        }
        ULONG STDMETHODCALLTYPE Release() override {
            ULONG left = static_cast<ULONG>(ref_.fetch_sub(1, std::memory_order_acq_rel) - 1);
            if (left == 0) delete this;
            return left;
        }
        HRESULT STDMETHODCALLTYPE Next(ULONG celt, FORMATETC* rgelt, ULONG* pceltFetched) override {
            if (!rgelt) return E_POINTER;
            ULONG fetched = 0;
            if (index_ == 0 && celt > 0) {
                rgelt[0].cfFormat = CF_HDROP;
                rgelt[0].ptd = nullptr;
                rgelt[0].dwAspect = DVASPECT_CONTENT;
                rgelt[0].lindex = -1;
                rgelt[0].tymed = TYMED_HGLOBAL;
                index_ = 1;
                fetched = 1;
            }
            if (pceltFetched) *pceltFetched = fetched;
            return (fetched == celt) ? S_OK : S_FALSE;
        }
        HRESULT STDMETHODCALLTYPE Skip(ULONG celt) override {
            index_ += celt;
            return (index_ <= 1) ? S_OK : S_FALSE;
        }
        HRESULT STDMETHODCALLTYPE Reset() override {
            index_ = 0;
            return S_OK;
        }
        HRESULT STDMETHODCALLTYPE Clone(IEnumFORMATETC** ppenum) override {
            if (!ppenum) return E_POINTER;
            *ppenum = new HDropEnumFormatEtc(index_);
            return S_OK;
        }
    private:
        std::atomic<long> ref_{1};
        ULONG index_ = 0;
    };

    class HDropDataObject final : public IDataObject {
    public:
        explicit HDropDataObject(std::vector<std::wstring> paths) : paths_(std::move(paths)) {}

        HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppv) override {
            if (!ppv) return E_POINTER;
            if (riid == IID_IUnknown || riid == IID_IDataObject) {
                *ppv = static_cast<IDataObject*>(this);
                AddRef();
                return S_OK;
            }
            *ppv = nullptr;
            return E_NOINTERFACE;
        }
        ULONG STDMETHODCALLTYPE AddRef() override {
            return static_cast<ULONG>(ref_.fetch_add(1, std::memory_order_relaxed) + 1);
        }
        ULONG STDMETHODCALLTYPE Release() override {
            ULONG left = static_cast<ULONG>(ref_.fetch_sub(1, std::memory_order_acq_rel) - 1);
            if (left == 0) delete this;
            return left;
        }
        HRESULT STDMETHODCALLTYPE GetData(FORMATETC* pFmt, STGMEDIUM* pMed) override {
            if (!pFmt || !pMed) return E_POINTER;
            if (pFmt->cfFormat != CF_HDROP || (pFmt->tymed & TYMED_HGLOBAL) == 0) {
                return DV_E_FORMATETC;
            }
            HGLOBAL hMem = buildHDropGlobal(paths_);
            if (!hMem) return E_OUTOFMEMORY;
            pMed->tymed = TYMED_HGLOBAL;
            pMed->hGlobal = hMem;
            pMed->pUnkForRelease = nullptr;
            return S_OK;
        }
        HRESULT STDMETHODCALLTYPE GetDataHere(FORMATETC*, STGMEDIUM*) override { return E_NOTIMPL; }
        HRESULT STDMETHODCALLTYPE QueryGetData(FORMATETC* pFmt) override {
            if (!pFmt) return E_POINTER;
            return (pFmt->cfFormat == CF_HDROP && (pFmt->tymed & TYMED_HGLOBAL) != 0) ? S_OK : DV_E_FORMATETC;
        }
        HRESULT STDMETHODCALLTYPE GetCanonicalFormatEtc(FORMATETC*, FORMATETC* pOut) override {
            if (pOut) pOut->ptd = nullptr;
            return DATA_S_SAMEFORMATETC;
        }
        HRESULT STDMETHODCALLTYPE SetData(FORMATETC*, STGMEDIUM*, BOOL) override { return E_NOTIMPL; }
        HRESULT STDMETHODCALLTYPE EnumFormatEtc(DWORD dwDirection, IEnumFORMATETC** ppenum) override {
            if (!ppenum) return E_POINTER;
            if (dwDirection != DATADIR_GET) return E_NOTIMPL;
            *ppenum = new HDropEnumFormatEtc(0);
            return S_OK;
        }
        HRESULT STDMETHODCALLTYPE DAdvise(FORMATETC*, DWORD, IAdviseSink*, DWORD*) override { return OLE_E_ADVISENOTSUPPORTED; }
        HRESULT STDMETHODCALLTYPE DUnadvise(DWORD) override { return OLE_E_ADVISENOTSUPPORTED; }
        HRESULT STDMETHODCALLTYPE EnumDAdvise(IEnumSTATDATA**) override { return OLE_E_ADVISENOTSUPPORTED; }

    private:
        static HGLOBAL buildHDropGlobal(const std::vector<std::wstring>& paths) {
            size_t chars = 1;
            for (const auto& p : paths) chars += p.size() + 1;
            size_t bytes = sizeof(DROPFILES) + chars * sizeof(wchar_t);
            HGLOBAL hMem = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, bytes);
            if (!hMem) return nullptr;
            auto* base = static_cast<uint8_t*>(GlobalLock(hMem));
            if (!base) { GlobalFree(hMem); return nullptr; }
            auto* df = reinterpret_cast<DROPFILES*>(base);
            df->pFiles = sizeof(DROPFILES);
            df->fWide = TRUE;
            auto* dst = reinterpret_cast<wchar_t*>(base + sizeof(DROPFILES));
            for (const auto& p : paths) {
                std::memcpy(dst, p.c_str(), (p.size() + 1) * sizeof(wchar_t));
                dst += p.size() + 1;
            }
            *dst = L'\0';
            GlobalUnlock(hMem);
            return hMem;
        }

        std::atomic<long> ref_{1};
        std::vector<std::wstring> paths_;
    };

    /// Creates an Explorer-native Shell IDataObject for a file (provides CF_HDROP, Shell IDList, thumbnails & drag preview).
    static IDataObject* createShellDataObjectForFile(const std::wstring& fullPath) {
        PIDLIST_ABSOLUTE fullPidl = nullptr;
        if (FAILED(SHParseDisplayName(fullPath.c_str(), nullptr, &fullPidl, 0, nullptr)) || !fullPidl) {
            return nullptr;
        }
        IShellFolder* parentFolder = nullptr;
        PCUITEMID_CHILD childPidl = nullptr;
        IDataObject* dataObj = nullptr;
        if (SUCCEEDED(SHBindToParent(fullPidl, IID_IShellFolder,
                                     reinterpret_cast<void**>(&parentFolder), &childPidl)) && parentFolder && childPidl) {
            parentFolder->GetUIObjectOf(nullptr, 1, &childPidl, IID_IDataObject, nullptr,
                                        reinterpret_cast<void**>(&dataObj));
            parentFolder->Release();
        }
        CoTaskMemFree(fullPidl);
        return dataObj;
    }
};

} // namespace dh

#endif // _WIN32
