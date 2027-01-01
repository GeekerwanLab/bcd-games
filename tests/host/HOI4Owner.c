// SPDX-License-Identifier: GPL-3.0-or-later
// Additional permission under GPL-3.0 section 7 applies. See LICENSE-EXCEPTION.md.

#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>
typedef uint16_t WCHAR;
typedef struct
{
    struct
    {
        WCHAR *Buffer;
        uint16_t Length;
    } ImagePathName;
} RTL_USER_PROCESS_PARAMETERS;
typedef struct
{
    RTL_USER_PROCESS_PARAMETERS *ProcessParameters;
} PEB;
static PEB *peb;
static PEB *ios_jit_current_peb(void)
{
    return peb;
}
#include "hoi4-owner.h"

int main(void)
{
    unsetenv("MADEIRA_HOI4_RECENT");
    char *old = "C:\\Games\\Hearts of Iron IV\\HoI4.ExE";
    RTL_USER_PROCESS_PARAMETERS pp = {0};
    PEB guest = {0};
    setenv("MADEIRA_STEAM_HOST_APPID", "394360", 1);
    assert(!hoi4_owner());
    peb = &guest;
    assert(!hoi4_owner());
    guest.ProcessParameters = &pp;
    assert(!hoi4_owner());
    WCHAR s[90] = {0};
    pp.ImagePathName.Buffer = s;
    char *const names[] = {
        "dowser.exe", "hoi4.exe.old",   "steam.exe", "myhoi4.exe", "C:/tmp/hoi4.exe/test.exe", "hoi4.exe",
        old,          "C:/tmp/hoi4.exe"};
    for (size_t i = 0; i < sizeof(names) / sizeof(*names); ++i)
    {
        size_t n = strlen(names[i]);
        for (size_t j = 0; j < n; ++j)
            s[j] = names[i][j];
        pp.ImagePathName.Length = n * sizeof(WCHAR);
        setenv("MADEIRA_STEAM_HOST_APPID", "394360", 1);
        assert(hoi4_owner() == (i >= 5 ? peb : NULL));
        setenv("MADEIRA_HOI4_RECENT", "0", 1);
        assert(!hoi4_owner());
        unsetenv("MADEIRA_HOI4_RECENT");
        assert(hoi4_owner() == (i >= 5 ? peb : NULL));
        pp.ImagePathName.Length++;
        assert(!hoi4_owner());
        pp.ImagePathName.Length--;
        const char *wrong[] = {"", "3943600", "39436", "281990", " 394360", "394360 "};
        for (size_t j = 0; j < sizeof(wrong) / sizeof(*wrong); ++j)
        {
            setenv("MADEIRA_STEAM_HOST_APPID", wrong[j], 1);
            assert(!hoi4_owner());
        }
        unsetenv("MADEIRA_STEAM_HOST_APPID");
        assert(!hoi4_owner());
    }
    puts("Owner check passed for 8 paths, 8 app states, missing metadata and the opt-out.");
}
