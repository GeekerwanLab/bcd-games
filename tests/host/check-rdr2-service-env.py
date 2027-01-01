#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL section 7: Madeira Converter Exception, see LICENSE-EXCEPTION.md.
"""Exercise the real service environment request on success and on server failure."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2]
source = (root / "build/ntdll-unix/process_ios.c").read_text()


def function(signature):
    start = source.index(signature)
    return source[start:source.index("\n}", start) + 2] + "\n"


# Preserve both WINE_IOS guards. Skip only the unrelated fixed request fields.
create = function("NTSTATUS WINAPI NtCreateUserProcess(")
request = create.split("SERVER_START_REQ( new_process )", 1)[1].split("SERVER_END_REQ;", 1)[0]
setup = request[request.index("{"):request.index("req->token")]
send = request.split("wine_server_add_data( req, startup_info, startup_info_size );", 1)[1]
bridge = (root / "app/Madeira/WineProcessBridge.m").read_text()
cleanup = bridge.split("static void wine_session_end(void)\n{", 1)[1].split("\n}", 1)[0]
assert cleanup.count('unsetenv("MADEIRA_FEX_HOST_INHERIT");') == 1

code = r'''
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
typedef uint16_t WCHAR;
typedef uint32_t ULONG;
typedef size_t SIZE_T;
typedef struct {
    struct { const WCHAR *Buffer; size_t Length; } ImagePathName;
    const WCHAR *Environment;
} RTL_USER_PROCESS_PARAMETERS;

static const WCHAR input[] = u"FEX_MADEIRA_HOST_CORES=0\0Other=kept\0";
static const WCHAR augmented[] = u"FEX_MADEIRA_HOST_CORES=0\0Other=kept\0FEX_MADEIRA_HOSTPROBE=probe\0";
static int refuse, service, install, fail, calls, allocations, supported;
static char *app_id;
static void *block;
static char *host(const char *key)
{
    if (!strcmp(key, "MADEIRA_STEAM_HOST_APPID")) return app_id;
    if (!strcmp(key, "MADEIRA_DOCK_SESSION")) return "1";
    if (!strcmp(key, "MADEIRA_STEAM_HOST_LAUNCH")) return "1";
    if (!strcmp(key, "MADEIRA_EXE")) return "explorer.exe";
    if (!strcmp(key, "MADEIRA_DOCK_INSTALLS_SESSION")) return install ? "1" : NULL;
    if (!strcmp(key, "FEX_MADEIRA_HOST_CORES")) return "6";
    if (!strcmp(key, "FEX_MADEIRA_HOSTPROBE")) return "probe";
    return NULL;
}
static void *allocate(size_t bytes)
{
    assert(!block);
    ++allocations;
    if (refuse) return NULL;
    block = malloc(bytes);
    assert(block);
    return block;
}
static void release(void *ptr)
{
    assert(calls == 1 && ptr == block);
    free(ptr);
    block = NULL;
}
#define malloc allocate
#define free release
#define getenv host
#define dprintf(...) ((void)0)
'''
code += function("static int ios_image_name_is(")
code += function("static WCHAR *ios_env_with(")
code += function("static WCHAR *ios_fex_service_env(")
code += r'''
static struct { const WCHAR *data; size_t size; } packet;
static void attach(const WCHAR *data, size_t size)
{
    assert(!packet.data);
    packet.data = data;
    packet.size = size;
}
static int submit(void)
{
    int changed = supported && service && !install && !refuse;
    ++calls;
    assert(calls == 1);
    assert(packet.data == (changed ? block : (const void *)input));
    assert(packet.size == (changed ? sizeof augmented : sizeof input));
    assert(!memcmp(packet.data, changed ? augmented : input, packet.size));
    return fail;
}
#define WINE_IOS 1
#define NtCurrentTeb() (&teb)
#define wine_server_add_data(req, data, size) attach(data, size)
#define wine_server_call(req) submit()
#define wine_server_ptr_handle(handle) 0
#define ULongToHandle(pid) 0

static void check_app(char *id_string, int eligible)
{
    static const WCHAR other[] = u"Z:\\Windows\\explorer.exe";
    static const WCHAR scm[] = u"Z:\\Windows\\services.exe", svc[] = u"RockstarService.exe";
    RTL_USER_PROCESS_PARAMETERS parent = {{scm, sizeof scm - 2}, NULL};
    RTL_USER_PROCESS_PARAMETERS child = {{svc, sizeof svc - 2}, input}, *params = &child;
    struct peb { RTL_USER_PROCESS_PARAMETERS *ProcessParameters; } peb = {&parent};
    struct { struct peb *Peb; } teb = {&peb};
    struct { int UniqueProcess; } id = {0};
    int status, process_handle, process_info;
    /* The server consumes the environment during the request, before free. */
    app_id = id_string;
    supported = eligible;
    for (int flags = 0; flags < 16; ++flags)
    {
        ULONG env_size = sizeof input;
        service = flags & 1;
        install = flags & 2;
        refuse = flags & 4;
        fail = flags & 8;
        parent.ImagePathName.Buffer = service ? scm : other;
        process_handle = process_info = id.UniqueProcess = -1;
        packet.data = NULL;
        calls = allocations = 0;
''' + setup + send + r'''
        assert(status == fail && calls == 1 && !block);
        assert(allocations == (supported && service && !install));
        assert(child.Environment == input && process_info == 0);
        assert(process_handle == (fail ? -1 : 0) && id.UniqueProcess == process_handle);
    }
}

int main(void)
{
    check_app("1174180", 1);
    check_app("3240220", 1);
    check_app("271590", 0);
    check_app("32402200", 0);
    check_app(NULL, 0);
    return 0;
}
'''
with tempfile.TemporaryDirectory() as temp:
    binary = Path(temp) / "service"
    subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Wextra", "-Werror",
                    "-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-x", "c",
                    "-", "-o", binary], input=code, text=True, check=True)
    subprocess.run([binary], check=True)
