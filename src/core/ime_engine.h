#pragma once

#include "ime_backend.h"
#include "ime_types.h"

#include <atomic>
#include <condition_variable>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace ime {

// Page-isolated dynamic array backed by IMemoryBackend::AllocateExcluded so
// scan results themselves are never scanned or overwritten by bulk-modify.
template <typename T>
class ExcludedArray {
public:
    explicit ExcludedArray(IMemoryBackend* backend) : backend_(backend) {}
    ~ExcludedArray() { Release(); }

    ExcludedArray(const ExcludedArray&) = delete;
    ExcludedArray& operator=(const ExcludedArray&) = delete;

    void Clear() { size_ = 0; }

    void Release() {
        if (data_ && backend_) {
            backend_->FreeExcluded(data_, capacityBytes_);
        }
        data_ = nullptr;
        size_ = 0;
        capacity_ = 0;
        capacityBytes_ = 0;
    }

    bool PushBack(const T& item) {
        if (size_ >= capacity_) {
            size_t newCap = capacity_ == 0 ? 4096 : capacity_ * 2;
            if (!Reserve(newCap)) return false;
        }
        data_[size_++] = item;
        return true;
    }

    bool Reserve(size_t newCap) {
        if (newCap <= capacity_) return true;
        if (!backend_) return false;
        size_t newBytes = newCap * sizeof(T);
        void* newMem = backend_->AllocateExcluded(newBytes);
        if (!newMem) return false;
        if (data_ && size_ > 0) {
            std::memcpy(newMem, data_, size_ * sizeof(T));
        }
        if (data_) {
            backend_->FreeExcluded(data_, capacityBytes_);
        }
        data_ = static_cast<T*>(newMem);
        capacity_ = newCap;
        capacityBytes_ = newBytes;
        return true;
    }

    void Swap(ExcludedArray& other) {
        std::swap(data_, other.data_);
        std::swap(size_, other.size_);
        std::swap(capacity_, other.capacity_);
        std::swap(capacityBytes_, other.capacityBytes_);
    }

    size_t Size() const { return size_; }
    bool Empty() const { return size_ == 0; }
    T* Data() { return data_; }
    const T* Data() const { return data_; }
    T& operator[](size_t i) { return data_[i]; }
    const T& operator[](size_t i) const { return data_[i]; }

private:
    IMemoryBackend* backend_ = nullptr;
    T* data_ = nullptr;
    size_t size_ = 0;
    size_t capacity_ = 0;
    size_t capacityBytes_ = 0;
};

using ProgressCallback = std::function<void(float progress, size_t currentMatches)>;

class MemoryEngine {
public:
    explicit MemoryEngine(std::shared_ptr<IMemoryBackend> backend);
    ~MemoryEngine();

    MemoryEngine(const MemoryEngine&) = delete;
    MemoryEngine& operator=(const MemoryEngine&) = delete;

    // Scanning lifecycle
    ScanStats NewScan(const ScanValue& query, const ScanOptions& options = {}, ProgressCallback onProgress = nullptr);
    ScanStats RefineScan(const ScanValue& query, ProgressCallback onProgress = nullptr);
    void ResetScan();
    void CancelScan();
    bool IsScanning() const { return scanning_.load(); }

    size_t MatchCount() const;
    ValueType ActiveValueType() const;
    bool HasActiveScan() const;

    // Fetches a slice of matches with live-refreshed values from memory.
    std::vector<LiveMatchView> GetMatchesPage(size_t offset, size_t limit) const;

    // Read / Write single or batch values
    bool ReadValue(uintptr_t address, ValueType type, uint8_t outBytes[8]) const;
    bool ModifyAddress(uintptr_t address, const ScanValue& newValue);
    size_t ModifyAllMatches(const ScanValue& newValue, size_t maxCount = 500);

    // Value Freeze / Lock engine
    uint64_t AddOrUpdateFreeze(uintptr_t address, const ScanValue& targetValue, const std::string& label = "");
    bool SetFreezeEnabled(uint64_t id, bool enabled);
    bool UpdateFreezeValue(uint64_t id, const ScanValue& targetValue);
    bool RemoveFreeze(uint64_t id);
    bool RemoveFreezeByAddress(uintptr_t address);
    void ClearFreezes();
    bool IsAddressFrozen(uintptr_t address) const;
    std::vector<FreezeEntry> GetFreezes() const;

    void SetFreezeIntervalMs(uint32_t intervalMs);
    uint32_t FreezeIntervalMs() const { return freezeIntervalMs_.load(); }

    ProcessInfo GetProcessInfo() const;

private:
    void FreezeLoop();

    static constexpr size_t kScratchBufferBytes = 512 * 1024;  // 512 KB chunk buffer

    std::shared_ptr<IMemoryBackend> backend_;

    mutable std::mutex scanMutex_;
    ExcludedArray<MatchEntry> matches_;
    ValueType activeType_ = ValueType::Int32;
    bool hasActiveScan_ = false;
    uint8_t* scratchBuf_ = nullptr;

    std::atomic<bool> scanning_{false};
    std::atomic<bool> cancelRequested_{false};

    mutable std::mutex freezeMutex_;
    std::condition_variable freezeCv_;
    std::vector<FreezeEntry> freezes_;
    uint64_t nextFreezeId_ = 1;
    std::atomic<uint32_t> freezeIntervalMs_{50};
    bool stopFreezeThread_ = false;
    std::thread freezeThread_;
};

}  // namespace ime
