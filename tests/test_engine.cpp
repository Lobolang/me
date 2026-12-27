#include "../src/core/ime_engine.h"
#include "../src/core/ime_mach_backend.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <memory>
#include <thread>
#include <vector>

#if defined(__APPLE__)
#include <mach/mach.h>
#include <mach/vm_map.h>
#endif

namespace {

int gPassed = 0;
int gFailed = 0;

#define EXPECT_TRUE(cond, msg)                                                                 \
    do {                                                                                       \
        if (!(cond)) {                                                                         \
            std::cerr << "[FAIL] " << __func__ << ":" << __LINE__ << " -> " << (msg) << "\n"; \
            ++gFailed;                                                                         \
            return;                                                                            \
        }                                                                                      \
    } while (0)

#define EXPECT_EQ(a, b, msg) EXPECT_TRUE((a) == (b), msg)

void TestParseScanValue() {
    ime::ScanValue sv;
    std::string err;

    EXPECT_TRUE(ime::ParseScanValue("12345", ime::ValueType::Int32, sv, err), "parse I32");
    EXPECT_EQ(sv.i32, 12345, "I32 value");
    EXPECT_TRUE(!sv.isRange, "I32 not range");

    EXPECT_TRUE(ime::ParseScanValue("0x1A4", ime::ValueType::Int32, sv, err), "parse hex I32");
    EXPECT_EQ(sv.i32, 0x1A4, "hex value");

    EXPECT_TRUE(ime::ParseScanValue("200~100", ime::ValueType::Int32, sv, err), "parse reversed range");
    EXPECT_TRUE(sv.isRange, "range flag");
    EXPECT_EQ(sv.i32, 100, "range min swapped");
    EXPECT_EQ(sv.i32Max, 200, "range max swapped");

    EXPECT_TRUE(ime::ParseScanValue("99.5..100.5", ime::ValueType::Float32, sv, err), "parse float range");
    EXPECT_TRUE(sv.isRange, "float range flag");
    EXPECT_TRUE(std::fabs(sv.f32 - 99.5f) < 1e-4f, "float min");
    EXPECT_TRUE(std::fabs(sv.f32Max - 100.5f) < 1e-4f, "float max");

    EXPECT_TRUE(!ime::ParseScanValue("abc", ime::ValueType::Int32, sv, err), "reject invalid string");
    EXPECT_TRUE(!ime::ParseScanValue("", ime::ValueType::Float32, sv, err), "reject empty string");

    ++gPassed;
    std::cout << "[PASS] TestParseScanValue\n";
}

void TestSubtractExcludedRanges() {
    std::vector<ime::ExcludedRange> ex = {
        {100, 200},
        {300, 400},
        {550, 700},
    };
    std::vector<ime::MemoryRegion> out;
    ime::MachMemoryBackend::SubtractExcludedRanges(50, 600, 0, ex, out);

    EXPECT_EQ(out.size(), static_cast<size_t>(3), "expected 3 split segments");
    EXPECT_EQ(out[0].start, static_cast<uintptr_t>(50), "seg 0 start");
    EXPECT_EQ(out[0].size, static_cast<size_t>(50), "seg 0 size");
    EXPECT_EQ(out[1].start, static_cast<uintptr_t>(200), "seg 1 start");
    EXPECT_EQ(out[1].size, static_cast<size_t>(100), "seg 1 size");
    EXPECT_EQ(out[2].start, static_cast<uintptr_t>(400), "seg 2 start");
    EXPECT_EQ(out[2].size, static_cast<size_t>(150), "seg 2 size");

    ++gPassed;
    std::cout << "[PASS] TestSubtractExcludedRanges\n";
}

class MockMemoryBackend final : public ime::IMemoryBackend {
public:
    explicit MockMemoryBackend(size_t size) : mem_(size, 0) {}

    uintptr_t BaseAddr() const { return 0x10000000ULL; }

    template <typename T>
    void WriteDirect(size_t offset, T value) {
        std::memcpy(mem_.data() + offset, &value, sizeof(T));
    }

    template <typename T>
    T ReadDirect(size_t offset) const {
        T value{};
        std::memcpy(&value, mem_.data() + offset, sizeof(T));
        return value;
    }

    std::vector<ime::MemoryRegion> EnumerateWritableRegions(bool /*heapOnly*/, size_t /*maxRegionBytes*/) override {
        std::vector<ime::MemoryRegion> out;
        ime::MachMemoryBackend::SubtractExcludedRanges(BaseAddr(), BaseAddr() + mem_.size(), 0, excluded_, out);
        return out;
    }

    bool ReadMemory(uintptr_t address, void* dst, size_t len, size_t* outRead) override {
        if (outRead) *outRead = 0;
        if (address < BaseAddr()) return false;
        size_t off = static_cast<size_t>(address - BaseAddr());
        if (off >= mem_.size() || len > mem_.size() - off) return false;
        std::memcpy(dst, mem_.data() + off, len);
        if (outRead) *outRead = len;
        return true;
    }

    bool WriteMemory(uintptr_t address, const void* src, size_t len) override {
        if (address < BaseAddr()) return false;
        size_t off = static_cast<size_t>(address - BaseAddr());
        if (off >= mem_.size() || len > mem_.size() - off) return false;
        for (const auto& ex : excluded_) {
            if (address < ex.end && address + len > ex.start) return false;
        }
        std::memcpy(mem_.data() + off, src, len);
        return true;
    }

    void AddExcludedRange(uintptr_t start, size_t size) override {
        excluded_.push_back({start, start + size});
    }
    void RemoveExcludedRange(uintptr_t start, size_t size) override {
        uintptr_t end = start + size;
        excluded_.erase(std::remove_if(excluded_.begin(), excluded_.end(),
                                       [&](const ime::ExcludedRange& r) { return r.start == start && r.end == end; }),
                        excluded_.end());
    }
    std::vector<ime::ExcludedRange> GetExcludedRanges() const override { return excluded_; }
    void* AllocateExcluded(size_t size) override { return std::malloc(size); }
    void FreeExcluded(void* ptr, size_t /*size*/) override { std::free(ptr); }
    ime::ProcessInfo GetProcessInfo() const override { return ime::ProcessInfo{42, BaseAddr(), 0, "MockApp", excluded_.size()}; }

private:
    std::vector<uint8_t> mem_;
    std::vector<ime::ExcludedRange> excluded_;
};

void TestMockEngineEndToEnd() {
    auto backend = std::make_shared<MockMemoryBackend>(64 * 1024);
    ime::MemoryEngine engine(backend);
    engine.SetFreezeIntervalMs(15);

    backend->WriteDirect<int32_t>(0x100, 1000);
    backend->WriteDirect<int32_t>(0x200, 1000);
    backend->WriteDirect<float>(0x300, 100.25f);

    ime::ScanOptions opts;
    auto s1 = engine.NewScan(ime::ScanValue::FromInt32(1000), opts);
    EXPECT_EQ(s1.matchCount, static_cast<size_t>(2), "mock initial scan finds 2 matches");

    backend->WriteDirect<int32_t>(0x200, 1050);
    auto s2 = engine.RefineScan(ime::ScanValue::FromInt32(1050));
    EXPECT_EQ(s2.matchCount, static_cast<size_t>(1), "mock refine narrows to 1 match");

    uintptr_t targetAddr = backend->BaseAddr() + 0x200;
    EXPECT_TRUE(engine.ModifyAddress(targetAddr, ime::ScanValue::FromInt32(88888)), "mock modify");
    EXPECT_EQ(backend->ReadDirect<int32_t>(0x200), 88888, "mock value modified");

    uint64_t fid = engine.AddOrUpdateFreeze(targetAddr, ime::ScanValue::FromInt32(77777));
    backend->WriteDirect<int32_t>(0x200, 1);
    std::this_thread::sleep_for(std::chrono::milliseconds(60));
    EXPECT_EQ(backend->ReadDirect<int32_t>(0x200), 77777, "mock freeze restores value");
    engine.RemoveFreeze(fid);

    ++gPassed;
    std::cout << "[PASS] TestMockEngineEndToEnd\n";
}

#if defined(__APPLE__)

struct LiveTargets {
    int32_t gold;
    float hp;
    int64_t score;
    double mult;
};

void TestDarwinLiveScanRefineModify() {
    auto backend = std::make_shared<ime::MachMemoryBackend>(false);
    ime::MemoryEngine engine(backend);

    auto *targets = static_cast<LiveTargets *>(std::calloc(1, sizeof(LiveTargets)));
    EXPECT_TRUE(targets != nullptr, "allocate targets");

    // Pick distinctive initial values so scan finds our target cleanly alongside any OS matches.
    targets->gold = 77319421;
    targets->hp = 432.625f;
    targets->score = 81234567890123LL;
    targets->mult = 314.159265;

    const uintptr_t goldAddr = reinterpret_cast<uintptr_t>(&targets->gold);
    const uintptr_t hpAddr = reinterpret_cast<uintptr_t>(&targets->hp);
    const uintptr_t scoreAddr = reinterpret_cast<uintptr_t>(&targets->score);

    // 1. Int32 scan -> mutate -> refine -> modify
    ime::ScanOptions opts;
    opts.aligned = true;
    opts.heapOnly = false;
    auto stats1 = engine.NewScan(ime::ScanValue::FromInt32(77319421), opts);
    EXPECT_TRUE(stats1.matchCount >= 1, "I32 initial scan must find target");

    targets->gold = 77319999;
    auto stats2 = engine.RefineScan(ime::ScanValue::FromInt32(77319999));
    EXPECT_TRUE(stats2.matchCount >= 1, "I32 refine must keep target");

    auto page = engine.GetMatchesPage(0, 200);
    bool foundGold = false;
    for (const auto &m : page) {
        if (m.address == goldAddr) foundGold = true;
    }
    EXPECT_TRUE(foundGold, "gold address must be in refined matches");

    EXPECT_TRUE(engine.ModifyAddress(goldAddr, ime::ScanValue::FromInt32(999999)), "modify gold via vm_write");
    EXPECT_EQ(targets->gold, 999999, "live heap gold updated to 999999");

    // 2. Float32 range scan
    auto fStats = engine.NewScan(ime::ScanValue::FromFloat32Range(432.5f, 432.75f), opts);
    EXPECT_TRUE(fStats.matchCount >= 1, "F32 range scan must find hp");
    targets->hp = 512.25f;
    engine.RefineScan(ime::ScanValue::FromFloat32(512.25f));
    auto fPage = engine.GetMatchesPage(0, 200);
    bool foundHp = false;
    for (const auto &m : fPage) {
        if (m.address == hpAddr) foundHp = true;
    }
    EXPECT_TRUE(foundHp, "hp address must be found by F32 range+refine");

    // 3. Int64 exact scan & modify
    engine.NewScan(ime::ScanValue::FromInt64(81234567890123LL), opts);
    auto i64Page = engine.GetMatchesPage(0, 100);
    bool foundScore = false;
    for (const auto &m : i64Page) {
        if (m.address == scoreAddr) foundScore = true;
    }
    EXPECT_TRUE(foundScore, "score address must be found by I64 scan");
    EXPECT_TRUE(engine.ModifyAddress(scoreAddr, ime::ScanValue::FromInt64(123456789000LL)), "modify I64");
    EXPECT_EQ(targets->score, 123456789000LL, "live heap score updated");

    std::free(targets);
    ++gPassed;
    std::cout << "[PASS] TestDarwinLiveScanRefineModify (duration=" << stats1.durationMs
              << "ms, scanned=" << (stats1.bytesScanned / (1024.0 * 1024.0)) << "MB)\n";
}

void TestDarwinSelfExclusionAndSafety() {
    auto backend = std::make_shared<ime::MachMemoryBackend>(false);
    ime::MemoryEngine engine(backend);

    // 1. Allocate inside excluded memory with a unique sentinel; scanner MUST NOT find it.
    void *excludedBuf = backend->AllocateExcluded(16384);
    EXPECT_TRUE(excludedBuf != nullptr, "AllocateExcluded succeeded");
    auto *sentinelPtr = reinterpret_cast<int32_t *>(excludedBuf);
    const int32_t kSentinel = 0x5A3C7E19;
    *sentinelPtr = kSentinel;

    ime::ScanOptions opts;
    (void)engine.NewScan(ime::ScanValue::FromInt32(kSentinel), opts);
    auto page = engine.GetMatchesPage(0, 200);
    for (const auto &m : page) {
        EXPECT_TRUE(m.address != reinterpret_cast<uintptr_t>(sentinelPtr),
                    "scanner must never return excluded memory address");
    }

    // Writing to excluded range via backend must be refused.
    EXPECT_TRUE(!engine.ModifyAddress(reinterpret_cast<uintptr_t>(sentinelPtr), ime::ScanValue::FromInt32(0)),
                "ModifyAddress must refuse writing to excluded range");
    EXPECT_EQ(*sentinelPtr, kSentinel, "excluded sentinel remains untouched");
    backend->FreeExcluded(excludedBuf, 16384);

    // 2. Unmapped address must safely return false without crashing.
    uint8_t tmp[8] = {0};
    EXPECT_TRUE(!engine.ReadValue(0x1000, ime::ValueType::Int32, tmp), "unmapped read returns false");
    EXPECT_TRUE(!engine.ModifyAddress(0x1000, ime::ScanValue::FromInt32(1)), "unmapped write returns false");

    // 3. Read-only page must safely refuse write without crashing.
    vm_address_t roPage = 0;
    kern_return_t kr = vm_allocate(mach_task_self(), &roPage, vm_page_size, VM_FLAGS_ANYWHERE);
    EXPECT_EQ(kr, KERN_SUCCESS, "vm_allocate roPage");
    *reinterpret_cast<int32_t *>(roPage) = 42;
    kr = vm_protect(mach_task_self(), roPage, vm_page_size, FALSE, VM_PROT_READ);
    EXPECT_EQ(kr, KERN_SUCCESS, "vm_protect VM_PROT_READ");

    EXPECT_TRUE(!engine.ModifyAddress(static_cast<uintptr_t>(roPage), ime::ScanValue::FromInt32(99)),
                "write to read-only page must be rejected safely");
    EXPECT_EQ(*reinterpret_cast<int32_t *>(roPage), 42, "read-only page unchanged");
    vm_deallocate(mach_task_self(), roPage, vm_page_size);

    ++gPassed;
    std::cout << "[PASS] TestDarwinSelfExclusionAndSafety\n";
}

void TestDarwinFreezeLockEngine() {
    auto backend = std::make_shared<ime::MachMemoryBackend>(false);
    ime::MemoryEngine engine(backend);
    engine.SetFreezeIntervalMs(20);

    auto *hp = static_cast<volatile int32_t *>(std::calloc(1, sizeof(int32_t)));
    *hp = 100;
    const uintptr_t addr = reinterpret_cast<uintptr_t>(hp);

    uint64_t fid = engine.AddOrUpdateFreeze(addr, ime::ScanValue::FromInt32(9999));
    EXPECT_EQ(*hp, 9999, "freeze applies target value immediately");

    // Simulate game decreasing HP; freeze thread must restore it.
    *hp = 10;
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    EXPECT_EQ(*hp, 9999, "freeze thread automatically restored value to 9999");

    // Pause freeze; external write must now persist.
    EXPECT_TRUE(engine.SetFreezeEnabled(fid, false), "disable freeze");
    std::this_thread::sleep_for(std::chrono::milliseconds(40));
    *hp = 55;
    std::this_thread::sleep_for(std::chrono::milliseconds(80));
    EXPECT_EQ(*hp, 55, "paused freeze no longer overwrites value");

    // Clean removal
    EXPECT_TRUE(engine.RemoveFreeze(fid), "remove freeze");
    EXPECT_TRUE(!engine.IsAddressFrozen(addr), "address no longer frozen");

    std::free(const_cast<int32_t *>(hp));
    ++gPassed;
    std::cout << "[PASS] TestDarwinFreezeLockEngine\n";
}

#endif

}  // namespace

int main() {
    TestParseScanValue();
    TestSubtractExcludedRanges();
    TestMockEngineEndToEnd();
#if defined(__APPLE__)
    TestDarwinLiveScanRefineModify();
    TestDarwinSelfExclusionAndSafety();
    TestDarwinFreezeLockEngine();
#endif

    std::cout << "\nSummary: " << gPassed << " passed, " << gFailed << " failed.\n";
    return gFailed == 0 ? 0 : 1;
}
