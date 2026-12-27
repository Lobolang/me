#pragma once

#include "ime_types.h"
#include <cstddef>
#include <cstdint>
#include <vector>

namespace ime {

class IMemoryBackend {
public:
    virtual ~IMemoryBackend() = default;

    // Returns writable, readable, non-executable memory regions with excluded ranges subtracted.
    virtual std::vector<MemoryRegion> EnumerateWritableRegions(bool heapOnly, size_t maxRegionBytes) = 0;

    // Safely reads up to len bytes into dst. Never throws/crashes on unmapped pages.
    virtual bool ReadMemory(uintptr_t address, void* dst, size_t len, size_t* outRead = nullptr) = 0;

    // Optional fast-path hint: returns true only when every page covering [address, address + len)
    // is guaranteed untouched demand-zero virtual memory (not resident, not modified, not paged out).
    virtual bool IsChunkUntouchedZero(uintptr_t /*address*/, size_t /*len*/) const { return false; }

    // Safely writes len bytes from src to writable memory at address.
    virtual bool WriteMemory(uintptr_t address, const void* src, size_t len) = 0;

    // Registers an address range [start, start + size) that must never be scanned or bulk-modified.
    virtual void AddExcludedRange(uintptr_t start, size_t size) = 0;
    virtual void RemoveExcludedRange(uintptr_t start, size_t size) = 0;
    virtual std::vector<ExcludedRange> GetExcludedRanges() const = 0;

    // Allocates/frees dedicated storage that is automatically excluded from scans.
    virtual void* AllocateExcluded(size_t size) = 0;
    virtual void FreeExcluded(void* ptr, size_t size) = 0;

    virtual ProcessInfo GetProcessInfo() const = 0;
};

}  // namespace ime
