// "Clean with RepoZest" on a folder's menu in File Explorer, for the packaged app. It only hands the folders to the app.
// The unpackaged build uses a registry entry instead (ExplorerMenu.cs); a package's registry writes stay inside it.
#include <windows.h>
#include <shobjidl_core.h>
#include <shlwapi.h>
#include <appmodel.h>
#include <wrl/module.h>
#include <wrl/implements.h>
#include <string>

using namespace Microsoft::WRL;

class __declspec(uuid("6B1E7C52-3C0B-4E9B-9F0E-2F6C2A1D8E47")) Clean final
    : public RuntimeClass<RuntimeClassFlags<ClassicCom>, IExplorerCommand>
{
public:
    IFACEMETHODIMP GetTitle(IShellItemArray*, PWSTR* name) { return SHStrDupW(L"Clean with RepoZest", name); }
    IFACEMETHODIMP GetIcon(IShellItemArray*, PWSTR* icon) { return SHStrDupW((Beside(L"RepoZest.App.exe") + L",0").c_str(), icon); }
    IFACEMETHODIMP GetToolTip(IShellItemArray*, PWSTR* tip) { *tip = nullptr; return E_NOTIMPL; }
    IFACEMETHODIMP GetCanonicalName(GUID* id) { *id = __uuidof(Clean); return S_OK; }
    IFACEMETHODIMP GetState(IShellItemArray*, BOOL, EXPCMDSTATE* state) { *state = ECS_ENABLED; return S_OK; }
    IFACEMETHODIMP GetFlags(EXPCMDFLAGS* flags) { *flags = ECF_DEFAULT; return S_OK; }
    IFACEMETHODIMP EnumSubCommands(IEnumExplorerCommand** commands) { *commands = nullptr; return E_NOTIMPL; }

    IFACEMETHODIMP Invoke(IShellItemArray* items, IBindCtx*)
    {
        if (!items) return S_OK;
        DWORD count = 0;
        HRESULT hr = items->GetCount(&count);
        if (FAILED(hr)) return hr;
        std::wstring arguments;
        for (DWORD i = 0; i < count; i++)
        {
            ComPtr<IShellItem> item;
            PWSTR path = nullptr;
            if (FAILED(items->GetItemAt(i, &item)) || FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) continue;
            std::wstring folder = path;
            CoTaskMemFree(path);
            // A trailing backslash would escape the closing quote.
            if (!folder.empty() && folder.back() == L'\\') folder += L'\\';
            arguments += L"\"" + folder + L"\" ";
        }
        if (arguments.empty()) return S_OK;

        // Activated by its app ID, the app keeps its package identity.
        UINT32 length = 0;
        if (GetCurrentPackageFamilyName(&length, nullptr) != ERROR_INSUFFICIENT_BUFFER) return E_FAIL;
        std::wstring family(length, L'\0');
        if (GetCurrentPackageFamilyName(&length, &family[0]) != ERROR_SUCCESS) return E_FAIL;
        family.resize(length - 1);
        ComPtr<IApplicationActivationManager> activation;
        hr = CoCreateInstance(CLSID_ApplicationActivationManager, nullptr, CLSCTX_LOCAL_SERVER, IID_PPV_ARGS(&activation));
        if (FAILED(hr)) return hr;
        CoAllowSetForegroundWindow(activation.Get(), nullptr);
        DWORD process = 0;
        return activation->ActivateApplication((family + L"!RepoZest").c_str(), arguments.c_str(), AO_NONE, &process);
    }

private:
    static std::wstring Beside(const wchar_t* file)
    {
        wchar_t path[MAX_PATH] = {};
        HMODULE module = nullptr;
        GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                           reinterpret_cast<LPCWSTR>(&Beside), &module);
        GetModuleFileNameW(module, path, MAX_PATH);
        PathRemoveFileSpecW(path);
        return std::wstring(path) + L"\\" + file;
    }
};

CoCreatableClass(Clean);

STDAPI DllGetClassObject(REFCLSID clsid, REFIID iid, void** object) { return Module<InProc>::GetModule().GetClassObject(clsid, iid, object); }
STDAPI DllCanUnloadNow() { return Module<InProc>::GetModule().GetObjectCount() == 0 ? S_OK : S_FALSE; }
