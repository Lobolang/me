#pragma once

#include "ime_backend.h"
#include <mutex>
#include <vector>

namespace ime {

// Darwin Mach VM backend for iOS (arm64) and macOS (arm64/x86_64).
// Uses official <mach/vm_map.h> APIs (vm_region_recurse_64, vm_read_overwrite, vm_write)
// so it compiles cleanly against both iPhoneOS.sdk and MacOSX.sdk.
class MachMemoryBackend final : public IMemoryBackend {
public:
    // If excludeSelfDylib is true, the Mach-O image containing this backend is automatically
    // excluded from scans when loaded as a dylib (e.g. iMemEditor.dylib), preventing self-scan pollution.
    explicit MachMemoryBackend(bool excludeSelfDylib = true);
    ~MachMemoryBackend() override = default;

    std::vector<MemoryRegion> EnumerateWritableRegions(bool heapOnly, size_t maxRegionBytes) override;
    bool ReadMemory(uintptr_t address, void* dst, size_t len, size_t* outRead = nullptr) override;
    bool IsChunkUntouchedZero(uintptr_t address, size_t len) const override;
    bool WriteMemory(uintptr_t address, const void* src, size_t len) override;

    void AddExcludedRange(uintptr_t start, size_t size) override;
    void RemoveExcludedRange(uintptr_t start, size_t size) override;
    std::vector<ExcludedRange> GetExcludedRanges() const override;

    void* AllocateExcluded(size_t size) override;
    void FreeExcluded(void* ptr, size_t size) override;

    ProcessInfo GetProcessInfo() const override;

    // Utility: subtracts sorted/unsorted excluded intervals from [start, end).
    static void SubtractExcludedRanges(
        uintptr_t start,
        uintptr_t end,
        uint32_t userTag,
        const std::vector<ExcludedRange>& excluded,
        std::vector<MemoryRegion>& out);

private:
    void RegisterSelfDylibSegments();
    bool IsAddressWritable(uintptr_t address, size_t len) const;

    mutable std::mutex mutex_;
    std::vector<ExcludedRange> excludedRanges_;
};

}  // namespace ime
