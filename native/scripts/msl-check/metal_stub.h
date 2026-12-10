// Syntax and type stand-in for metal_stdlib: lets clang -fsyntax-only check MSL that is
// compiled at runtime on the Mac. Declarations only; nothing here runs.
#pragma once
typedef unsigned int uint;
typedef unsigned short ushort;
#define VEC(T, N) typedef T T##N __attribute__((ext_vector_type(N)));
VEC(float,2) VEC(float,3) VEC(float,4)
typedef int int2 __attribute__((ext_vector_type(2)));
typedef int int3 __attribute__((ext_vector_type(3)));
typedef int int4 __attribute__((ext_vector_type(4)));
typedef uint uint2 __attribute__((ext_vector_type(2)));
typedef uint uint3 __attribute__((ext_vector_type(3)));
typedef uint uint4 __attribute__((ext_vector_type(4)));
typedef float half;
typedef float2 half2; typedef float3 half3; typedef float4 half4;
typedef float3 packed_float3;
typedef float4 packed_float4;
#define is_function_constant_defined(x) true
typedef float2 packed_float2;

#define constant const
#define device
#define thread
#define threadgroup
#define vertex
#define fragment
#define kernel

namespace metal {
template<class T> struct is_vec { static const bool value = false; };
#define ISVEC(V) template<> struct is_vec<V> { static const bool value = true; };
ISVEC(float2) ISVEC(float3) ISVEC(float4) ISVEC(int2) ISVEC(int3) ISVEC(int4) ISVEC(uint2) ISVEC(uint3) ISVEC(uint4)
template<class T> struct elem { typedef T type; };
#define ELEM(V, E) template<> struct elem<V> { typedef E type; };
ELEM(float2,float) ELEM(float3,float) ELEM(float4,float) ELEM(int2,int) ELEM(int3,int) ELEM(int4,int) ELEM(uint2,uint) ELEM(uint3,uint) ELEM(uint4,uint)
template<class T> struct dec { typedef T type; };
template<class T> struct dec<T&> { typedef T type; };
template<class T> struct dec<const T> { typedef T type; };
template<class T> struct dec<const T&> { typedef T type; };
template<bool B, class A, class C> struct pick { typedef A type; };
template<class A, class C> struct pick<false, A, C> { typedef C type; };
template<class... T> struct common;
template<class A> struct common<A> { typedef typename dec<A>::type type; };
template<class A, class... R> struct common<A, R...> {
    typedef typename dec<A>::type a;
    typedef typename common<R...>::type r;
    typedef typename pick<is_vec<a>::value || !is_vec<r>::value, a, r>::type type;
};
#define G1(name) template<class A> typename common<A>::type name(A);
#define G2(name) template<class A, class B> typename common<A, B>::type name(A, B);
#define G3(name) template<class A, class B, class C> typename common<A, B, C>::type name(A, B, C);
G1(abs) G1(floor) G1(ceil) G1(fract) G1(sqrt) G1(rsqrt) G1(exp) G1(exp2) G1(log) G1(log2) G1(sin) G1(cos) G1(tan)
G1(asin) G1(acos) G1(atan) G1(saturate) G1(normalize) G1(sign) G1(dfdx) G1(dfdy) G1(fwidth) G1(round) G1(trunc)
G2(pow) G2(atan2) G2(min) G2(max) G2(fmod) G2(step) G2(reflect) G2(cross) G2(fmin) G2(fmax)
G3(clamp) G3(mix) G3(smoothstep) G3(fma)
template<class A> typename elem<typename dec<A>::type>::type length(A);
template<class A, class B> typename elem<typename dec<A>::type>::type distance(A, B);
template<class A, class B> typename elem<typename dec<A>::type>::type dot(A, B);
template<class A, class B, class C> typename common<A, B>::type select(A, B, C);
template<class A> bool all(A);
template<class A> bool any(A);
void discard_fragment();

template<class V, int C> struct matrix {
    V c[C];
    matrix();
    template<class... T> explicit matrix(T...);
    V& operator[](int);
    const V& operator[](int) const;
};
typedef matrix<float2, 2> float2x2;
typedef matrix<float3, 3> float3x3;
typedef matrix<float4, 4> float4x4;
typedef matrix<float4, 3> float3x4;
// mat * column vector, row vector * mat, mat * mat, mat * scalar
float2 operator*(const float2x2&, float2); float2 operator*(float2, const float2x2&);
float3 operator*(const float3x3&, float3); float3 operator*(float3, const float3x3&);
float4 operator*(const float4x4&, float4); float4 operator*(float4, const float4x4&);
float2x2 operator*(const float2x2&, const float2x2&); float3x3 operator*(const float3x3&, const float3x3&);
float4x4 operator*(const float4x4&, const float4x4&);
float2x2 operator*(const float2x2&, float); float3x3 operator*(const float3x3&, float); float4x4 operator*(const float4x4&, float);
float4x4 transpose(const float4x4&); float3x3 transpose(const float3x3&); float2x2 transpose(const float2x2&);

enum class filter { nearest, linear };
enum class mip_filter { none, nearest, linear };
enum class address { repeat, mirrored_repeat, clamp_to_edge, clamp_to_zero, clamp_to_border };
struct max_anisotropy { constexpr max_anisotropy(int) {} };
struct sampler { constexpr sampler() {} template<class... A> constexpr sampler(A...) {} };
struct gradient2d { gradient2d(float2, float2); };
struct bias { bias(float); };
struct level { level(float); };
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
// Vector "constructors" (the checker rewrites floatN( into make_floatN( ). Any mix of scalars and vectors.
#define MAKE(T) template<class... A> T make_##T(A...);
MAKE(float2) MAKE(float3) MAKE(float4) MAKE(int2) MAKE(int3) MAKE(int4) MAKE(uint2) MAKE(uint3) MAKE(uint4)
MAKE(half2) MAKE(half3) MAKE(half4)
