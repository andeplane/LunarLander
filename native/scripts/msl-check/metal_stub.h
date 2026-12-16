// Syntax and type stand-in for metal_stdlib: lets clang -fsyntax-only check MSL that is
// compiled at runtime on the Mac. Declarations only; nothing here runs.
#pragma once
#include "metal_math_stub.h"
#include "metal_sampler_stub.h"

#define is_function_constant_defined(x) true

#define constant const
#define device
#define thread
#define threadgroup
#define vertex
#define fragment
#define kernel

namespace metal {
struct sampler { constexpr sampler() {} template<class... A> constexpr sampler(A...) {} };
enum class access { read, write, sample, read_write };
template<class T, access A = access::sample> struct texture2d {
    float4 sample(sampler, float2) const;
    template<class O> float4 sample(sampler, float2, O) const;
    float4 read(uint2) const;
    void write(float4, uint2) const;
    uint get_width(uint lod = 0) const;
    uint get_height(uint lod = 0) const;
};
template<class T, access A = access::sample> struct depth2d {
    float sample_compare(sampler, float2, float) const;
    float sample(sampler, float2) const;
    uint get_width(uint lod = 0) const;
    uint get_height(uint lod = 0) const;
};
template<class T, access A = access::sample> struct texturecube {
    float4 sample(sampler, float3) const;
};
}
