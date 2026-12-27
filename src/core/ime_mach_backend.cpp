#include "ime_mach_backend.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>

#if defined(__APPLE__)
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach/mach.h>
#include <mach/vm_map.h>
#include <mach/vm_region.h>
#include <mach/vm_statistics.h>
#include <pthread.h>
#include <sys/mman.h>
#include <unistd.h>
#endif

namespace ime {

namespace {

#if defined(__APPLE__)
void BackendImageAnchor() {}

bool IsSystemSkipTag(uint32_t tag) {
    switch (tag) {
        case VM_MEMORY_IOKIT:
        case VM_MEMORY_SHARED_PMAP:
        case VM_MEMORY_DYLD:
        case VM_MEMORY_DYLD_MALLOC:
#ifdef VM_MEMORY_IOACCELERATOR
        case VM_MEMORY_IOACCELERATOR:
#endif
#ifdef VM_MEMORY_IOSURFACE
        case VM_MEMORY_IOSURFACE:
#endif
#ifdef VM_MEMORY_COREGRAPHICS_DATA
        case VM_MEMORY_COREGRAPHICS_DATA:
#endif
#ifdef VM_MEMORY_COREGRAPHICS_FRAMEBUFFERS
        case VM_MEMORY_COREGRAPHICS_FRAMEBUFFERS:
#endif
#ifdef VM_MEMORY_COREGRAPHICS_BACKINGSTORES
        case VM_MEMORY_COREGRAPHICS_BACKINGSTORES:
#endif
            return true;
        default:
            return false;
    }
}

bool IsHeapLikeTag(uint32_t tag) {
    if (tag == 0) return true;  // Anonymous mmap / Unity / custom allocators
    if (tag >= VM_MEMORY_MALLOC && tag <= VM_MEMORY_MALLOC_LARGE_REUSED) return true;
#ifdef VM_MEMORY_MALLOC_MEDIUM
    if (tag == VM_MEMORY_MALLOC_MEDIUM) return true;
#endif
#ifdef VM_MEMORY_MALLOC_NANO
    if (tag == VM_MEMORY_MALLOC_NANO) return true;
#endif
#ifdef VM_MEMORY_MALLOC_LARGE_REUSABLE
    if (tag == VM_MEMORY_MALLOC_LARGE_REUSABLE) return true;
#endif
#ifdef VM_MEMORY_TCMALLOC
    if (tag == VM_MEMORY_TCMALLOC) return true;
#endif
#ifdef VM_MEMORY_REALLOC
    if (tag == VM_MEMORY_REALLOC) return true;
#endif
    if (tag >= VM_MEMORY_APPLICATION_SPECIFIC_1 && tag <= VM_MEMORY_APPLICATION_SPECIFIC_16) return true;
    return false;
}

size_t PageAlignUp(size_t size) {
    const size_t page = static_cast<size_t>(vm_page_size > 0 ? vm_page_size : 16384);
    return (size + page - 1) & ~(page - 1);
}
#endif

}  // namespace

MachMemoryBackend::MachMemoryBackend(bool excludeSelfDylib) {
    if (excludeSelfDylib) {
        RegisterSelfDylibSegments();
    }
}

void MachMemoryBackend::RegisterSelfDylibSegments() {
#if defined(__APPLE__)
    Dl_info info{};
    if (dladdr(reinterpret_cast<const void*>(&BackendImageAnchor), &info) == 0 || !info.dli_fbase) {
        return;
    }
    const auto* header = reinterpret_cast<const mach_header_64*>(info.dli_fbase);
    if (header->magic != MH_MAGIC_64) {
        return;
    }
    // Only auto-exclude the whole Mach-O image when running as a dynamic library (MH_DYLIB),
    // so unit tests linked as MH_EXECUTE can still scan their own global test variables.
    if (header->filetype != MH_DYLIB) {
        return;
    }

    intptr_t slide = 0;
    const uint32_t imageCount = _dyld_image_count();
    for (uint32_t i = 0; i < imageCount; ++i) {
        if (reinterpret_cast<const void*>(_dyld_get_image_header(i)) == info.dli_fbase) {
            slide = _dyld_get_image_vmaddr_slide(i);
            break;
        }
    }

    const uint8_t* cmdPtr = reinterpret_cast<const uint8_t*>(header + 1);
    for (uint32_t i = 0; i < header->ncmds; ++i) {
        const auto* lc = reinterpret_cast<const load_command*>(cmdPtr);
        if (lc->cmd == LC_SEGMENT_64) {
            const auto* seg = reinterpret_cast<const segment_command_64*>(cmdPtr);
            if (seg->vmsize > 0 && std::strncmp(seg->segname, "__DATA", 6) == 0) {
                const uintptr_t segStart = static_cast<uintptr_t>(static_cast<intptr_t>(seg->vmaddr) + slide);
                AddExcludedRange(segStart, static_cast<size_t>(seg->vmsize));
            }
        }
        cmdPtr += lc->cmdsize;
    }
#endif
}

void MachMemoryBackend::AddExcludedRange(uintptr_t start, size_t size) {
    if (size == 0 || start > UINTPTR_MAX - size) return;
    std::lock_guard<std::mutex> lock(mutex_);
    excludedRanges_.push_back(ExcludedRange{start, start + size});
}

void MachMemoryBackend::RemoveExcludedRange(uintptr_t start, size_t size) {
    if (size == 0 || start > UINTPTR_MAX - size) return;
    const uintptr_t end = start + size;
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = std::find_if(excludedRanges_.begin(), excludedRanges_.end(), [&](const ExcludedRange& r) {
        return r.start == start && r.end == end;
    });
    if (it != excludedRanges_.end()) {
        excludedRanges_.erase(it);
    }
}

std::vector<ExcludedRange> MachMemoryBackend::GetExcludedRanges() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return excludedRanges_;
}

void MachMemoryBackend::SubtractExcludedRanges(
    uintptr_t start,
    uintptr_t end,
    uint32_t userTag,
    const std::vector<ExcludedRange>& excluded,
    std::vector<MemoryRegion>& out) {
    if (start >= end) return;
    if (excluded.empty()) {
        out.push_back(MemoryRegion{start, static_cast<size_t>(end - start), userTag});
        return;
    }

    uintptr_t cursor = start;
    for (const auto& ex : excluded) {
        if (ex.end <= cursor) continue;
        if (ex.start >= end) break;
        if (ex.start > cursor) {
            out.push_back(MemoryRegion{cursor, static_cast<size_t>(ex.start - cursor), userTag});
        }
        if (ex.end >= end) {
            cursor = end;
            break;
        }
        cursor = ex.end;
    }
    if (cursor < end) {
        out.push_back(MemoryRegion{cursor, static_cast<size_t>(end - cursor), userTag});
    }
}

std::vector<MemoryRegion> MachMemoryBackend::EnumerateWritableRegions(bool heapOnly, size_t maxRegionBytes) {
    std::vector<MemoryRegion> regions;
#if defined(__APPLE__)
    std::vector<ExcludedRange> excluded = GetExcludedRanges();

    // Always exclude the calling scanner thread's stack to avoid self-matching scan locals.
    void* stackTop = pthread_get_stackaddr_np(pthread_self());
    size_t stackSize = pthread_get_stacksize_np(pthread_self());
    if (stackTop && stackSize > 0) {
        uintptr_t topAddr = reinterpret_cast<uintptr_t>(stackTop);
        if (topAddr >= stackSize) {
            excluded.push_back(ExcludedRange{topAddr - stackSize, topAddr});
        }
    }

    std::sort(excluded.begin(), excluded.end(), [](const ExcludedRange& a, const ExcludedRange& b) {
        return a.start < b.start;
    });

    // Merge overlapping excluded intervals.
    std::vector<ExcludedRange> merged;
    merged.reserve(excluded.size());
    for (const auto& r : excluded) {
        if (merged.empty() || r.start > merged.back().end) {
            merged.push_back(r);
        } else if (r.end > merged.back().end) {
            merged.back().end = r.end;
        }
    }

    vm_address_t address = 0;
    vm_size_t size = 0;
    natural_t depth = 0;
    const mach_port_t task = mach_task_self();

    while (true) {
        vm_region_submap_info_data_64_t info{};
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        kern_return_t kr = vm_region_recurse_64(
            task,
            &address,
            &size,
            &depth,
            reinterpret_cast<vm_region_recurse_info_t>(&info),
            &count);
        if (kr != KERN_SUCCESS) {
            break;
        }

        if (info.is_submap) {
            if (depth < 16) {
                ++depth;
                continue;
            }
            depth = 0;
        } else {
            const bool isRW = (info.protection & (VM_PROT_READ | VM_PROT_WRITE)) == (VM_PROT_READ | VM_PROT_WRITE);
            const bool isExec = (info.protection & VM_PROT_EXECUTE) != 0;
            const bool validSize = (size > 0 && size <= maxRegionBytes);
            const bool notEmpty = (info.share_mode != SM_EMPTY);
            const bool hasBackingPages = (info.pages_resident > 0 || info.pages_dirtied > 0 || info.pages_swapped_out > 0);
            const bool allowedTag = !IsSystemSkipTag(info.user_tag) && (!heapOnly || IsHeapLikeTag(info.user_tag));

            if (isRW && !isExec && validSize && notEmpty && hasBackingPages && allowedTag) {
                const uintptr_t start = static_cast<uintptr_t>(address);
                if (start <= UINTPTR_MAX - static_cast<size_t>(size)) {
                    SubtractExcludedRanges(start, start + static_cast<size_t>(size), info.user_tag, merged, regions);
                }
            }
        }

        if (size == 0 || address > UINTPTR_MAX - size) {
            break;
        }
        address += size;
    }
#else
    (void)heapOnly;
    (void)maxRegionBytes;
#endif
    return regions;
}

bool MachMemoryBackend::IsChunkUntouchedZero(uintptr_t address, size_t len) const {
    if (address == 0 || len == 0) return false;
#if defined(__APPLE__)
    const size_t page = static_cast<size_t>(vm_page_size > 0 ? vm_page_size : 4096);
    const uintptr_t alignedStart = address & ~(page - 1);
    const uintptr_t end = address + len;
    if (end < address) return false;
    const size_t alignedLen = ((end - alignedStart) + page - 1) & ~(page - 1);
    const size_t numPages = alignedLen / page;
    if (numPages == 0 || numPages > 512) return false;

    char vec[512];
    if (mincore(reinterpret_cast<const void*>(alignedStart), alignedLen, vec) != 0) {
        return false;
    }
    // On Darwin, untouched anonymous demand-zero pages may still have MINCORE_ANONYMOUS (0x80) set.
    // A page can hold non-zero data only if it is in-core, modified, paged-out (compressed), or copied.
    constexpr unsigned char kActiveMask =
        static_cast<unsigned char>(MINCORE_INCORE | MINCORE_MODIFIED | MINCORE_MODIFIED_OTHER
#ifdef MINCORE_PAGED_OUT
                                   | MINCORE_PAGED_OUT
#endif
#ifdef MINCORE_COPIED
                                   | MINCORE_COPIED
#endif
        );
    for (size_t i = 0; i < numPages; ++i) {
        if ((static_cast<unsigned char>(vec[i]) & kActiveMask) != 0) {
            return false;
        }
    }
    return true;
#else
    return false;
#endif
}

bool MachMemoryBackend::ReadMemory(uintptr_t address, void* dst, size_t len, size_t* outRead) {
    if (outRead) *outRead = 0;
    if (address == 0 || !dst || len == 0) return false;
#if defined(__APPLE__)
    vm_size_t readSize = 0;
    kern_return_t kr = vm_read_overwrite(
        mach_task_self(),
        static_cast<vm_address_t>(address),
        static_cast<vm_size_t>(len),
        reinterpret_cast<vm_address_t>(dst),
        &readSize);
    if (outRead) *outRead = static_cast<size_t>(readSize);
    return (kr == KERN_SUCCESS && readSize == len);
#else
    return false;
#endif
}

bool MachMemoryBackend::IsAddressWritable(uintptr_t address, size_t len) const {
    if (address == 0 || len == 0 || address > UINTPTR_MAX - len) return false;
#if defined(__APPLE__)
    vm_address_t regionAddr = static_cast<vm_address_t>(address);
    vm_size_t regionSize = 0;
    natural_t depth = 0;
    const mach_port_t task = mach_task_self();

    while (true) {
        vm_region_submap_info_data_64_t info{};
        mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
        kern_return_t kr = vm_region_recurse_64(
            task,
            &regionAddr,
            &regionSize,
            &depth,
            reinterpret_cast<vm_region_recurse_info_t>(&info),
            &count);
        if (kr != KERN_SUCCESS) return false;
        if (info.is_submap && depth < 16) {
            ++depth;
            continue;
        }
        if (address < regionAddr || (address + len) > (regionAddr + regionSize)) {
            return false;
        }
        const bool isRW = (info.protection & (VM_PROT_READ | VM_PROT_WRITE)) == (VM_PROT_READ | VM_PROT_WRITE);
        const bool isExec = (info.protection & VM_PROT_EXECUTE) != 0;
        return isRW && !isExec;
    }
#else
    return false;
#endif
}

bool MachMemoryBackend::WriteMemory(uintptr_t address, const void* src, size_t len) {
    if (address == 0 || !src || len == 0) return false;
#if defined(__APPLE__)
    // Refuse to write to excluded ranges or non-RW / executable pages.
    {
        std::lock_guard<std::mutex> lock(mutex_);
        const uintptr_t end = address + len;
        for (const auto& ex : excludedRanges_) {
            if (address < ex.end && end > ex.start) {
                return false;
            }
        }
    }

    if (!IsAddressWritable(address, len)) {
        return false;
    }

    kern_return_t kr = vm_write(
        mach_task_self(),
        static_cast<vm_address_t>(address),
        reinterpret_cast<vm_offset_t>(src),
        static_cast<mach_msg_type_number_t>(len));
    return kr == KERN_SUCCESS;
#else
    return false;
#endif
}

void* MachMemoryBackend::AllocateExcluded(size_t size) {
    if (size == 0) return nullptr;
#if defined(__APPLE__)
    const size_t aligned = PageAlignUp(size);
    vm_address_t addr = 0;
    kern_return_t kr = vm_allocate(mach_task_self(), &addr, static_cast<vm_size_t>(aligned), VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS || addr == 0) {
        return nullptr;
    }
    AddExcludedRange(static_cast<uintptr_t>(addr), aligned);
    return reinterpret_cast<void*>(addr);
#else
    void* ptr = std::malloc(size);
    if (ptr) AddExcludedRange(reinterpret_cast<uintptr_t>(ptr), size);
    return ptr;
#endif
}

void MachMemoryBackend::FreeExcluded(void* ptr, size_t size) {
    if (!ptr || size == 0) return;
#if defined(__APPLE__)
    const size_t aligned = PageAlignUp(size);
    RemoveExcludedRange(reinterpret_cast<uintptr_t>(ptr), aligned);
    vm_deallocate(mach_task_self(), reinterpret_cast<vm_address_t>(ptr), static_cast<vm_size_t>(aligned));
#else
    RemoveExcludedRange(reinterpret_cast<uintptr_t>(ptr), size);
    std::free(ptr);
#endif
}

ProcessInfo MachMemoryBackend::GetProcessInfo() const {
    ProcessInfo pi;
#if defined(__APPLE__)
    pi.pid = static_cast<int>(getpid());
    if (_dyld_image_count() > 0) {
        pi.mainImageBase = reinterpret_cast<uintptr_t>(_dyld_get_image_header(0));
        pi.mainImageSlide = _dyld_get_image_vmaddr_slide(0);
        const char* name = _dyld_get_image_name(0);
        if (name) {
            const char* slash = std::strrchr(name, '/');
            pi.mainImageName = slash ? (slash + 1) : name;
        }
    }
#endif
    pi.excludedRangeCount = GetExcludedRanges().size();
    return pi;
}

}  // namespace ime
