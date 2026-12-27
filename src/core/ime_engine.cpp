#include "ime_engine.h"

#include <algorithm>
#include <chrono>
#include <cstring>

namespace ime {

MemoryEngine::MemoryEngine(std::shared_ptr<IMemoryBackend> backend)
    : backend_(std::move(backend)), matches_(backend_.get()) {
    if (backend_) {
        // Exclude the engine object itself from scans.
        backend_->AddExcludedRange(reinterpret_cast<uintptr_t>(this), sizeof(*this));
        scratchBuf_ = static_cast<uint8_t*>(backend_->AllocateExcluded(kScratchBufferBytes));
    }
    freezeThread_ = std::thread(&MemoryEngine::FreezeLoop, this);
}

MemoryEngine::~MemoryEngine() {
    CancelScan();
    {
        std::lock_guard<std::mutex> lock(freezeMutex_);
        stopFreezeThread_ = true;
    }
    freezeCv_.notify_all();
    if (freezeThread_.joinable()) {
        freezeThread_.join();
    }

    {
        std::lock_guard<std::mutex> lock(scanMutex_);
        matches_.Release();
        if (scratchBuf_ && backend_) {
            backend_->FreeExcluded(scratchBuf_, kScratchBufferBytes);
            scratchBuf_ = nullptr;
        }
    }

    if (backend_) {
        backend_->RemoveExcludedRange(reinterpret_cast<uintptr_t>(this), sizeof(*this));
    }
}

void MemoryEngine::CancelScan() {
    cancelRequested_.store(true);
}

void MemoryEngine::ResetScan() {
    std::lock_guard<std::mutex> lock(scanMutex_);
    matches_.Clear();
    hasActiveScan_ = false;
}

size_t MemoryEngine::MatchCount() const {
    std::lock_guard<std::mutex> lock(scanMutex_);
    return matches_.Size();
}

ValueType MemoryEngine::ActiveValueType() const {
    std::lock_guard<std::mutex> lock(scanMutex_);
    return activeType_;
}

bool MemoryEngine::HasActiveScan() const {
    std::lock_guard<std::mutex> lock(scanMutex_);
    return hasActiveScan_;
}

ScanStats MemoryEngine::NewScan(const ScanValue& query, const ScanOptions& options, ProgressCallback onProgress) {
    ScanStats stats;
    if (!backend_ || !scratchBuf_) return stats;

    auto startTime = std::chrono::steady_clock::now();
    cancelRequested_.store(false);
    scanning_.store(true);

    const size_t valSize = ValueSize(query.type);
    const size_t step = options.aligned ? valSize : 1;
    const bool skipUntouchedZero = !query.MatchesZero();

    std::vector<MemoryRegion> regions = backend_->EnumerateWritableRegions(options.heapOnly, options.maxRegionBytes);
    size_t totalBytes = 0;
    for (const auto& r : regions) totalBytes += r.size;

    ExcludedArray<MatchEntry> nextMatches(backend_.get());
    nextMatches.Reserve(4096);

    size_t scannedBytes = 0;
    size_t lastReportedBytes = 0;

    for (const auto& region : regions) {
        if (cancelRequested_.load()) {
            stats.cancelled = true;
            break;
        }
        if (nextMatches.Size() >= options.maxMatches) {
            stats.truncated = true;
            break;
        }

        stats.regionsScanned++;
        size_t offset = 0;
        while (offset < region.size) {
            if (cancelRequested_.load()) {
                stats.cancelled = true;
                break;
            }
            const size_t chunkLen = std::min(kScratchBufferBytes, region.size - offset);
            if (skipUntouchedZero && backend_->IsChunkUntouchedZero(region.start + offset, chunkLen)) {
                offset += chunkLen;
                continue;
            }
            size_t actualRead = 0;
            if (backend_->ReadMemory(region.start + offset, scratchBuf_, chunkLen, &actualRead) && actualRead >= valSize) {
                const uintptr_t baseAddr = region.start + offset;
                // Align starting offset inside the chunk when aligned scanning is requested.
                size_t startInChunk = 0;
                if (options.aligned && (baseAddr % step) != 0) {
                    startInChunk = step - (baseAddr % step);
                }

                for (size_t i = startInChunk; i + valSize <= actualRead; i += step) {
                    if (query.MatchesBytes(scratchBuf_ + i)) {
                        MatchEntry entry{};
                        entry.address = baseAddr + i;
                        std::memcpy(entry.lastBytes, scratchBuf_ + i, valSize);
                        if (!nextMatches.PushBack(entry)) {
                            stats.truncated = true;
                            break;
                        }
                        if (nextMatches.Size() >= options.maxMatches) {
                            stats.truncated = true;
                            break;
                        }
                    }
                }
            }

            scannedBytes += chunkLen;
            offset += chunkLen;

            if (stats.truncated) break;

            if (onProgress && totalBytes > 0 && (scannedBytes - lastReportedBytes) >= (2 * 1024 * 1024)) {
                lastReportedBytes = scannedBytes;
                float pct = static_cast<float>(scannedBytes) / static_cast<float>(totalBytes);
                onProgress(std::min(1.0f, pct), nextMatches.Size());
            }
        }
    }

    {
        std::lock_guard<std::mutex> lock(scanMutex_);
        matches_.Swap(nextMatches);
        activeType_ = query.type;
        hasActiveScan_ = true;
        stats.matchCount = matches_.Size();
    }

    stats.bytesScanned = scannedBytes;
    auto endTime = std::chrono::steady_clock::now();
    stats.durationMs = std::chrono::duration<double, std::milli>(endTime - startTime).count();

    if (onProgress) {
        onProgress(1.0f, stats.matchCount);
    }

    scanning_.store(false);
    return stats;
}

ScanStats MemoryEngine::RefineScan(const ScanValue& query, ProgressCallback onProgress) {
    ScanStats stats;
    if (!backend_) return stats;

    auto startTime = std::chrono::steady_clock::now();
    cancelRequested_.store(false);
    scanning_.store(true);

    // Snapshot previous addresses into an excluded buffer under lock.
    ExcludedArray<MatchEntry> snapshot(backend_.get());
    {
        std::lock_guard<std::mutex> lock(scanMutex_);
        if (!hasActiveScan_ || matches_.Empty()) {
            scanning_.store(false);
            return stats;
        }
        snapshot.Reserve(matches_.Size());
        for (size_t i = 0; i < matches_.Size(); ++i) {
            snapshot.PushBack(matches_[i]);
        }
    }

    const size_t valSize = ValueSize(query.type);
    ExcludedArray<MatchEntry> refined(backend_.get());
    refined.Reserve(std::min<size_t>(snapshot.Size(), 4096));

    uint8_t buf[8] = {0};
    const size_t total = snapshot.Size();

    for (size_t i = 0; i < total; ++i) {
        if (cancelRequested_.load()) {
            stats.cancelled = true;
            break;
        }
        const uintptr_t addr = snapshot[i].address;
        if (backend_->ReadMemory(addr, buf, valSize)) {
            stats.bytesScanned += valSize;
            if (query.MatchesBytes(buf)) {
                MatchEntry entry{};
                entry.address = addr;
                std::memcpy(entry.lastBytes, buf, valSize);
                refined.PushBack(entry);
            }
        }
        if (onProgress && ((i & 0x3FFF) == 0)) {
            onProgress(static_cast<float>(i) / static_cast<float>(total), refined.Size());
        }
    }

    {
        std::lock_guard<std::mutex> lock(scanMutex_);
        matches_.Swap(refined);
        activeType_ = query.type;
        stats.matchCount = matches_.Size();
    }

    stats.regionsScanned = total;
    auto endTime = std::chrono::steady_clock::now();
    stats.durationMs = std::chrono::duration<double, std::milli>(endTime - startTime).count();

    if (onProgress) {
        onProgress(1.0f, stats.matchCount);
    }

    scanning_.store(false);
    return stats;
}

std::vector<LiveMatchView> MemoryEngine::GetMatchesPage(size_t offset, size_t limit) const {
    std::vector<LiveMatchView> result;
    if (!backend_ || limit == 0) return result;

    std::vector<uintptr_t> addresses;
    ValueType type = ValueType::Int32;
    {
        std::lock_guard<std::mutex> lock(scanMutex_);
        type = activeType_;
        if (offset >= matches_.Size()) return result;
        const size_t count = std::min(limit, matches_.Size() - offset);
        addresses.reserve(count);
        for (size_t i = 0; i < count; ++i) {
            addresses.push_back(matches_[offset + i].address);
        }
    }

    const size_t valSize = ValueSize(type);
    result.reserve(addresses.size());
    for (uintptr_t addr : addresses) {
        LiveMatchView view{};
        view.address = addr;
        view.type = type;
        view.readable = backend_->ReadMemory(addr, view.currentBytes, valSize);
        view.frozen = IsAddressFrozen(addr);
        result.push_back(view);
    }
    return result;
}

bool MemoryEngine::ReadValue(uintptr_t address, ValueType type, uint8_t outBytes[8]) const {
    if (!backend_) return false;
    std::memset(outBytes, 0, 8);
    return backend_->ReadMemory(address, outBytes, ValueSize(type));
}

bool MemoryEngine::ModifyAddress(uintptr_t address, const ScanValue& newValue) {
    if (!backend_) return false;
    uint8_t bytes[8] = {0};
    newValue.ToBytes(bytes);
    return backend_->WriteMemory(address, bytes, ValueSize(newValue.type));
}

size_t MemoryEngine::ModifyAllMatches(const ScanValue& newValue, size_t maxCount) {
    if (!backend_) return 0;
    std::vector<uintptr_t> targets;
    {
        std::lock_guard<std::mutex> lock(scanMutex_);
        const size_t count = std::min(matches_.Size(), maxCount);
        targets.reserve(count);
        for (size_t i = 0; i < count; ++i) {
            targets.push_back(matches_[i].address);
        }
    }

    uint8_t bytes[8] = {0};
    newValue.ToBytes(bytes);
    const size_t valSize = ValueSize(newValue.type);

    size_t modified = 0;
    for (uintptr_t addr : targets) {
        if (backend_->WriteMemory(addr, bytes, valSize)) {
            ++modified;
        }
    }
    return modified;
}

uint64_t MemoryEngine::AddOrUpdateFreeze(uintptr_t address, const ScanValue& targetValue, const std::string& label) {
    uint8_t bytes[8] = {0};
    targetValue.ToBytes(bytes);
    uint64_t id = 0;

    {
        std::lock_guard<std::mutex> lock(freezeMutex_);
        auto it = std::find_if(freezes_.begin(), freezes_.end(), [&](const FreezeEntry& e) {
            return e.address == address;
        });
        if (it != freezes_.end()) {
            it->type = targetValue.type;
            std::memcpy(it->targetBytes, bytes, 8);
            it->enabled = true;
            if (!label.empty()) it->label = label;
            id = it->id;
        } else {
            FreezeEntry entry{};
            entry.id = nextFreezeId_++;
            entry.address = address;
            entry.type = targetValue.type;
            std::memcpy(entry.targetBytes, bytes, 8);
            entry.enabled = true;
            entry.label = label.empty() ? FormatAddress(address) : label;
            id = entry.id;
            freezes_.push_back(std::move(entry));
        }
    }

    // Apply immediately once, then wake freeze thread.
    if (backend_) {
        backend_->WriteMemory(address, bytes, ValueSize(targetValue.type));
    }
    freezeCv_.notify_all();
    return id;
}

bool MemoryEngine::SetFreezeEnabled(uint64_t id, bool enabled) {
    bool found = false;
    {
        std::lock_guard<std::mutex> lock(freezeMutex_);
        for (auto& e : freezes_) {
            if (e.id == id) {
                e.enabled = enabled;
                found = true;
                break;
            }
        }
    }
    if (found && enabled) {
        freezeCv_.notify_all();
    }
    return found;
}

bool MemoryEngine::UpdateFreezeValue(uint64_t id, const ScanValue& targetValue) {
    uint8_t bytes[8] = {0};
    targetValue.ToBytes(bytes);
    uintptr_t addr = 0;
    {
        std::lock_guard<std::mutex> lock(freezeMutex_);
        for (auto& e : freezes_) {
            if (e.id == id) {
                e.type = targetValue.type;
                std::memcpy(e.targetBytes, bytes, 8);
                addr = e.address;
                break;
            }
        }
    }
    if (addr == 0) return false;
    if (backend_) {
        backend_->WriteMemory(addr, bytes, ValueSize(targetValue.type));
    }
    freezeCv_.notify_all();
    return true;
}

bool MemoryEngine::RemoveFreeze(uint64_t id) {
    std::lock_guard<std::mutex> lock(freezeMutex_);
    auto it = std::remove_if(freezes_.begin(), freezes_.end(), [&](const FreezeEntry& e) {
        return e.id == id;
    });
    if (it == freezes_.end()) return false;
    freezes_.erase(it, freezes_.end());
    return true;
}

bool MemoryEngine::RemoveFreezeByAddress(uintptr_t address) {
    std::lock_guard<std::mutex> lock(freezeMutex_);
    auto it = std::remove_if(freezes_.begin(), freezes_.end(), [&](const FreezeEntry& e) {
        return e.address == address;
    });
    if (it == freezes_.end()) return false;
    freezes_.erase(it, freezes_.end());
    return true;
}

void MemoryEngine::ClearFreezes() {
    std::lock_guard<std::mutex> lock(freezeMutex_);
    freezes_.clear();
}

bool MemoryEngine::IsAddressFrozen(uintptr_t address) const {
    std::lock_guard<std::mutex> lock(freezeMutex_);
    for (const auto& e : freezes_) {
        if (e.address == address && e.enabled) return true;
    }
    return false;
}

std::vector<FreezeEntry> MemoryEngine::GetFreezes() const {
    std::lock_guard<std::mutex> lock(freezeMutex_);
    return freezes_;
}

void MemoryEngine::SetFreezeIntervalMs(uint32_t intervalMs) {
    if (intervalMs < 10) intervalMs = 10;
    if (intervalMs > 2000) intervalMs = 2000;
    freezeIntervalMs_.store(intervalMs);
    freezeCv_.notify_all();
}

ProcessInfo MemoryEngine::GetProcessInfo() const {
    if (!backend_) return ProcessInfo{};
    return backend_->GetProcessInfo();
}

void MemoryEngine::FreezeLoop() {
    std::unique_lock<std::mutex> lock(freezeMutex_);
    while (!stopFreezeThread_) {
        bool hasActive = std::any_of(freezes_.begin(), freezes_.end(), [](const FreezeEntry& e) {
            return e.enabled;
        });

        if (!hasActive) {
            freezeCv_.wait(lock, [this]() {
                if (stopFreezeThread_) return true;
                return std::any_of(freezes_.begin(), freezes_.end(), [](const FreezeEntry& e) {
                    return e.enabled;
                });
            });
            continue;
        }

        // Copy active entries so we don't hold freezeMutex_ during Mach writes.
        std::vector<FreezeEntry> active;
        active.reserve(freezes_.size());
        for (const auto& e : freezes_) {
            if (e.enabled) active.push_back(e);
        }
        const uint32_t sleepMs = freezeIntervalMs_.load();
        lock.unlock();

        if (backend_) {
            for (const auto& e : active) {
                backend_->WriteMemory(e.address, e.targetBytes, ValueSize(e.type));
            }
        }

        lock.lock();
        if (stopFreezeThread_) break;
        freezeCv_.wait_for(lock, std::chrono::milliseconds(sleepMs), [this]() {
            return stopFreezeThread_;
        });
    }
}

}  // namespace ime
