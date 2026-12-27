#pragma once

#include <cmath>
#include <cstdint>
#include <cstring>
#include <sstream>
#include <iomanip>
#include <string>
#include <vector>

namespace ime {

enum class ValueType : uint8_t {
    Int32 = 0,
    Int64 = 1,
    Float32 = 2,
    Float64 = 3,
};

inline constexpr size_t ValueSize(ValueType type) {
    switch (type) {
        case ValueType::Int32:   return sizeof(int32_t);
        case ValueType::Int64:   return sizeof(int64_t);
        case ValueType::Float32: return sizeof(float);
        case ValueType::Float64: return sizeof(double);
    }
    return sizeof(int32_t);
}

inline constexpr const char* ValueTypeName(ValueType type) {
    switch (type) {
        case ValueType::Int32:   return "I32";
        case ValueType::Int64:   return "I64";
        case ValueType::Float32: return "F32";
        case ValueType::Float64: return "F64";
    }
    return "I32";
}

struct ScanValue {
    ValueType type = ValueType::Int32;
    bool isRange = false;

    int32_t i32 = 0;
    int32_t i32Max = 0;

    int64_t i64 = 0;
    int64_t i64Max = 0;

    float f32 = 0.0f;
    float f32Max = 0.0f;

    double f64 = 0.0;
    double f64Max = 0.0;

    // Tolerance used for exact float/double searches when isRange == false.
    double floatEpsilon = 1e-3;

    static ScanValue FromInt32(int32_t v) {
        ScanValue sv;
        sv.type = ValueType::Int32;
        sv.i32 = v;
        return sv;
    }

    static ScanValue FromInt64(int64_t v) {
        ScanValue sv;
        sv.type = ValueType::Int64;
        sv.i64 = v;
        return sv;
    }

    static ScanValue FromFloat32(float v, double eps = 1e-3) {
        ScanValue sv;
        sv.type = ValueType::Float32;
        sv.f32 = v;
        sv.floatEpsilon = eps;
        return sv;
    }

    static ScanValue FromFloat64(double v, double eps = 1e-5) {
        ScanValue sv;
        sv.type = ValueType::Float64;
        sv.f64 = v;
        sv.floatEpsilon = eps;
        return sv;
    }

    static ScanValue FromInt32Range(int32_t lo, int32_t hi) {
        ScanValue sv;
        sv.type = ValueType::Int32;
        sv.isRange = true;
        sv.i32 = lo <= hi ? lo : hi;
        sv.i32Max = lo <= hi ? hi : lo;
        return sv;
    }

    static ScanValue FromFloat32Range(float lo, float hi) {
        ScanValue sv;
        sv.type = ValueType::Float32;
        sv.isRange = true;
        sv.f32 = lo <= hi ? lo : hi;
        sv.f32Max = lo <= hi ? hi : lo;
        return sv;
    }

    void ToBytes(uint8_t out[8]) const {
        std::memset(out, 0, 8);
        switch (type) {
            case ValueType::Int32:
                std::memcpy(out, &i32, sizeof(int32_t));
                break;
            case ValueType::Int64:
                std::memcpy(out, &i64, sizeof(int64_t));
                break;
            case ValueType::Float32:
                std::memcpy(out, &f32, sizeof(float));
                break;
            case ValueType::Float64:
                std::memcpy(out, &f64, sizeof(double));
                break;
        }
    }

    bool MatchesZero() const {
        static const uint8_t kZero[8] = {0, 0, 0, 0, 0, 0, 0, 0};
        return MatchesBytes(kZero);
    }

    bool MatchesBytes(const uint8_t* ptr) const {
        switch (type) {
            case ValueType::Int32: {
                int32_t v = 0;
                std::memcpy(&v, ptr, sizeof(int32_t));
                return isRange ? (v >= i32 && v <= i32Max) : (v == i32);
            }
            case ValueType::Int64: {
                int64_t v = 0;
                std::memcpy(&v, ptr, sizeof(int64_t));
                return isRange ? (v >= i64 && v <= i64Max) : (v == i64);
            }
            case ValueType::Float32: {
                float v = 0.0f;
                std::memcpy(&v, ptr, sizeof(float));
                if (std::isnan(v) || std::isinf(v)) return false;
                if (isRange) {
                    return v >= f32 && v <= f32Max;
                }
                return std::fabs(static_cast<double>(v) - static_cast<double>(f32)) <= floatEpsilon;
            }
            case ValueType::Float64: {
                double v = 0.0;
                std::memcpy(&v, ptr, sizeof(double));
                if (std::isnan(v) || std::isinf(v)) return false;
                if (isRange) {
                    return v >= f64 && v <= f64Max;
                }
                return std::fabs(v - f64) <= floatEpsilon;
            }
        }
        return false;
    }
};

inline std::string TrimWhitespace(const std::string& s) {
    size_t start = 0;
    while (start < s.size() && (s[start] == ' ' || s[start] == '\t' || s[start] == '\r' || s[start] == '\n')) {
        ++start;
    }
    size_t end = s.size();
    while (end > start && (s[end - 1] == ' ' || s[end - 1] == '\t' || s[end - 1] == '\r' || s[end - 1] == '\n')) {
        --end;
    }
    return s.substr(start, end - start);
}

inline bool ParseSingleValue(const std::string& raw, ValueType type, ScanValue& out, bool asMax, std::string& error) {
    const std::string text = TrimWhitespace(raw);
    if (text.empty()) {
        error = "请输入有效数值";
        return false;
    }
    try {
        size_t pos = 0;
        switch (type) {
            case ValueType::Int32: {
                long long v = std::stoll(text, &pos, 0);
                if (pos != text.size() || v < INT32_MIN || v > INT32_MAX) {
                    error = "Int32 数值格式无效或超出范围";
                    return false;
                }
                if (asMax) out.i32Max = static_cast<int32_t>(v);
                else out.i32 = static_cast<int32_t>(v);
                return true;
            }
            case ValueType::Int64: {
                long long v = std::stoll(text, &pos, 0);
                if (pos != text.size()) {
                    error = "Int64 数值格式无效";
                    return false;
                }
                if (asMax) out.i64Max = static_cast<int64_t>(v);
                else out.i64 = static_cast<int64_t>(v);
                return true;
            }
            case ValueType::Float32: {
                float v = std::stof(text, &pos);
                if (pos != text.size() || std::isnan(v) || std::isinf(v)) {
                    error = "Float 数值格式无效";
                    return false;
                }
                if (asMax) out.f32Max = v;
                else out.f32 = v;
                return true;
            }
            case ValueType::Float64: {
                double v = std::stod(text, &pos);
                if (pos != text.size() || std::isnan(v) || std::isinf(v)) {
                    error = "Double 数值格式无效";
                    return false;
                }
                if (asMax) out.f64Max = v;
                else out.f64 = v;
                return true;
            }
        }
    } catch (...) {
        error = "数值解析失败，请检查输入格式";
        return false;
    }
    return false;
}

inline bool ParseScanValue(const std::string& input, ValueType type, ScanValue& out, std::string& error) {
    out = ScanValue{};
    out.type = type;
    out.floatEpsilon = (type == ValueType::Float32) ? 1e-3 : 1e-5;

    const std::string trimmed = TrimWhitespace(input);
    if (trimmed.empty()) {
        error = "请输入搜索数值";
        return false;
    }

    size_t sep = trimmed.find('~');
    size_t sepLen = 1;
    if (sep == std::string::npos) {
        sep = trimmed.find("..");
        sepLen = 2;
    }

    if (sep != std::string::npos) {
        out.isRange = true;
        std::string loStr = trimmed.substr(0, sep);
        std::string hiStr = trimmed.substr(sep + sepLen);
        if (!ParseSingleValue(loStr, type, out, false, error)) return false;
        if (!ParseSingleValue(hiStr, type, out, true, error)) return false;
        switch (type) {
            case ValueType::Int32:
                if (out.i32 > out.i32Max) std::swap(out.i32, out.i32Max);
                break;
            case ValueType::Int64:
                if (out.i64 > out.i64Max) std::swap(out.i64, out.i64Max);
                break;
            case ValueType::Float32:
                if (out.f32 > out.f32Max) std::swap(out.f32, out.f32Max);
                break;
            case ValueType::Float64:
                if (out.f64 > out.f64Max) std::swap(out.f64, out.f64Max);
                break;
        }
        return true;
    }

    return ParseSingleValue(trimmed, type, out, false, error);
}

inline std::string FormatBytes(const uint8_t* ptr, ValueType type) {
    std::ostringstream oss;
    switch (type) {
        case ValueType::Int32: {
            int32_t v = 0;
            std::memcpy(&v, ptr, sizeof(int32_t));
            oss << v;
            break;
        }
        case ValueType::Int64: {
            int64_t v = 0;
            std::memcpy(&v, ptr, sizeof(int64_t));
            oss << v;
            break;
        }
        case ValueType::Float32: {
            float v = 0.0f;
            std::memcpy(&v, ptr, sizeof(float));
            oss << std::fixed << std::setprecision(3) << v;
            break;
        }
        case ValueType::Float64: {
            double v = 0.0;
            std::memcpy(&v, ptr, sizeof(double));
            oss << std::fixed << std::setprecision(4) << v;
            break;
        }
    }
    return oss.str();
}

inline std::string FormatAddress(uintptr_t addr) {
    std::ostringstream oss;
    oss << "0x" << std::hex << std::uppercase << addr;
    return oss.str();
}

struct MemoryRegion {
    uintptr_t start = 0;
    size_t size = 0;
    uint32_t userTag = 0;
};

struct ExcludedRange {
    uintptr_t start = 0;
    uintptr_t end = 0;
};

struct MatchEntry {
    uintptr_t address = 0;
    uint8_t lastBytes[8] = {0};
};

struct LiveMatchView {
    uintptr_t address = 0;
    ValueType type = ValueType::Int32;
    bool readable = false;
    uint8_t currentBytes[8] = {0};
    bool frozen = false;
};

struct FreezeEntry {
    uint64_t id = 0;
    uintptr_t address = 0;
    ValueType type = ValueType::Int32;
    uint8_t targetBytes[8] = {0};
    bool enabled = true;
    std::string label;
};

struct ScanOptions {
    bool aligned = true;
    bool heapOnly = false;
    size_t maxMatches = 1000000;
    size_t maxRegionBytes = 2ULL * 1024 * 1024 * 1024;  // Support 512MB Darwin MALLOC_NANO & large game heaps
};

struct ScanStats {
    size_t regionsScanned = 0;
    size_t bytesScanned = 0;
    size_t matchCount = 0;
    double durationMs = 0.0;
    bool truncated = false;
    bool cancelled = false;
};

struct ProcessInfo {
    int pid = 0;
    uintptr_t mainImageBase = 0;
    intptr_t mainImageSlide = 0;
    std::string mainImageName;
    size_t excludedRangeCount = 0;
};

}  // namespace ime
