#+build windows
package main

import "core:c"
import win "core:sys/windows"

SHITEMID :: struct #packed {
	cb:   win.USHORT,
	abID: [1]win.BYTE,
}

ITEMIDLIST :: struct #packed {
	mkid: SHITEMID,
}

LPITEMIDLIST :: ^ITEMIDLIST
LPCITEMIDLIST :: ^ITEMIDLIST

PIDLIST_ABSOLUTE :: ^ITEMIDLIST
PCIDLIST_ABSOLUTE :: ^ITEMIDLIST

STGM_READ :: 0x00000000
STGM_WRITE :: 0x00000001
STGM_READWRITE :: 0x00000002
STGM_SHARE_DENY_NONE :: 0x00000040
STGM_SHARE_DENY_READ :: 0x00000030
STGM_SHARE_DENY_WRITE :: 0x00000020
STGM_SHARE_EXCLUSIVE :: 0x00000010

SLR_NO_UI: win.DWORD : 0x0001
SLR_ANY_MATCH: win.DWORD : 0x0002
SLR_UPDATE: win.DWORD : 0x0004
SLR_NOUPDATE: win.DWORD : 0x0008
SLR_NOSEARCH: win.DWORD : 0x0010
SLR_NOTRACK: win.DWORD : 0x0020
SLR_NOLINKINFO: win.DWORD : 0x0040
SLR_INVOKE_MSI: win.DWORD : 0x0080
SLR_NO_UI_WITH_MSG_PUMP: win.DWORD : 0x0101
SLR_OFFER_DELETE_WITHOUT_FILE: win.DWORD : 0x0200
SLR_KNOWN_REPOSITORY: win.DWORD : 0x0400
SLR_MACHINE_IN_LOCAL_TARGET: win.DWORD : 0x0800
SLR_UPDATE_MACHINE_AND_SID: win.DWORD : 0x1000
SLR_NO_OBJECT_ID: win.DWORD : 0x2000

SLGP_SHORTPATH: win.DWORD : 0x0001
SLGP_UNCPRIORITY: win.DWORD : 0x0002
SLGP_RAWPATH: win.DWORD : 0x0004
SLGP_RELATIVEPRIORITY: win.DWORD : 0x0008

CLSID_ShellLink := &win.GUID{0x00021401, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}
IID_IShellLinkW := &win.GUID{0x000214F9, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}
IID_IPersistFile := &win.GUID{0x0000010b, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}

IPersistFile :: struct #raw_union {
	#subtype ipersist: win.IPersist,
	using ipersistfile_vtbl: ^IPersistFileVtbl,
}

IPersistFileVtbl :: struct {
	using ipersist_vtbl: win.IPersistVtbl,
	IsDirty:       proc "system" (this: ^IPersistFile) -> win.HRESULT,
	Load:          proc "system" (this: ^IPersistFile, pszFileName: win.LPCWSTR, dwMode: win.DWORD) -> win.HRESULT,
	Save:          proc "system" (this: ^IPersistFile, pszFileName: win.LPCWSTR, fRemember: win.BOOL) -> win.HRESULT,
	SaveCompleted: proc "system" (this: ^IPersistFile, pszFileName: win.LPCWSTR) -> win.HRESULT,
	GetCurFile:    proc "system" (this: ^IPersistFile, ppszFileName: ^win.LPOLESTR) -> win.HRESULT,
}

IShellLinkW :: struct #raw_union {
	#subtype iunknown: win.IUnknown,
	using ishelllinkwvtbl: ^IShellLinkWVtbl,
}

IShellLinkWVtbl :: struct {
	using iunknown_vtbl: win.IUnknownVtbl,
	GetPath:             proc "system" (this: ^IShellLinkW, pszFile: win.LPWSTR, cch: c.int, pfd: ^win.WIN32_FIND_DATAW, fFlags: win.DWORD) -> win.HRESULT,
	GetIDList:           proc "system" (this: ^IShellLinkW, ppidl: ^PIDLIST_ABSOLUTE) -> win.HRESULT,
	SetIDList:           proc "system" (this: ^IShellLinkW, pidl: PCIDLIST_ABSOLUTE) -> win.HRESULT,
	GetDescription:      proc "system" (this: ^IShellLinkW, pszName: win.LPWSTR, cch: c.int) -> win.HRESULT,
	SetDescription:      proc "system" (this: ^IShellLinkW, pszName: win.LPCWSTR) -> win.HRESULT,
	GetWorkingDirectory: proc "system" (this: ^IShellLinkW, pszDir: win.LPWSTR, cch: c.int) -> win.HRESULT,
	SetWorkingDirectory: proc "system" (this: ^IShellLinkW, pszDir: win.LPCWSTR) -> win.HRESULT,
	GetArguments:        proc "system" (this: ^IShellLinkW, pszArgs: win.LPWSTR, cch: c.int) -> win.HRESULT,
	SetArguments:        proc "system" (this: ^IShellLinkW, pszArgs: win.LPCWSTR) -> win.HRESULT,
	GetHotkey:           proc "system" (this: ^IShellLinkW, pwHotkey: ^win.WORD) -> win.HRESULT,
	SetHotkey:           proc "system" (this: ^IShellLinkW, wHotkey: win.WORD) -> win.HRESULT,
	GetShowCmd:          proc "system" (this: ^IShellLinkW, piShowCmd: ^c.int) -> win.HRESULT,
	SetShowCmd:          proc "system" (this: ^IShellLinkW, iShowCmd: c.int) -> win.HRESULT,
	GetIconLocation:     proc "system" (this: ^IShellLinkW, pszIconPath: win.LPWSTR, cch: c.int, piIcon: ^c.int) -> win.HRESULT,
	SetIconLocation:     proc "system" (this: ^IShellLinkW, pszIconPath: win.LPCWSTR, iIcon: c.int) -> win.HRESULT,
	SetRelativePath:     proc "system" (this: ^IShellLinkW, pszPathRel: win.LPCWSTR, dwReserved: win.DWORD) -> win.HRESULT,
	Resolve:             proc "system" (this: ^IShellLinkW, hwnd: win.HWND, fFlags: win.DWORD) -> win.HRESULT,
	SetPath:             proc "system" (this: ^IShellLinkW, pszFile: win.LPCWSTR) -> win.HRESULT,
}
