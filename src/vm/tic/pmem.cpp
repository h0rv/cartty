#include "pmem.h"
#include <atomic>
#include <cerrno>
#include <cstdio>
#include <filesystem>
#include <string>
#ifdef _WIN32
#include <windows.h>
#else
#include <unistd.h>
#endif

namespace fs = std::filesystem;

int cartty_pmem_read(const char *dir, const char *name, void *data, size_t size) try {
    auto file = fs::u8path(dir) / name;
#ifdef _WIN32
    FILE *f = _wfopen(file.c_str(), L"rb");
#else
    FILE *f = fopen(file.c_str(), "rb");
#endif
    if (!f) return errno == ENOENT;
    bool ok = fread(data, 1, size, f) == size && fgetc(f) == EOF && !ferror(f);
    return fclose(f) == 0 && ok;
} catch (...) { return 0; }

int cartty_pmem_write(const char *dir, const char *name, const void *data, size_t size) try {
    auto base = fs::u8path(dir);
    fs::create_directories(base);
    auto file = base / name;
#ifdef _WIN32
    auto pid = GetCurrentProcessId();
#else
    auto pid = getpid();
#endif
    // Exclusive creation keeps even stale temps from a killed process harmless.
    static std::atomic<unsigned> seq{0};
    fs::path tmp;
    FILE *f;
    do {
        tmp = file;
        tmp += ".tmp." + std::to_string(pid) + "." + std::to_string(seq++);
#ifdef _WIN32
        f = _wfopen(tmp.c_str(), L"wbx");
#else
        f = fopen(tmp.c_str(), "wbx");
#endif
    } while (!f && errno == EEXIST);
    if (!f) return 0;
    bool ok = fwrite(data, 1, size, f) == size;
    ok = fclose(f) == 0 && ok;
#ifdef _WIN32
    if (ok && MoveFileExW(tmp.c_str(), file.c_str(), MOVEFILE_REPLACE_EXISTING)) return 1;
    DeleteFileW(tmp.c_str());
#else
    if (ok && rename(tmp.c_str(), file.c_str()) == 0) return 1;
    unlink(tmp.c_str());
#endif
    return 0;
} catch (...) { return 0; }
